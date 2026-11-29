#ifndef LEGADO_PROBE_H
#define LEGADO_PROBE_H

#include <string>

namespace legado {

// 探测系统可用的 HTTP/TLS 库，返回 "库名:YES/NO(错误)[关键符号]" 的多行报告
std::string ProbeLibraries();

}  // namespace legado

#endif  // LEGADO_PROBE_H
