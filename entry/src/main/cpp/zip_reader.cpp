#include "zip_reader.h"

#include <sys/stat.h>
#include <unistd.h>
#include <zlib.h>

#include <cstdint>
#include <cstdio>
#include <cstring>

namespace legado {
namespace {

constexpr uint32_t kEocdSig = 0x06054b50;      // PK\5\6
constexpr uint32_t kCentralSig = 0x02014b50;   // PK\1\2
constexpr uint32_t kLocalSig = 0x04034b50;     // PK\3\4

uint16_t ReadU16(const std::string& b, size_t off) {
  if (off + 2 > b.size()) return 0;
  return static_cast<uint16_t>(static_cast<uint8_t>(b[off]) |
                              (static_cast<uint8_t>(b[off + 1]) << 8));
}

uint32_t ReadU32(const std::string& b, size_t off) {
  if (off + 4 > b.size()) return 0;
  return static_cast<uint32_t>(static_cast<uint8_t>(b[off])) |
         (static_cast<uint32_t>(static_cast<uint8_t>(b[off + 1])) << 8) |
         (static_cast<uint32_t>(static_cast<uint8_t>(b[off + 2])) << 16) |
         (static_cast<uint32_t>(static_cast<uint8_t>(b[off + 3])) << 24);
}

bool ReadWholeFile(const std::string& path, std::string* out) {
  FILE* f = fopen(path.c_str(), "rb");
  if (f == nullptr) return false;
  if (fseek(f, 0, SEEK_END) != 0) {
    fclose(f);
    return false;
  }
  long size = ftell(f);
  if (size < 0) {
    fclose(f);
    return false;
  }
  rewind(f);
  out->resize(static_cast<size_t>(size));
  size_t read = size > 0 ? fread(&(*out)[0], 1, static_cast<size_t>(size), f) : 0;
  fclose(f);
  out->resize(read);
  return true;
}

bool MakeDirs(const std::string& dir) {
  if (dir.empty()) return false;
  std::string cur;
  for (size_t i = 0; i < dir.size(); ++i) {
    cur.push_back(dir[i]);
    if (dir[i] == '/' && cur.size() > 1) {
      mkdir(cur.c_str(), 0755);
    }
  }
  mkdir(dir.c_str(), 0755);
  struct stat st {};
  return stat(dir.c_str(), &st) == 0 && S_ISDIR(st.st_mode);
}

// raw deflate（无 zlib 头）解压：ZIP 的 method 8 就是这个格式
bool InflateRaw(const char* data, size_t inLen, size_t outLen, std::string* out) {
  out->assign(outLen, '\0');
  z_stream s{};
  if (inflateInit2(&s, -MAX_WBITS) != Z_OK) return false;
  s.next_in = reinterpret_cast<Bytef*>(const_cast<char*>(data));
  s.avail_in = static_cast<uInt>(inLen);
  s.next_out = reinterpret_cast<Bytef*>(&(*out)[0]);
  s.avail_out = static_cast<uInt>(outLen);
  int rc = inflate(&s, Z_FINISH);
  size_t produced = outLen - s.avail_out;
  inflateEnd(&s);
  if (rc != Z_STREAM_END && rc != Z_OK && rc != Z_BUF_ERROR) return false;
  out->resize(produced);
  return true;
}

struct Entry {
  std::string name;
  uint16_t method = 0;
  uint32_t compressedSize = 0;
  uint32_t uncompressedSize = 0;
  uint32_t localOffset = 0;
  bool isDir = false;
};

// 解析中央目录。失败返回 false 并写 err
bool ParseCentral(const std::string& buf, std::vector<Entry>* entries, std::string* err) {
  // EOCD 在文件尾部，注释最长 65535，从后往前找签名
  if (buf.size() < 22) {
    if (err) *err = "文件太小，不是 zip";
    return false;
  }
  size_t eocd = std::string::npos;
  size_t lowest = buf.size() >= 22 + 65535 ? buf.size() - 22 - 65535 : 0;
  for (size_t i = buf.size() - 22 + 1; i-- > lowest;) {
    if (ReadU32(buf, i) == kEocdSig) {
      eocd = i;
      break;
    }
  }
  if (eocd == std::string::npos) {
    if (err) *err = "找不到 zip 中央目录（不是有效 zip）";
    return false;
  }
  uint16_t count = ReadU16(buf, eocd + 10);
  uint32_t cdOffset = ReadU32(buf, eocd + 16);
  size_t p = cdOffset;
  for (uint16_t i = 0; i < count; ++i) {
    if (ReadU32(buf, p) != kCentralSig) {
      if (err) *err = "中央目录条目损坏";
      return false;
    }
    uint16_t flags = ReadU16(buf, p + 8);
    uint16_t method = ReadU16(buf, p + 10);
    uint32_t csize = ReadU32(buf, p + 20);
    uint32_t usize = ReadU32(buf, p + 24);
    uint16_t nameLen = ReadU16(buf, p + 28);
    uint16_t extraLen = ReadU16(buf, p + 30);
    uint16_t commentLen = ReadU16(buf, p + 32);
    uint32_t localOff = ReadU32(buf, p + 42);
    if (p + 46 + nameLen > buf.size()) {
      if (err) *err = "中央目录越界";
      return false;
    }
    Entry e;
    e.name = buf.substr(p + 46, nameLen);
    e.method = method;
    e.compressedSize = csize;
    e.uncompressedSize = usize;
    e.localOffset = localOff;
    e.isDir = !e.name.empty() && e.name.back() == '/';
    if ((flags & 0x0001) != 0) {
      if (err) *err = "加密 zip 不支持";
      return false;
    }
    entries->push_back(e);
    p += 46 + nameLen + extraLen + commentLen;
  }
  return true;
}

// 按中央目录里的偏移取条目数据（不依赖本地头里的 size 字段，有些打包工具写 0）
bool ReadEntryData(const std::string& buf, const Entry& e, std::string* out, std::string* err) {
  size_t p = e.localOffset;
  if (ReadU32(buf, p) != kLocalSig) {
    if (err) *err = "本地头损坏：" + e.name;
    return false;
  }
  uint16_t nameLen = ReadU16(buf, p + 26);
  uint16_t extraLen = ReadU16(buf, p + 28);
  size_t dataOff = p + 30 + nameLen + extraLen;
  if (dataOff + e.compressedSize > buf.size()) {
    if (err) *err = "条目数据越界：" + e.name;
    return false;
  }
  const char* data = buf.data() + dataOff;
  if (e.method == 0) {  // 存储
    out->assign(data, e.compressedSize);
    return true;
  }
  if (e.method == 8) {  // deflate
    return InflateRaw(data, e.compressedSize, e.uncompressedSize, out);
  }
  if (err) *err = "不支持的压缩方式 " + std::to_string(e.method) + "：" + e.name;
  return false;
}

// 防止 ../ 逃出目标目录
std::string SafeJoin(const std::string& dir, const std::string& name) {
  std::string out = dir;
  if (!out.empty() && out.back() != '/') out.push_back('/');
  std::string part;
  for (size_t i = 0; i <= name.size(); ++i) {
    char c = i < name.size() ? name[i] : '/';
    if (c == '/') {
      if (part.empty() || part == ".") {
        part.clear();
        continue;
      }
      if (part == "..") {
        part.clear();
        continue;  // 直接丢弃上跳，宁可平铺也不逃出目录
      }
      out += part;
      out.push_back('/');
      part.clear();
    } else {
      part.push_back(c);
    }
  }
  if (!out.empty() && out.back() == '/' && name.back() != '/') out.pop_back();
  return out;
}

}  // namespace

std::vector<std::string> ZipListEntries(const std::string& zipPath, std::string* err) {
  std::vector<std::string> names;
  std::string buf;
  if (!ReadWholeFile(zipPath, &buf)) {
    if (err) *err = "打不开文件：" + zipPath;
    return names;
  }
  std::vector<Entry> entries;
  if (!ParseCentral(buf, &entries, err)) return names;
  for (const Entry& e : entries) {
    if (!e.isDir) names.push_back(e.name);
  }
  return names;
}

bool ZipReadEntry(const std::string& zipPath, const std::string& entryName, std::string* out,
                  std::string* err) {
  if (out == nullptr) return false;
  out->clear();
  std::string buf;
  if (!ReadWholeFile(zipPath, &buf)) {
    if (err) *err = "打不开文件：" + zipPath;
    return false;
  }
  std::vector<Entry> entries;
  if (!ParseCentral(buf, &entries, err)) return false;
  const Entry* hit = nullptr;
  for (const Entry& e : entries) {
    if (!e.isDir && e.name == entryName) {
      hit = &e;
      break;
    }
  }
  if (hit == nullptr) {
    if (err) *err = "包内找不到：" + entryName;
    return false;
  }
  return ReadEntryData(buf, *hit, out, err);
}

int ZipExtractAll(const std::string& zipPath, const std::string& destDir, std::string* err) {
  std::string buf;
  if (!ReadWholeFile(zipPath, &buf)) {
    if (err) *err = "打不开文件：" + zipPath;
    return 0;
  }
  std::vector<Entry> entries;
  if (!ParseCentral(buf, &entries, err)) return 0;
  if (!MakeDirs(destDir)) {
    if (err) *err = "建目录失败：" + destDir;
    return 0;
  }
  int ok = 0;
  for (const Entry& e : entries) {
    std::string target = SafeJoin(destDir, e.name);
    if (e.isDir) {
      MakeDirs(target);
      continue;
    }
    std::string data;
    std::string localErr;
    if (!ReadEntryData(buf, e, &data, &localErr)) {
      if (err && err->empty()) *err = localErr;
      continue;
    }
    size_t slash = target.find_last_of('/');
    if (slash != std::string::npos) MakeDirs(target.substr(0, slash));
    FILE* f = fopen(target.c_str(), "wb");
    if (f == nullptr) {
      if (err && err->empty()) *err = "写不出去：" + target;
      continue;
    }
    if (!data.empty()) fwrite(data.data(), 1, data.size(), f);
    fclose(f);
    ++ok;
  }
  return ok;
}

}  // namespace legado
