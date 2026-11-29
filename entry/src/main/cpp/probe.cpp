// 系统库探测：确认鸿蒙设备上到底有哪些可用的 TLS / HTTP 库能被 dlopen 加载。
//
// 背景：NDK sysroot 里没有 libcurl / libssl / libcrypto，同步 HTTPS 只有三条路
//   ① 移植 mbedTLS 自己编译（工程量大，但完全可控）
//   ② dlopen 系统的 curl/openssl（如果有，成本最低）
//   ③ 放弃同步，改成预取缓存（协议 URL 动态计算时不可靠）
// 这个文件只为路线 ② 做可行性验证：把候选 soname 挨个试一遍，返回结果给 ArkTS。
#include <dlfcn.h>
#include <string>
#include <vector>

#include "probe.h"

namespace legado {

// 候选库名。不同 OpenHarmony 版本命名不一（有的带版本后缀，有的不带）。
static const char* kCandidates[] = {
    "libcurl.so",
    "libcurl.so.4",
    "libssl.so",
    "libssl.so.3",
    "libcrypto.so",
    "libcrypto.so.3",
    "libmbedtls.so",
    "libmbedcrypto.so",
    "libnet.so",
    "libnetstack.so",
};

std::string ProbeLibraries() {
  std::string out;
  const int n = static_cast<int>(sizeof(kCandidates) / sizeof(kCandidates[0]));
  for (int i = 0; i < n; ++i) {
    const char* name = kCandidates[i];
    void* h = dlopen(name, RTLD_NOW);
    if (h == nullptr) {
      const char* err = dlerror();
      out += name;
      out += ":NO";
      if (err != nullptr) {
        out += "(";
        out += err;
        out += ")";
      }
    } else {
      out += name;
      out += ":YES";
      // 顺手确认关键符号在不在，避免「库能加载但是空壳」
      if (std::string(name).find("curl") != std::string::npos) {
        if (dlsym(h, "curl_easy_init") != nullptr) {
          out += "[easy_init]";
        }
        if (dlsym(h, "curl_easy_perform") != nullptr) {
          out += "[perform]";
        }
      } else if (std::string(name).find("ssl") != std::string::npos) {
        if (dlsym(h, "TLS_client_method") != nullptr) {
          out += "[TLS_client_method]";
        }
      }
      dlclose(h);
    }
    out += "\n";
  }
  return out;
}

}  // namespace legado
