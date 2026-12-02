// ── ZIP 同步读取（对应上游 junrar/commons-compress 那一族 java.* 接口）──
//
// 为什么自己解 ZIP：书源里 `java.unzipFile()` / `java.getZipStringContent()` 是
// **同步**调用（脚本求值中直接拿结果），而鸿蒙 `@ohos.zlib` 的解压接口全是异步
// Promise，在同步求值里没法用。NDK 自带 `libz`（sysroot 里有 zlib.h + libz.so），
// 于是这里直接把中央目录读出来、按条 raw-inflate。
//
// 支持范围（够书源用，明确不支持就报错，不猜）：
//   · 存储（method 0）与 deflate（method 8）两种压缩方式；
//   · 不支持 ZIP64（书源里的整本 txt 压缩包远小于 4G）；
//   · 不支持加密条目（加密包书源也没法直接读）；
//   · 文件名按 UTF-8 处理（Windows 打包的 GBK 文件名会乱码，但内容是好的）。
#ifndef LEGADO_ZIP_READER_H
#define LEGADO_ZIP_READER_H

#include <string>
#include <vector>

namespace legado {

// 列条目名（不含目录条目）；失败返回空并写 err
std::vector<std::string> ZipListEntries(const std::string& zipPath, std::string* err);

// 读单个条目的原始字节；找不到/不支持时 out 为空并写 err
bool ZipReadEntry(const std::string& zipPath, const std::string& entryName,
                  std::string* out, std::string* err);

// 解压全部条目到 destDir（自动建目录）；返回成功解出的文件数，错误写 err
int ZipExtractAll(const std::string& zipPath, const std::string& destDir, std::string* err);

}  // namespace legado

#endif  // LEGADO_ZIP_READER_H
