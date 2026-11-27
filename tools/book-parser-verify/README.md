# 本地书解析器验证（PDF / UMD / Markdown）

`entry/src/main/ets/book/{PdfParser,UmdParser,MarkdownParser}.ets` 的逻辑验证。
`.compiler` 只能证明「类型没写错」，证明不了「PDF 抽出来的字对不对、UMD 章节切得对不对、
Markdown 两条通道有没有漂移」，所以这里用 `.compiler` 自带的 ohos-typescript 把**真实源码**
转成 CJS，把平台边界（文件 IO / zlib / crypto / TextEncoder）换成转调 Node 的假模块，跑断言。

```bash
cd /vol3/1000/hermes/legado-harmony
python3 tools/book-parser-verify/make-fixtures.py   # 生成夹具（含手写 PDF / UMD）
node tools/book-parser-verify/build.js              # 转译 + 生成假模块到 out/
node tools/book-parser-verify/test.js               # 跑断言
```

预期输出：`全部通过：131 条断言`。

## 夹具从哪来

| 文件 | 来源 | 验的是什么 |
|---|---|---|
| `notes.md` | 本脚本手写 | frontmatter / 围栏 / 表格 / 列表 / 图片 / setext / 软换行 / 危险标签 |
| `book.umd` | 脚本按 bioask 的块结构拼装 | 头部元数据、章节偏移+标题、zlib 正文块、封面、U+2029 换行 |
| `basic.pdf` | 脚本手写 | 经典 xref + Helvetica（WinAnsi 单字节）+ FlateDecode |
| `cid.pdf` | 脚本手写 | Type0 / Identity-H + ToUnicode CMap（bfchar / bfrange 数组形式） |
| `objstm.pdf` | 脚本手写 | 对象流 `/Type /ObjStm` + xref 流 `/Type /XRef`（PDF 1.5+ 的两条硬路径） |
| `rawdeflate.pdf` | 脚本手写 | **裸 deflate**（无 zlib 头）内容流 → 走纯 ArkTS inflate 兜底 |
| `nocmap.pdf` | 脚本手写 | Identity-H 但无 ToUnicode：必须「报字体不可解」且**不输出乱码** |
| `enc.pdf` | 脚本手写 | `/Encrypt`：必须明确报「已加密」 |
| `real.pdf` | 本机真实 PDF（shared-mime-info 规范） | 真文件不崩：17 页、xref 流 + 对象流、正文关键词与字母占比 |

## 假模块（build.js 里以字符串定义）

`@kit.CoreFileKit`（转调 node fs，行为对齐 `fileIo.read(fd, ArrayBuffer, {offset,length})`）、
`@kit.BasicServicesKit`（`zlib.createZipSync().uncompress` 转调 `zlib.inflateSync`，输出缓冲区
不够时按真实行为抛 17800007）、`@kit.ArkTS`（util.TextEncoder/TextDecoder）、
`@kit.CryptoArchitectureKit`（createMd）、`utils/FileUtils`（getLength / readHead / readBytes）。

改真实源码后不需要动这里，重跑 build 即可；只有换了平台 API 才需要同步假模块。
