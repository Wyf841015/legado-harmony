#ifndef LEGADO_SYNC_HTTP_H
#define LEGADO_SYNC_HTTP_H

#include <string>
#include <vector>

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
};

/**
 * 同步执行一次 HTTP 请求，阻塞直到拿到结果。
 *
 * 失败时返回以 "[synchttp]" 开头的可读错误串（不抛异常、不返回空串，
 * 免得书源把错误信息当正文吃进去）。
 */
std::string SyncRequest(const SyncRequestOptions& opt);

/** 系统有没有可用的 libcurl（决定 HTTPS 能不能走） */
bool CurlAvailable();

}  // namespace legado

#endif  // LEGADO_SYNC_HTTP_H
