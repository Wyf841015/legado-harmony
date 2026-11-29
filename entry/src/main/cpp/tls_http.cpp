// mbedTLS 同步 HTTPS：给 java.ajax 补上 https 能力。
//
// 为什么自己带 TLS 栈：真机探测确认设备上没有任何可 dlopen 的
// libcurl / libssl / libcrypto / libmbedtls / libnet（全部 NO），
// 所以唯一的路是把 mbedTLS 源码编译进来。
//
// 证书校验策略：书源站点大量使用过期/自签/域名不匹配的证书，
// 上游 legado 对此也是放行的（OkHttp 默认只做系统校验，但书源普遍配了
// trustAll 或用户手动忽略）。这里采用 VERIFY_NONE，与「先能用」的目标一致；
// 代价是失去中间人防护 —— 这是有意识的取舍，不是疏忽。
//
// 只支持 TLS 1.2 起（mbedTLS 默认最低就是 1.2），书源站点基本都在 1.2+。
#include "tls_http.h"

#include <cstring>
#include <string>

#ifdef LEGADO_HAVE_MBEDTLS

#include "mbedtls/net_sockets.h"
#include "mbedtls/ssl.h"
#include "mbedtls/entropy.h"
#include "mbedtls/ctr_drbg.h"
#include "mbedtls/error.h"
#include "mbedtls/x509_crt.h"

namespace legado {

namespace {

// 解析 https URL → host / port / path
struct TlsUrl {
  bool ok = false;
  std::string host;
  std::string port = "443";
  std::string path = "/";
};

TlsUrl ParseHttpsUrl(const std::string& url) {
  TlsUrl u;
  const std::string scheme = "https://";
  if (url.rfind(scheme, 0) != 0) {
    return u;
  }
  const size_t hostStart = scheme.size();
  size_t pathStart = url.find('/', hostStart);
  const std::string hostPort = (pathStart == std::string::npos)
                                   ? url.substr(hostStart)
                                   : url.substr(hostStart, pathStart - hostStart);
  u.path = (pathStart == std::string::npos) ? "/" : url.substr(pathStart);
  const size_t colon = hostPort.find(':');
  if (colon == std::string::npos) {
    u.host = hostPort;
  } else {
    u.host = hostPort.substr(0, colon);
    u.port = hostPort.substr(colon + 1);
  }
  u.ok = !u.host.empty();
  return u;
}

std::string MbedErr(int code) {
  char buf[256];
  mbedtls_strerror(code, buf, sizeof(buf));
  return std::string(buf);
}

// mbedTLS 的 BIO 回调：mbedtls_net_* 已实现，直接复用

}  // namespace

bool TlsCompiledIn() {
  return true;
}

std::string HttpsRequest(const SyncRequestOptions& opt) {
  TlsUrl u = ParseHttpsUrl(opt.url);
  if (!u.ok) {
    return "[synchttp] 不是合法的 https URL：" + opt.url;
  }

  mbedtls_net_context serverFd;
  mbedtls_ssl_context ssl;
  mbedtls_ssl_config conf;
  mbedtls_entropy_context entropy;
  mbedtls_ctr_drbg_context ctrDrbg;
  mbedtls_net_init(&serverFd);
  mbedtls_ssl_init(&ssl);
  mbedtls_ssl_config_init(&conf);
  mbedtls_entropy_init(&entropy);
  mbedtls_ctr_drbg_init(&ctrDrbg);

  // 统一出口清理，避免任何一条失败路径漏掉 free
  auto cleanup = [&]() {
    mbedtls_net_free(&serverFd);
    mbedtls_ssl_free(&ssl);
    mbedtls_ssl_config_free(&conf);
    mbedtls_ctr_drbg_free(&ctrDrbg);
    mbedtls_entropy_free(&entropy);
  };

  const char* pers = "legado_synchttp";
  int ret = mbedtls_ctr_drbg_seed(&ctrDrbg, mbedtls_entropy_func, &entropy,
                                  reinterpret_cast<const unsigned char*>(pers), strlen(pers));
  if (ret != 0) {
    cleanup();
    return "[synchttp] ctr_drbg_seed 失败：" + MbedErr(ret);
  }

  ret = mbedtls_ssl_config_defaults(&conf, MBEDTLS_SSL_IS_CLIENT,
                                    MBEDTLS_SSL_TRANSPORT_STREAM, MBEDTLS_SSL_PRESET_DEFAULT);
  if (ret != 0) {
    cleanup();
    return "[synchttp] ssl_config_defaults 失败：" + MbedErr(ret);
  }
  // 书源站证书普遍不规范，这里不校验（见文件头说明）
  mbedtls_ssl_conf_authmode(&conf, MBEDTLS_SSL_VERIFY_NONE);
  mbedtls_ssl_conf_rng(&conf, mbedtls_ctr_drbg_random, &ctrDrbg);
  // 超时：mbedTLS 的 read timeout 单位是毫秒，与 SyncRequestOptions 一致
  mbedtls_ssl_conf_read_timeout(&conf, static_cast<uint32_t>(opt.timeoutMs));

  ret = mbedtls_ssl_setup(&ssl, &conf);
  if (ret != 0) {
    cleanup();
    return "[synchttp] ssl_setup 失败：" + MbedErr(ret);
  }
  ret = mbedtls_ssl_set_hostname(&ssl, u.host.c_str());
  if (ret != 0) {
    cleanup();
    return "[synchttp] set_hostname 失败：" + MbedErr(ret);
  }

  ret = mbedtls_net_connect(&serverFd, u.host.c_str(), u.port.c_str(), MBEDTLS_NET_PROTO_TCP);
  if (ret != 0) {
    cleanup();
    return "[synchttp] 连接失败 " + u.host + ":" + u.port + " (" + MbedErr(ret) + ")";
  }
  mbedtls_ssl_set_bio(&ssl, &serverFd, mbedtls_net_send, mbedtls_net_recv, mbedtls_net_recv_timeout);

  while ((ret = mbedtls_ssl_handshake(&ssl)) != 0) {
    if (ret != MBEDTLS_ERR_SSL_WANT_READ && ret != MBEDTLS_ERR_SSL_WANT_WRITE) {
      cleanup();
      return "[synchttp] TLS 握手失败 " + u.host + " (" + MbedErr(ret) + ")";
    }
  }

  // 组请求
  std::string req;
  req += (opt.method.empty() ? "GET" : opt.method) + " " + u.path + " HTTP/1.1\r\n";
  req += "Host: " + u.host + "\r\n";
  req += "User-Agent: " + (opt.userAgent.empty() ? std::string("Mozilla/5.0") : opt.userAgent) + "\r\n";
  req += "Accept: */*\r\n";
  req += "Accept-Encoding: identity\r\n";
  req += "Connection: close\r\n";
  if (!opt.cookie.empty()) {
    req += "Cookie: " + opt.cookie + "\r\n";
  }
  if (!opt.referer.empty()) {
    req += "Referer: " + opt.referer + "\r\n";
  }
  for (size_t i = 0; i < opt.headers.size(); ++i) {
    req += opt.headers[i] + "\r\n";
  }
  if (!opt.body.empty()) {
    req += "Content-Length: " + std::to_string(opt.body.size()) + "\r\n";
  }
  req += "\r\n";
  if (!opt.body.empty()) {
    req += opt.body;
  }

  size_t sent = 0;
  while (sent < req.size()) {
    ret = mbedtls_ssl_write(&ssl, reinterpret_cast<const unsigned char*>(req.data() + sent),
                            req.size() - sent);
    if (ret > 0) {
      sent += static_cast<size_t>(ret);
      continue;
    }
    if (ret == MBEDTLS_ERR_SSL_WANT_READ || ret == MBEDTLS_ERR_SSL_WANT_WRITE) {
      continue;
    }
    cleanup();
    return "[synchttp] 发送失败：" + MbedErr(ret);
  }

  std::string resp;
  unsigned char buf[8192];
  while (true) {
    ret = mbedtls_ssl_read(&ssl, buf, sizeof(buf));
    if (ret > 0) {
      resp.append(reinterpret_cast<char*>(buf), static_cast<size_t>(ret));
      continue;
    }
    if (ret == MBEDTLS_ERR_SSL_WANT_READ || ret == MBEDTLS_ERR_SSL_WANT_WRITE) {
      continue;
    }
    break;  // 0 / 超时 / EOF / 出错都结束读取
  }

  mbedtls_ssl_close_notify(&ssl);
  cleanup();

  // 去头 + chunked 解码
  const size_t headEnd = resp.find("\r\n\r\n");
  if (headEnd == std::string::npos) {
    return resp;
  }
  std::string head = resp.substr(0, headEnd);
  std::string body = resp.substr(headEnd + 4);

  // 重定向：交给上层（SyncRequest）决定是否重跑，这里只回报 Location
  const bool isRedirect = head.rfind("HTTP/1.1 3", 0) == 0 || head.rfind("HTTP/1.0 3", 0) == 0;
  if (isRedirect) {
    // 简化处理：把状态行和 Location 一起回给上层识别
    size_t loc = head.find("Location:");
    if (loc == std::string::npos) {
      loc = head.find("location:");
    }
    if (loc != std::string::npos) {
      size_t start = loc + 9;
      while (start < head.size() && (head[start] == ' ' || head[start] == '\t')) {
        ++start;
      }
      size_t end = head.find_first_of("\r\n", start);
      std::string location = head.substr(start, end == std::string::npos ? std::string::npos : end - start);
      return "[redirect]" + location;
    }
  }

  const bool chunked = head.find("Transfer-Encoding: chunked") != std::string::npos ||
                       head.find("Transfer-Encoding: Chunked") != std::string::npos;
  if (!chunked) {
    return body;
  }
  std::string decoded;
  size_t pos = 0;
  while (pos < body.size()) {
    const size_t lineEnd = body.find("\r\n", pos);
    if (lineEnd == std::string::npos) {
      break;
    }
    std::string sizeLine = body.substr(pos, lineEnd - pos);
    const size_t semi = sizeLine.find(';');
    if (semi != std::string::npos) {
      sizeLine = sizeLine.substr(0, semi);
    }
    const long len = strtol(sizeLine.c_str(), nullptr, 16);
    if (len <= 0) {
      break;
    }
    const size_t dataStart = lineEnd + 2;
    if (dataStart + static_cast<size_t>(len) > body.size()) {
      decoded.append(body, dataStart, body.size() - dataStart);
      break;
    }
    decoded.append(body, dataStart, static_cast<size_t>(len));
    pos = dataStart + static_cast<size_t>(len) + 2;
  }
  return decoded;
}

}  // namespace legado

#else  // 没编进 mbedTLS

namespace legado {

bool TlsCompiledIn() {
  return false;
}

std::string HttpsRequest(const SyncRequestOptions& opt) {
  return "[synchttp] 本次构建未包含 mbedTLS，https 不可用";
}

}  // namespace legado

#endif  // LEGADO_HAVE_MBEDTLS
