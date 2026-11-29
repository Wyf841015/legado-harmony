// N-API 桥接：把 C++ 的同步 HTTP 暴露给 ArkTS。
//
// 导出（module: libentry.so）：
//   probeLibraries(): string            —— 探测系统库，返回多行报告
//   curlAvailable(): boolean            —— HTTPS 是否可用
//   syncRequest(options: object): string —— 同步 HTTP，阻塞返回响应体
//
// ArkTS 侧（utils/SyncHttp.ets）再包一层，给 JsInterp 的 java.ajax 用。
#include <string>
#include <vector>

#include "napi/native_api.h"
#include "probe.h"
#include "sync_http.h"
#include "tls_http.h"

namespace {

// 从 napi object 里读字符串属性（缺省空串）
std::string GetStrProp(napi_env env, napi_value obj, const char* key) {
  napi_value val = nullptr;
  if (napi_get_named_property(env, obj, key, &val) != napi_ok || val == nullptr) {
    return "";
  }
  napi_valuetype t = napi_undefined;
  napi_typeof(env, val, &t);
  if (t != napi_string) {
    return "";
  }
  size_t len = 0;
  napi_get_value_string_utf8(env, val, nullptr, 0, &len);
  std::string out(len, '\0');
  size_t copied = 0;
  napi_get_value_string_utf8(env, val, &out[0], len + 1, &copied);
  out.resize(copied);
  return out;
}

int GetIntProp(napi_env env, napi_value obj, const char* key, int fallback) {
  napi_value val = nullptr;
  if (napi_get_named_property(env, obj, key, &val) != napi_ok || val == nullptr) {
    return fallback;
  }
  napi_valuetype t = napi_undefined;
  napi_typeof(env, val, &t);
  if (t != napi_number) {
    return fallback;
  }
  int32_t n = fallback;
  napi_get_value_int32(env, val, &n);
  return n;
}

// 从 napi array 里读字符串数组
std::vector<std::string> GetStrArrayProp(napi_env env, napi_value obj, const char* key) {
  std::vector<std::string> out;
  napi_value arr = nullptr;
  if (napi_get_named_property(env, obj, key, &arr) != napi_ok || arr == nullptr) {
    return out;
  }
  bool isArray = false;
  napi_is_array(env, arr, &isArray);
  if (!isArray) {
    return out;
  }
  uint32_t len = 0;
  napi_get_array_length(env, arr, &len);
  for (uint32_t i = 0; i < len; ++i) {
    napi_value item = nullptr;
    if (napi_get_element(env, arr, i, &item) != napi_ok || item == nullptr) {
      continue;
    }
    size_t slen = 0;
    napi_get_value_string_utf8(env, item, nullptr, 0, &slen);
    std::string s(slen, '\0');
    size_t copied = 0;
    napi_get_value_string_utf8(env, item, &s[0], slen + 1, &copied);
    s.resize(copied);
    out.push_back(s);
  }
  return out;
}

napi_value MakeString(napi_env env, const std::string& s) {
  napi_value out = nullptr;
  napi_create_string_utf8(env, s.c_str(), s.size(), &out);
  return out;
}

// probeLibraries()
napi_value ProbeLibrariesNapi(napi_env env, napi_callback_info info) {
  return MakeString(env, legado::ProbeLibraries());
}

// tlsCompiledIn() —— mbedTLS 是否编进了本次构建
napi_value TlsCompiledInNapi(napi_env env, napi_callback_info info) {
  napi_value out = nullptr;
  napi_get_boolean(env, legado::TlsCompiledIn(), &out);
  return out;
}

// curlAvailable()
napi_value CurlAvailableNapi(napi_env env, napi_callback_info info) {
  napi_value out = nullptr;
  napi_get_boolean(env, legado::CurlAvailable(), &out);
  return out;
}

// syncRequest(options)
napi_value SyncRequestNapi(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value args[1] = {nullptr};
  napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
  if (argc < 1 || args[0] == nullptr) {
    return MakeString(env, "[synchttp] 缺少参数");
  }
  legado::SyncRequestOptions opt;
  opt.url = GetStrProp(env, args[0], "url");
  if (opt.url.empty()) {
    return MakeString(env, "[synchttp] url 为空");
  }
  const std::string method = GetStrProp(env, args[0], "method");
  if (!method.empty()) {
    opt.method = method;
  }
  opt.body = GetStrProp(env, args[0], "body");
  opt.userAgent = GetStrProp(env, args[0], "userAgent");
  opt.cookie = GetStrProp(env, args[0], "cookie");
  opt.referer = GetStrProp(env, args[0], "referer");
  opt.headers = GetStrArrayProp(env, args[0], "headers");
  opt.timeoutMs = GetIntProp(env, args[0], "timeoutMs", 15000);
  return MakeString(env, legado::SyncRequest(opt));
}

}  // namespace

static napi_value Init(napi_env env, napi_value exports) {
  napi_property_descriptor desc[] = {
      {"probeLibraries", nullptr, ProbeLibrariesNapi, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"curlAvailable", nullptr, CurlAvailableNapi, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"tlsCompiledIn", nullptr, TlsCompiledInNapi, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"syncRequest", nullptr, SyncRequestNapi, nullptr, nullptr, nullptr, napi_default, nullptr},
  };
  napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
  return exports;
}

static napi_module demoModule = {
    .nm_version = 1,
    .nm_flags = 0,
    .nm_filename = nullptr,
    .nm_register_func = Init,
    .nm_modname = "entry",
    .nm_priv = nullptr,
    .reserved = {0},
};

extern "C" __attribute__((constructor)) void RegisterEntryModule(void) {
  napi_module_register(&demoModule);
}
