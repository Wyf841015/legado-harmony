#ifndef LEGADO_TLS_HTTP_H
#define LEGADO_TLS_HTTP_H

#include <string>

#include "sync_http.h"

namespace legado {

/** 编译时是否带上了 mbedTLS（CMake 找不到源码时为 false） */
bool TlsCompiledIn();

/**
 * 用 mbedTLS 做一次同步 HTTPS 请求，阻塞到响应读完。
 *
 * 只处理 https://；传 http:// 进来会返回错误串，让调用方回退到 raw socket。
 * 失败返回以 "[synchttp]" 开头的可读错误串。
 */
std::string HttpsRequest(const SyncRequestOptions& opt);

}  // namespace legado

#endif  // LEGADO_TLS_HTTP_H
