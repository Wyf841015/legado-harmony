#ifndef LEGADO_SYNC_HTTP_H
#define LEGADO_SYNC_HTTP_H

#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

struct addrinfo;

namespace legado {

/** 同步请求参数 */
struct SyncRequestOptions {
  std::string url;
  std::string method = "GET";
  std::string body;
  std::string userAgent;
  std::string cookie;
  std::string referer;
  std::vector<std::string> headers;
  int timeoutMs = 15000;
  /** 响应体上限：同步 HTTP 在 UI 线程，绝不能无上限 append 到 OOM */
  size_t maxBodyBytes = 8 * 1024 * 1024;
};

/**
 * 同步执行一次 HTTP 请求，阻塞直到拿到结果。
 *
 * 失败时返回以 "[synchttp]" 开头的可读错误串（不抛异常、不返回空串，
 * 免得书源把错误信息当正文吃进去）。
 */
std::string SyncRequest(const SyncRequestOptions& opt);

/**
 * 同步取**原始字节**：与 SyncRequest 走同一条链路，但响应体以 base64 回传。
 *
 * 为什么需要它：SyncRequest 的返回值经 napi_create_string_utf8 交给 JS，
 * 二进制内容（字体 / 图片 / 压缩包）在这里就被破坏了。base64 是 ASCII，
 * 过 UTF-8 边界不会变形，JS 侧再解回 Uint8Array 即可。
 *
 * 约定与 SyncRequest 一致：失败返回 "[synchttp] " 前缀的可读错误串，空响应体返回空串。
 */
std::string SyncRequestBase64(const SyncRequestOptions& opt);

/** 系统有没有可用的 libcurl（决定 HTTPS 能不能走） */
bool CurlAvailable();

/**
 * 带超时的 DNS 解析（getaddrinfo 线程 + 等待）。
 * 成功返回 0 并通过 out 返回链表（调用方 freeaddrinfo）；超时返回 EAI_AGAIN。
 */
int ResolveWithTimeout(const std::string& host, const std::string& port,
                       int64_t timeoutMs, struct addrinfo** out);

}  // namespace legado

#endif  // LEGADO_SYNC_HTTP_H
