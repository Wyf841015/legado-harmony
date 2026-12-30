// 同步 HTTP(S)：给书源 JS 的 java.ajax() 用。
//
// 为什么必须同步：@js 段夹在复合规则中间（`@css:.a@text@js:result.replace(...)`），
// 解释器是同步求值的，ArkTS 侧拿不到「同步等 Promise」的手段。C++ 可以真阻塞，
// 所以这一层放 native。
//
// 实现策略（运行时择一，按可用性降级）：
//   ① 能 dlopen 到系统 libcurl → 走 curl_easy，HTTPS 原生支持
//   ② 否则 → raw socket 手写 HTTP/1.1（只支持 http://，https 直接返回明确错误）
//
// 不自己实现 TLS：写一套 TLS 栈既是巨大工程量，也是安全事故高发区，不做。
#include <string>
#include <vector>
#include <map>

#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <cstring>
#include <dlfcn.h>
#include <memory>
#include <mutex>
#include <netdb.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <thread>

#include "sync_http.h"
#include "tls_http.h"

namespace legado {

// ── curl 函数指针（dlopen 得到，避免编译期依赖）────────────────────────
typedef void CURL;
typedef int CURLcode;
struct CurlApi {
  void* handle = nullptr;
  CURL* (*easy_init)() = nullptr;
  CURLcode (*easy_setopt) (CURL*, int, ...) = nullptr;
  CURLcode (*easy_perform)(CURL*) = nullptr;
  void (*easy_cleanup)(CURL*) = nullptr;
  const char* (*easy_strerror)(CURLcode) = nullptr;
  // curl_easy_getinfo 是变参，单独取
  CURLcode (*easy_getinfo)(CURL*, int, ...) = nullptr;
};

// curl_easy_setopt 的常用 option 号（libcurl 稳定 ABI）
static const int CURLOPT_URL_ID = 10002;
static const int CURLOPT_WRITEFUNCTION_ID = 20011;
static const int CURLOPT_WRITEDATA_ID = 10001;
static const int CURLOPT_TIMEOUT_MS_ID = 155;
static const int CURLOPT_FOLLOWLOCATION_ID = 52;
static const int CURLOPT_MAXREDIRS_ID = 68;
static const int CURLOPT_SSL_VERIFYPEER_ID = 64;
static const int CURLOPT_SSL_VERIFYHOST_ID = 81;
static const int CURLOPT_USERAGENT_ID = 10018;
static const int CURLOPT_HTTPHEADER_ID = 10023;
static const int CURLOPT_ACCEPT_ENCODING_ID = 10102;  // "" = 自动解压 gzip/deflate
static const int CURLOPT_ENCODING_COMPAT_ID = 10102;
static const int CURLINFO_RESPONSE_CODE_ID = 0x200002;
static const int CURLOPT_POSTFIELDS_ID = 10015;
static const int CURLOPT_POST_ID = 47;
static const int CURLOPT_NOBODY_ID = 44;
static const int CURLOPT_COOKIE_ID = 10022;
static const int CURLOPT_REFERER_ID = 10016;

static CurlApi g_curl;
static bool g_curlProbed = false;

namespace {
struct DnsState {
  std::mutex mu;
  std::condition_variable cv;
  bool done = false;
  bool abandoned = false;
  int rc = 0;
  struct addrinfo* res = nullptr;
};
}

int ResolveWithTimeout(const std::string& host, const std::string& port,
                       int64_t timeoutMs, struct addrinfo** out) {
  *out = nullptr;
  auto state = std::make_shared<DnsState>();
  try {
    std::thread([state, host, port]() {
      struct addrinfo hints;
      memset(&hints, 0, sizeof(hints));
      hints.ai_family = AF_UNSPEC;
      hints.ai_socktype = SOCK_STREAM;
      struct addrinfo* res = nullptr;
      const int rc = getaddrinfo(host.c_str(), port.c_str(), &hints, &res);
      std::lock_guard<std::mutex> lock(state->mu);
      state->rc = rc;
      state->res = res;
      state->done = true;
      if (state->abandoned) {
        if (res != nullptr) {
          freeaddrinfo(res);
          state->res = nullptr;
        }
        return;
      }
      state->cv.notify_all();
    }).detach();
  } catch (...) {
    return -1;
  }
  const int64_t budget = timeoutMs > 0 ? timeoutMs : 1;
  std::unique_lock<std::mutex> lock(state->mu);
  const bool ok = state->cv.wait_for(lock, std::chrono::milliseconds(budget),
                                     [&state]() { return state->done; });
  if (!ok) {
    state->abandoned = true;
    return EAI_AGAIN;
  }
  *out = state->res;
  return state->rc;
}


struct CurlWriteState {
  std::string* out = nullptr;
  size_t maxBytes = 8 * 1024 * 1024;
  bool overflow = false;
};

static size_t WriteToString(char* ptr, size_t size, size_t nmemb, void* userdata) {
  const size_t total = size * nmemb;
  CurlWriteState* state = static_cast<CurlWriteState*>(userdata);
  if (state == nullptr || state->out == nullptr) {
    return 0;
  }
  if (state->out->size() + total > state->maxBytes) {
    state->overflow = true;
    return 0;  // 让 curl_easy_perform 立即中止
  }
  state->out->append(ptr, total);
  return total;
}

static void EnsureCurlProbed() {
  if (g_curlProbed) {
    return;
  }
  g_curlProbed = true;
  const char* names[] = {"libcurl.so", "libcurl.so.4"};
  for (int i = 0; i < 2; ++i) {
    void* h = dlopen(names[i], RTLD_NOW);
    if (h == nullptr) {
      continue;
    }
    g_curl.handle = h;
    g_curl.easy_init = (CURL * (*)()) dlsym(h, "curl_easy_init");
    g_curl.easy_setopt = (CURLcode(*)(CURL*, int, ...)) dlsym(h, "curl_easy_setopt");
    g_curl.easy_perform = (CURLcode(*)(CURL*)) dlsym(h, "curl_easy_perform");
    g_curl.easy_cleanup = (void (*)(CURL*)) dlsym(h, "curl_easy_cleanup");
    g_curl.easy_strerror = (const char* (*)(CURLcode)) dlsym(h, "curl_easy_strerror");
    g_curl.easy_getinfo = (CURLcode(*)(CURL*, int, ...)) dlsym(h, "curl_easy_getinfo");
    if (g_curl.easy_init == nullptr || g_curl.easy_setopt == nullptr ||
        g_curl.easy_perform == nullptr) {
      dlclose(h);
      g_curl = CurlApi();
      continue;
    }
    return;  // 成功
  }
}

bool CurlAvailable() {
  EnsureCurlProbed();
  return g_curl.handle != nullptr && g_curl.easy_init != nullptr;
}

// ── raw socket 的 HTTP/1.1 回退（只支持明文 http://）────────────────────
#include <sys/socket.h>
#include <netdb.h>
#include <unistd.h>
#include <fcntl.h>
#include <poll.h>
#include <errno.h>
#include <cstring>
#include <cstdlib>
#include <cstdio>

/** 单调时钟毫秒（只有同步 HTTP 的超时预算要用它，别拿来做业务时间） */
static int64_t NowMs() {
  using namespace std::chrono;
  return duration_cast<milliseconds>(steady_clock::now().time_since_epoch()).count();
}

/* ─────────────── base64（二进制回传用） ─────────────── */

static const char kB64Chars[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

/** 标准 base64（带 '=' 填充）；输入按字节处理，不做任何编码假设 */
static std::string Base64EncodeBytes(const std::string& raw) {
  std::string out;
  out.reserve(((raw.size() + 2) / 3) * 4);
  size_t i = 0;
  const size_t n = raw.size();
  while (i + 2 < n) {
    const unsigned int v = (static_cast<unsigned int>(static_cast<unsigned char>(raw[i])) << 16) |
                           (static_cast<unsigned int>(static_cast<unsigned char>(raw[i + 1])) << 8) |
                           static_cast<unsigned int>(static_cast<unsigned char>(raw[i + 2]));
    out.push_back(kB64Chars[(v >> 18) & 0x3F]);
    out.push_back(kB64Chars[(v >> 12) & 0x3F]);
    out.push_back(kB64Chars[(v >> 6) & 0x3F]);
    out.push_back(kB64Chars[v & 0x3F]);
    i += 3;
  }
  if (i + 1 == n) {
    const unsigned int v = static_cast<unsigned int>(static_cast<unsigned char>(raw[i])) << 16;
    out.push_back(kB64Chars[(v >> 18) & 0x3F]);
    out.push_back(kB64Chars[(v >> 12) & 0x3F]);
    out.push_back('=');
    out.push_back('=');
  } else if (i + 2 == n) {
    const unsigned int v = (static_cast<unsigned int>(static_cast<unsigned char>(raw[i])) << 16) |
                           (static_cast<unsigned int>(static_cast<unsigned char>(raw[i + 1])) << 8);
    out.push_back(kB64Chars[(v >> 18) & 0x3F]);
    out.push_back(kB64Chars[(v >> 12) & 0x3F]);
    out.push_back(kB64Chars[(v >> 6) & 0x3F]);
    out.push_back('=');
  }
  return out;
}


struct ParsedUrl {
  bool ok = false;
  bool https = false;
  std::string host;
  std::string port;
  std::string path;
};

static ParsedUrl ParseUrl(const std::string& url) {
  ParsedUrl u;
  size_t schemeEnd = url.find("://");
  if (schemeEnd == std::string::npos) {
    return u;
  }
  const std::string scheme = url.substr(0, schemeEnd);
  u.https = (scheme == "https");
  size_t hostStart = schemeEnd + 3;
  size_t pathStart = url.find('/', hostStart);
  std::string hostPort = (pathStart == std::string::npos)
                             ? url.substr(hostStart)
                             : url.substr(hostStart, pathStart - hostStart);
  u.path = (pathStart == std::string::npos) ? "/" : url.substr(pathStart);
  size_t colon = hostPort.find(':');
  if (colon == std::string::npos) {
    u.host = hostPort;
    u.port = u.https ? "443" : "80";
  } else {
    u.host = hostPort.substr(0, colon);
    u.port = hostPort.substr(colon + 1);
  }
  u.ok = !u.host.empty();
  return u;
}

// 从响应头里取 Location（相对地址按当前 URL 补全）
static std::string ExtractLocation(const std::string& head, const std::string& baseUrl) {
  std::string lower = head;
  for (size_t i = 0; i < lower.size(); ++i) {
    if (lower[i] >= 'A' && lower[i] <= 'Z') {
      lower[i] = static_cast<char>(lower[i] - 'A' + 'a');
    }
  }
  size_t pos = lower.find("\nlocation:");
  if (pos == std::string::npos) {
    return "";
  }
  size_t start = pos + 10;
  while (start < head.size() && (head[start] == ' ' || head[start] == '\t')) {
    ++start;
  }
  size_t end = head.find_first_of("\r\n", start);
  std::string loc = head.substr(start, end == std::string::npos ? std::string::npos : end - start);
  if (loc.empty()) {
    return "";
  }
  if (loc.rfind("http://", 0) == 0 || loc.rfind("https://", 0) == 0) {
    return loc;
  }
  ParsedUrl u = ParseUrl(baseUrl);
  if (!u.ok) {
    return "";
  }
  std::string origin = std::string(u.https ? "https://" : "http://") + u.host +
                       ((u.https && u.port == "443") || (!u.https && u.port == "80") ? "" : ":" + u.port);
  if (!loc.empty() && loc[0] == '/') {
    return origin + loc;
  }
  // 相对路径：拼到当前目录
  size_t slash = u.path.rfind('/');
  std::string dir = (slash == std::string::npos) ? "/" : u.path.substr(0, slash + 1);
  return origin + dir + loc;
}

// deadlineMs 是绝对单调时钟毫秒：整条请求（含所有重定向）共享同一个截止时间，
// 每跳只拿「剩余时间」，绝不能每跳各给一份 timeout —— 5 跳 × 4s = 20s，
// 在 UI 主线程上必然触发 THREAD_BLOCK_6S。
static std::string RawHttpGetOnce(const std::string& url, const std::string& ua, int64_t deadlineMs, size_t maxBodyBytes);

// 跟随最多 5 次重定向（共享同一个 deadline）
static std::string RawHttpGet(const std::string& url, const std::string& ua, int64_t deadlineMs, size_t maxBodyBytes) {
  std::string current = url;
  for (int hop = 0; hop < 5; ++hop) {
    if (NowMs() >= deadlineMs) {
      return "[synchttp] 请求预算已耗尽（重定向）：" + url;
    }
    std::string resp = RawHttpGetOnce(current, ua, deadlineMs, maxBodyBytes);
    if (resp.rfind("[synchttp]", 0) == 0) {
      return resp;
    }
    size_t headEnd = resp.find("\r\n\r\n");
    std::string head = (headEnd == std::string::npos) ? resp : resp.substr(0, headEnd);
    // 只处理 3xx
    if (head.rfind("HTTP/1.1 3", 0) != 0 && head.rfind("HTTP/1.0 3", 0) != 0) {
      return resp;
    }
    std::string loc = ExtractLocation(head, current);
    if (loc.empty()) {
      return resp;
    }
    if (loc.rfind("https://", 0) == 0) {
      return "[synchttp] 重定向到 https 但无 TLS 库：" + loc;
    }
    current = loc;
  }
  return "[synchttp] 重定向次数过多：" + url;
}

static std::string RawHttpGetOnce(const std::string& url, const std::string& ua, int64_t deadlineMs, size_t maxBodyBytes) {
  ParsedUrl u = ParseUrl(url);
  if (!u.ok) {
    return "[synchttp] URL 无法解析：" + url;
  }
  if (u.https) {
    // 走到这里说明调用方要求 raw socket 处理 https —— 用 mbedTLS 顶上
    if (TlsCompiledIn()) {
      SyncRequestOptions tlsOpt;
      tlsOpt.url = url;
      tlsOpt.userAgent = ua;
      tlsOpt.timeoutMs = static_cast<int>(deadlineMs - NowMs());
      return HttpsRequest(tlsOpt);
    }
    return "[synchttp] 无可用 TLS 库，https 不支持";
  }
  const int64_t dnsLeft = deadlineMs - NowMs();
  if (dnsLeft <= 0) {
    return "[synchttp] 请求预算已耗尽：" + u.host;
  }
  struct addrinfo* res = nullptr;
  const int dnsRc = ResolveWithTimeout(u.host, u.port, dnsLeft, &res);
  if (dnsRc == EAI_AGAIN) {
    return "[synchttp] DNS 超时：" + u.host;
  }
  if (dnsRc != 0 || res == nullptr) {
    return "[synchttp] DNS 解析失败：" + u.host;
  }
  int fd = socket(res->ai_family, res->ai_socktype, res->ai_protocol);
  if (fd < 0) {
    freeaddrinfo(res);
    return "[synchttp] socket 创建失败";
  }
  const int64_t leftForConnect = deadlineMs - NowMs();
  if (leftForConnect <= 0) {
    close(fd);
    freeaddrinfo(res);
    return "[synchttp] 请求预算已耗尽：" + u.host;
  }
  // socket 级超时用「剩余预算」，且不能是 0（0 = 永不超时）——给个 1ms 下限。
  const int sockTimeoutMs = static_cast<int>(leftForConnect > 1 ? leftForConnect : 1);
  struct timeval tv;
  tv.tv_sec = sockTimeoutMs / 1000;
  tv.tv_usec = (sockTimeoutMs % 1000) * 1000;
  setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
  setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
  // 阻塞 connect 不受 SO_SNDTIMEO 约束：目标不可达时要等内核 TCP 重传完（70s+）。
  // 这是同步 HTTP 跑在 UI 主线程上最致命的一处，必须自己带超时。
  const int flags = fcntl(fd, F_GETFL, 0);
  fcntl(fd, F_SETFL, flags | O_NONBLOCK);
  int crc = connect(fd, res->ai_addr, res->ai_addrlen);
  if (crc != 0 && errno == EINPROGRESS) {
    struct pollfd pfd;
    pfd.fd = fd;
    pfd.events = POLLOUT;
    pfd.revents = 0;
    if (poll(&pfd, 1, sockTimeoutMs) > 0) {
      int soErr = 0;
      socklen_t soLen = sizeof(soErr);
      crc = (getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &soLen) == 0 && soErr == 0) ? 0 : -1;
    } else {
      crc = -1;
    }
  }
  if (crc != 0) {
    close(fd);
    freeaddrinfo(res);
    return "[synchttp] 连接失败：" + u.host + ":" + u.port;
  }
  fcntl(fd, F_SETFL, flags);
  freeaddrinfo(res);

  std::string req = "GET " + u.path + " HTTP/1.1\r\n";
  req += "Host: " + u.host + "\r\n";
  req += "User-Agent: " + (ua.empty() ? "Mozilla/5.0" : ua) + "\r\n";
  req += "Accept: */*\r\n";
  req += "Accept-Encoding: identity\r\n";  // 不请求压缩，省掉解压
  req += "Connection: close\r\n\r\n";
  if (send(fd, req.data(), req.size(), 0) < 0) {
    close(fd);
    return "[synchttp] 请求发送失败";
  }
  std::string resp;
  char buf[8192];
  // 2026-12-10 第二次 AppFreeze 的堆栈就停在这个 recv 上：socket 级 SO_RCVTIMEO
  // 只是「单次 recv」超时 —— 服务器持续缓慢吐数据时每次 recv 都成功返回，
  // 循环可以永不退出，把 UI 主线程占死。必须用绝对 deadline 封住整个读取阶段
  // （含下面 chunked 解码前的拼接），到点就把已收到的部分返回。
  while (true) {
    if (NowMs() >= deadlineMs) {
      break;
    }
    ssize_t n = recv(fd, buf, sizeof(buf), 0);
    if (n <= 0) {
      break;
    }
    if (maxBodyBytes > 0 && resp.size() + static_cast<size_t>(n) > maxBodyBytes) {
      close(fd);
      return "[synchttp] 响应体过大（超过上限）";
    }
    resp.append(buf, static_cast<size_t>(n));
  }
  close(fd);

  // 处理 chunked
  size_t headEnd = resp.find("\r\n\r\n");
  if (headEnd == std::string::npos) {
    return resp;
  }
  std::string head = resp.substr(0, headEnd);
  std::string body = resp.substr(headEnd + 4);
  bool chunked = head.find("Transfer-Encoding: chunked") != std::string::npos ||
                 head.find("Transfer-Encoding: Chunked") != std::string::npos;
  if (!chunked) {
    return body;
  }
  std::string decoded;
  size_t pos = 0;
  while (pos < body.size()) {
    size_t lineEnd = body.find("\r\n", pos);
    if (lineEnd == std::string::npos) {
      break;
    }
    std::string sizeLine = body.substr(pos, lineEnd - pos);
    size_t semi = sizeLine.find(';');
    if (semi != std::string::npos) {
      sizeLine = sizeLine.substr(0, semi);
    }
    long len = strtol(sizeLine.c_str(), nullptr, 16);
    if (len <= 0) {
      break;
    }
    size_t dataStart = lineEnd + 2;
    if (dataStart + static_cast<size_t>(len) > body.size()) {
      decoded.append(body, dataStart, body.size() - dataStart);
      break;
    }
    decoded.append(body, dataStart, static_cast<size_t>(len));
    pos = dataStart + static_cast<size_t>(len) + 2;
  }
  return decoded;
}

std::string SyncRequest(const SyncRequestOptions& opt) {
  // 整条请求（含重定向跳转）的总预算。同步 HTTP 一定跑在 UI 主线程上，
  // 超过 6s 会被系统判 THREAD_BLOCK_6S 直接杀进程，所以这里必须收敛，
  // 不能「每跳各给一份 timeout」——5 跳 × 4s = 20s 的写法等于没有超时。
  int64_t budgetMs = opt.timeoutMs > 0 ? opt.timeoutMs : 4000;
  if (budgetMs > 5000) {
    budgetMs = 5000;
  }
  const int64_t startedAt = NowMs();
  auto remainingMs = [&]() -> int64_t { return budgetMs - (NowMs() - startedAt); };

  // https 优先走自带的 mbedTLS（设备上没有可 dlopen 的系统 TLS 库）
  if (opt.url.rfind("https://", 0) == 0) {
    if (!TlsCompiledIn()) {
      return "[synchttp] 构建未包含 mbedTLS，https 不可用：" + opt.url;
    }
    std::string current = opt.url;
    for (int hop = 0; hop < 5; ++hop) {
      const int64_t left = remainingMs();
      if (left <= 0) {
        return "[synchttp] 请求预算已耗尽（重定向）：" + opt.url;
      }
      SyncRequestOptions hopOpt = opt;
      hopOpt.url = current;
      hopOpt.timeoutMs = static_cast<int>(left);
      std::string resp = HttpsRequest(hopOpt);
      // 3xx：HttpsRequest 用 [redirect] 前缀回报 Location
      if (resp.rfind("[redirect]", 0) == 0) {
        std::string loc = resp.substr(10);
        if (loc.empty()) {
          return "";
        }
        if (loc.rfind("http://", 0) == 0) {
          // 掉到明文，交给 raw socket —— 必须带上共享 deadline，不能重新给
          // 一份完整 timeout，否则前面几跳 https 已用掉的时间被凭空抹掉。
          return RawHttpGet(loc, opt.userAgent, startedAt + budgetMs, opt.maxBodyBytes);
        }
        current = loc;
        continue;
      }
      return resp;
    }
    return "[synchttp] https 重定向次数过多：" + opt.url;
  }

  EnsureCurlProbed();
  if (CurlAvailable()) {
    CURL* h = g_curl.easy_init();
    if (h == nullptr) {
      return "[synchttp] curl_easy_init 失败";
    }
    std::string body;
    CurlWriteState writeState;
    writeState.out = &body;
    writeState.maxBytes = opt.maxBodyBytes > 0 ? opt.maxBodyBytes : (8 * 1024 * 1024);
    g_curl.easy_setopt(h, CURLOPT_URL_ID, opt.url.c_str());
    g_curl.easy_setopt(h, CURLOPT_WRITEFUNCTION_ID, (void*) WriteToString);
    g_curl.easy_setopt(h, CURLOPT_WRITEDATA_ID, (void*) &writeState);
    g_curl.easy_setopt(h, CURLOPT_TIMEOUT_MS_ID, (long) budgetMs);
    g_curl.easy_setopt(h, CURLOPT_FOLLOWLOCATION_ID, (long) 1);
    g_curl.easy_setopt(h, CURLOPT_MAXREDIRS_ID, (long) 5);
    g_curl.easy_setopt(h, CURLOPT_SSL_VERIFYPEER_ID, (long) 0);  // 书源站点证书参差不齐
    g_curl.easy_setopt(h, CURLOPT_SSL_VERIFYHOST_ID, (long) 0);
    g_curl.easy_setopt(h, CURLOPT_ACCEPT_ENCODING_ID, "");        // 自动解压
    if (!opt.userAgent.empty()) {
      g_curl.easy_setopt(h, CURLOPT_USERAGENT_ID, opt.userAgent.c_str());
    }
    if (!opt.cookie.empty()) {
      g_curl.easy_setopt(h, CURLOPT_COOKIE_ID, opt.cookie.c_str());
    }
    if (!opt.referer.empty()) {
      g_curl.easy_setopt(h, CURLOPT_REFERER_ID, opt.referer.c_str());
    }
    // curl_slist 是不透明链表，只通过 dlsym 拿到的函数操作，不自己定义结构
    typedef void* (*SlistAppendFn)(void*, const char*);
    void (*slistFreeAll)(void*) = (void (*)(void*)) dlsym(g_curl.handle, "curl_slist_free_all");
    SlistAppendFn slistAppend = (SlistAppendFn) dlsym(g_curl.handle, "curl_slist_append");
    void* hdrs = nullptr;
    if (slistAppend != nullptr && !opt.headers.empty()) {
      for (size_t i = 0; i < opt.headers.size(); ++i) {
        hdrs = slistAppend(hdrs, opt.headers[i].c_str());
      }
      if (hdrs != nullptr) {
        g_curl.easy_setopt(h, CURLOPT_HTTPHEADER_ID, hdrs);
      }
    }
    if (!opt.body.empty()) {
      g_curl.easy_setopt(h, CURLOPT_POSTFIELDS_ID, opt.body.c_str());
    }
    if (opt.method == "POST") {
      g_curl.easy_setopt(h, CURLOPT_POST_ID, (long) 1);
    } else if (opt.method == "HEAD") {
      g_curl.easy_setopt(h, CURLOPT_NOBODY_ID, (long) 1);
    }
    CURLcode rc = g_curl.easy_perform(h);
    std::string result;
    if (writeState.overflow) {
      result = "[synchttp] 响应体过大（超过上限）";
    } else if (rc != 0) {
      const char* msg = (g_curl.easy_strerror != nullptr) ? g_curl.easy_strerror(rc) : "unknown";
      result = std::string("[synchttp] curl 错误：") + msg;
    } else {
      result = body;
    }
    if (slistFreeAll != nullptr && hdrs != nullptr) {
      slistFreeAll(hdrs);
    }
    if (g_curl.easy_cleanup != nullptr) {
      g_curl.easy_cleanup(h);
    }
    return result;
  }
  // 回退：raw socket（RawHttpGet 内部最多 5 跳重定向，这里只给剩余预算，
  // 否则每跳各一份 timeout 会累积成好几倍）
  if (opt.method == "POST" || !opt.body.empty()) {
    return "[synchttp] 无 TLS 库且 raw socket 回退不支持 POST，请移植 mbedTLS 或改用预取模式";
  }
  if (remainingMs() <= 0) {
    return "[synchttp] 请求预算已耗尽：" + opt.url;
  }
  return RawHttpGet(opt.url, opt.userAgent, startedAt + budgetMs, opt.maxBodyBytes);
}

std::string SyncRequestBase64(const SyncRequestOptions& opt) {
  const std::string body = SyncRequest(opt);
  // 错误串原样透出（与 SyncRequest 同一约定）；空响应体返回空串
  if (body.empty() || body.rfind("[synchttp] ", 0) == 0) {
    return body;
  }
  return Base64EncodeBytes(body);
}

}  // namespace legado
