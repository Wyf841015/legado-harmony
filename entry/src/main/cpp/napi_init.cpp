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
#include "zip_reader.h"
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

// 把 JS 传进来的 options 对象填进 C++ 结构（syncRequest / syncRequestBase64 共用）
bool FillSyncOptions(napi_env env, napi_value arg, legado::SyncRequestOptions* opt) {
  if (arg == nullptr) {
    return false;
  }
  opt->url = GetStrProp(env, arg, "url");
  if (opt->url.empty()) {
    return false;
  }
  const std::string method = GetStrProp(env, arg, "method");
  if (!method.empty()) {
    opt->method = method;
  }
  opt->body = GetStrProp(env, arg, "body");
  opt->userAgent = GetStrProp(env, arg, "userAgent");
  opt->cookie = GetStrProp(env, arg, "cookie");
  opt->referer = GetStrProp(env, arg, "referer");
  opt->headers = GetStrArrayProp(env, arg, "headers");
  opt->timeoutMs = GetIntProp(env, arg, "timeoutMs", 15000);
  return true;
}

// syncRequest(options) —— 响应体按 UTF-8 文本交给 JS（书源 @js 里的 java.ajax 走这条）
napi_value SyncRequestNapi(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value args[1] = {nullptr};
  napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
  if (argc < 1 || args[0] == nullptr) {
    return MakeString(env, "[synchttp] 缺少参数");
  }
  legado::SyncRequestOptions opt;
  if (!FillSyncOptions(env, args[0], &opt)) {
    return MakeString(env, "[synchttp] url 为空");
  }
  return MakeString(env, legado::SyncRequest(opt));
}

// syncRequestBase64(options) —— 响应体以 base64 回传
//
// 给二进制内容用（字体/图片/压缩包）：SyncRequest 走 napi_create_string_utf8，
// TTF 里的 0x80 以上字节会被替换成 U+FFFD，字体解析必然失败。
// base64 是纯 ASCII，过 JS 字符串边界不变形。
napi_value SyncRequestBase64Napi(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value args[1] = {nullptr};
  napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
  if (argc < 1 || args[0] == nullptr) {
    return MakeString(env, "[synchttp] 缺少参数");
  }
  legado::SyncRequestOptions opt;
  if (!FillSyncOptions(env, args[0], &opt)) {
    return MakeString(env, "[synchttp] url 为空");
  }
  return MakeString(env, legado::SyncRequestBase64(opt));
}

}  // namespace


namespace {

// zip 读取结果要过 JS 字符串边界：二进制先转 base64（与 syncRequestBase64 同一套约定）
std::string Base64EncodeForZip(const std::string& input) {
  static const char* kTable =
      "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  std::string out;
  out.reserve(((input.size() + 2) / 3) * 4);
  size_t i = 0;
  while (i + 3 <= input.size()) {
    uint32_t v = (static_cast<uint8_t>(input[i]) << 16) |
                 (static_cast<uint8_t>(input[i + 1]) << 8) |
                 static_cast<uint8_t>(input[i + 2]);
    out.push_back(kTable[(v >> 18) & 0x3F]);
    out.push_back(kTable[(v >> 12) & 0x3F]);
    out.push_back(kTable[(v >> 6) & 0x3F]);
    out.push_back(kTable[v & 0x3F]);
    i += 3;
  }
  if (i + 1 == input.size()) {
    uint32_t v = static_cast<uint8_t>(input[i]) << 16;
    out.push_back(kTable[(v >> 18) & 0x3F]);
    out.push_back(kTable[(v >> 12) & 0x3F]);
    out.append("==");
  } else if (i + 2 == input.size()) {
    uint32_t v = (static_cast<uint8_t>(input[i]) << 16) |
                 (static_cast<uint8_t>(input[i + 1]) << 8);
    out.push_back(kTable[(v >> 18) & 0x3F]);
    out.push_back(kTable[(v >> 12) & 0x3F]);
    out.push_back(kTable[(v >> 6) & 0x3F]);
    out.push_back('=');
  }
  return out;
}

// 取第 idx 个字符串参数（没有给空串）
std::string ArgString(napi_env env, napi_value* args, size_t argc, size_t idx) {
  if (idx >= argc || args[idx] == nullptr) return std::string();
  size_t len = 0;
  if (napi_get_value_string_utf8(env, args[idx], nullptr, 0, &len) != napi_ok) {
    return std::string();
  }
  std::string out(len, '\0');
  napi_get_value_string_utf8(env, args[idx], &out[0], len + 1, &len);
  out.resize(len);
  return out;
}

// zipList(path) → JSON 数组文本（条目名）
napi_value ZipListNapi(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value args[1] = {nullptr};
  napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
  std::string path = ArgString(env, args, argc, 0);
  std::string err;
  std::vector<std::string> names = legado::ZipListEntries(path, &err);
  std::string json = "[";
  for (size_t i = 0; i < names.size(); ++i) {
    if (i > 0) json.push_back(',');
    json.push_back('"');
    for (char c : names[i]) {
      if (c == '"' || c == '\\') json.push_back('\\');
      if (c == '\n') {
        json += "\\n";
      } else {
        json.push_back(c);
      }
    }
    json.push_back('"');
  }
  json.push_back(']');
  return MakeString(env, json);
}

// zipReadEntry(path, entryName) → base64（失败空串）
napi_value ZipReadEntryNapi(napi_env env, napi_callback_info info) {
  size_t argc = 2;
  napi_value args[2] = {nullptr, nullptr};
  napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
  std::string path = ArgString(env, args, argc, 0);
  std::string name = ArgString(env, args, argc, 1);
  std::string out;
  std::string err;
  if (!legado::ZipReadEntry(path, name, &out, &err)) {
    return MakeString(env, "");
  }
  return MakeString(env, Base64EncodeForZip(out));
}

// zipExtractAll(path, destDir) → 解出的文件数（0 表示失败）
napi_value ZipExtractAllNapi(napi_env env, napi_callback_info info) {
  size_t argc = 2;
  napi_value args[2] = {nullptr, nullptr};
  napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
  std::string path = ArgString(env, args, argc, 0);
  std::string dest = ArgString(env, args, argc, 1);
  std::string err;
  int count = legado::ZipExtractAll(path, dest, &err);
  napi_value out = nullptr;
  napi_create_int32(env, count, &out);
  return out;
}

}  // namespace

static napi_value Init(napi_env env, napi_value exports) {
  napi_property_descriptor desc[] = {
      {"probeLibraries", nullptr, ProbeLibrariesNapi, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"curlAvailable", nullptr, CurlAvailableNapi, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"tlsCompiledIn", nullptr, TlsCompiledInNapi, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"syncRequest", nullptr, SyncRequestNapi, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"syncRequestBase64", nullptr, SyncRequestBase64Napi, nullptr, nullptr, nullptr, napi_default,
       nullptr},
      {"zipList", nullptr, ZipListNapi, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"zipReadEntry", nullptr, ZipReadEntryNapi, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"zipExtractAll", nullptr, ZipExtractAllNapi, nullptr, nullptr, nullptr, napi_default,
       nullptr},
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
