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

#include <errno.h>
#include <fcntl.h>
#include <netdb.h>
#include <poll.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <unistd.h>

#include <chrono>
#include <cstdint>

#include "mbedtls/net_sockets.h"
#include "mbedtls/ssl.h"
#include "mbedtls/entropy.h"
#include "mbedtls/ctr_drbg.h"
#include "mbedtls/error.h"
#include "mbedtls/x509_crt.h"

namespace legado {

namespace {

/**
 * 主线程阻塞预算。
 *
 * 这一层是**同步** HTTP，调用点在 ArkTS 解释器里（`java.ajax`），
 * 一定跑在 UI 主线程上。系统对「主线程连续 6s 不处理事件」判 THREAD_BLOCK_6S
 * 并直接杀进程 —— 真机实测的两次 AppFreeze 堆栈都停在
 * `libentry.so(mbedtls_net_connect)`，即连接阶段无限期阻塞。
 *
 * 所以这里必须有硬上限：
 *   · mbedtls_net_connect 自己不设超时（它内部是阻塞 connect），
 *     弱网 / 目标站不可达时要等内核 TCP 重传完（75s 起）才返回；
 *   · 握手用的是无超时的 BIO（mbedtls_net_recv），同样会挂住；
 *   · `ssl_conf_read_timeout` 只对握手后的 ssl_read 生效。
 * 三段各封顶，整请求封顶 5s（留 1s 给系统判活）。
 */
const int64_t kConnectCapMs = 2500;
const int64_t kHandshakeCapMs = 2500;
const int64_t kTotalCapMs = 5000;

int64_t NowMs() {
  using namespace std::chrono;
  return duration_cast<milliseconds>(steady_clock::now().time_since_epoch()).count();
}

/**
 * 带超时的 TCP 连接（替换 mbedtls_net_connect）。
 *
 * 逐地址 非阻塞 connect + poll 等可写，成功后恢复阻塞并把 fd 交给
 * mbedtls_net_context（mbedTLS 后续 BIO 直接用它做 send/recv）。
 * 同时设 SO_RCVTIMEO / SO_SNDTIMEO：握手阶段的 BIO 是无超时版本，
 * 靠 socket 级超时兜底，避免回调里永久阻塞。
 */
int ConnectWithTimeout(mbedtls_net_context* ctx, const std::string& host,
                       const std::string& port, int64_t timeoutMs) {
  const int64_t connectStarted = NowMs();
  const int64_t totalBudget = timeoutMs > 0 ? timeoutMs : kConnectCapMs;
  struct addrinfo* res = nullptr;
  const int dnsRc = ResolveWithTimeout(host, port, totalBudget, &res);
  if (dnsRc != 0 || res == nullptr) {
    return dnsRc == EAI_AGAIN ? MBEDTLS_ERR_NET_CONNECT_FAILED : MBEDTLS_ERR_NET_UNKNOWN_HOST;
  }
  int lastErr = MBEDTLS_ERR_NET_CONNECT_FAILED;
  for (struct addrinfo* ai = res; ai != nullptr; ai = ai->ai_next) {
    const int fd = socket(ai->ai_family, ai->ai_socktype, ai->ai_protocol);
    if (fd < 0) {
      lastErr = MBEDTLS_ERR_NET_SOCKET_FAILED;
      continue;
    }
    const int flags = fcntl(fd, F_GETFL, 0);
    fcntl(fd, F_SETFL, flags | O_NONBLOCK);
    int rc = connect(fd, ai->ai_addr, ai->ai_addrlen);
    if (rc != 0 && errno == EINPROGRESS) {
      struct pollfd pfd;
      pfd.fd = fd;
      pfd.events = POLLOUT;
      pfd.revents = 0;
      const int64_t remain = totalBudget - (NowMs() - connectStarted);
      const int polled = poll(&pfd, 1, remain > 0 ? static_cast<int>(remain) : 1);
      if (polled > 0) {
        int soErr = 0;
        socklen_t soLen = sizeof(soErr);
        if (getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &soLen) == 0 && soErr == 0) {
          rc = 0;
        } else {
          rc = -1;
        }
      } else {
        rc = -1;  // 超时（polled == 0）或出错
      }
    }
    if (rc == 0) {
      fcntl(fd, F_SETFL, flags);  // 恢复阻塞：mbedTLS 的 BIO 按阻塞 socket 写
      struct timeval tv;
      const int ioMs = static_cast<int>(kHandshakeCapMs);
      tv.tv_sec = ioMs / 1000;
      tv.tv_usec = (ioMs % 1000) * 1000;
      setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
      setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
      ctx->fd = fd;
      freeaddrinfo(res);
      return 0;
    }
    close(fd);
    lastErr = MBEDTLS_ERR_NET_CONNECT_FAILED;
  }
  freeaddrinfo(res);
  return lastErr;
}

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

  // 整请求预算（连接 + 握手 + 读），必须小于系统的 6s THREAD_BLOCK 阈值
  int64_t totalMs = opt.timeoutMs > 0 ? opt.timeoutMs : 4000;
  if (totalMs > kTotalCapMs) {
    totalMs = kTotalCapMs;
  }
  const int64_t started = NowMs();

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

  // 连接阶段单独封顶：这是实测的阻塞点（弱网/站点不可达时 mbedtls_net_connect
  // 要等内核 TCP 重传结束，可达 70s+），必须换成带超时的实现
  int64_t connectMs = kConnectCapMs;
  const int64_t elapsedBeforeConnect = NowMs() - started;
  if (totalMs - elapsedBeforeConnect < connectMs) {
    connectMs = totalMs - elapsedBeforeConnect;
  }
  if (connectMs <= 0) {
    cleanup();
    return "[synchttp] 请求预算已耗尽：" + u.host;
  }
  ret = ConnectWithTimeout(&serverFd, u.host, u.port, connectMs);
  if (ret != 0) {
    cleanup();
    return "[synchttp] 连接失败 " + u.host + ":" + u.port + " (" + MbedErr(ret) + ")";
  }
  mbedtls_ssl_set_bio(&ssl, &serverFd, mbedtls_net_send, mbedtls_net_recv, mbedtls_net_recv_timeout);

  // 握手用无超时 BIO，靠 socket 级 SO_RCVTIMEO + 这里的时间闸双重兜底
  const int64_t handshakeDeadline = started + (totalMs < kHandshakeCapMs ? totalMs : kHandshakeCapMs);
  while ((ret = mbedtls_ssl_handshake(&ssl)) != 0) {
    if (ret != MBEDTLS_ERR_SSL_WANT_READ && ret != MBEDTLS_ERR_SSL_WANT_WRITE) {
      cleanup();
      return "[synchttp] TLS 握手失败 " + u.host + " (" + MbedErr(ret) + ")";
    }
    if (NowMs() >= handshakeDeadline) {
      cleanup();
      return "[synchttp] TLS 握手超时 " + u.host;
    }
  }
  // 握手已耗时，读阶段只给剩余预算（read_timeout 是 mbedtls 的读超时，单位 ms）
  int64_t remainMs = totalMs - (NowMs() - started);
  if (remainMs <= 0) {
    cleanup();
    return "[synchttp] 请求预算已耗尽（握手后）：" + u.host;
  }
  mbedtls_ssl_conf_read_timeout(&conf, static_cast<uint32_t>(remainMs));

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

  const int64_t totalDeadline = started + totalMs;
  size_t sent = 0;
  while (sent < req.size()) {
    if (NowMs() >= totalDeadline) {
      cleanup();
      return "[synchttp] 发送超时：" + u.host;
    }
    ret = mbedtls_ssl_write(&ssl, reinterpret_cast<const unsigned char*>(req.data() + sent),
                            req.size() - sent);
    if (ret > 0) {
      sent += static_cast<size_t>(ret);
      continue;
    }
    if (ret == MBEDTLS_ERR_SSL_WANT_READ || ret == MBEDTLS_ERR_SSL_WANT_WRITE) {
      // socket 级超时会让阻塞 BIO 返回 WANT_*，没有时间闸就会原地空转
      if (NowMs() >= totalDeadline) {
        cleanup();
        return "[synchttp] 发送超时：" + u.host;
      }
      continue;
    }
    cleanup();
    return "[synchttp] 发送失败：" + MbedErr(ret);
  }

  std::string resp;
  unsigned char buf[8192];
  const size_t maxBodyBytes = opt.maxBodyBytes > 0 ? opt.maxBodyBytes : (8 * 1024 * 1024);
  bool tooLarge = false;
  while (true) {
    // 即便服务器持续吐数据（ret > 0 恒成立），也要受总 deadline 约束 ——
    // 否则 socket 级读超时永远不触发，UI 主线程会被这个循环占死。
    if (NowMs() >= totalDeadline) {
      break;
    }
    ret = mbedtls_ssl_read(&ssl, buf, sizeof(buf));
    if (ret > 0) {
      if (resp.size() + static_cast<size_t>(ret) > maxBodyBytes) {
        tooLarge = true;
        break;
      }
      resp.append(reinterpret_cast<char*>(buf), static_cast<size_t>(ret));
      continue;
    }
    if (ret == MBEDTLS_ERR_SSL_WANT_READ || ret == MBEDTLS_ERR_SSL_WANT_WRITE) {
      if (NowMs() >= totalDeadline) {
        break;  // 读超时：把已收到的部分返回，别把主线程拖死
      }
      continue;
    }
    break;  // 0 / 超时 / EOF / 出错都结束读取
  }

  mbedtls_ssl_close_notify(&ssl);
  cleanup();
  if (tooLarge) {
    return "[synchttp] 响应体过大（超过上限）";
  }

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
