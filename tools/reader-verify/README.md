# 阅读器 ViewModel 验证

`entry/src/main/ets/viewmodel/ReadBookViewModel.ets` 的逻辑验证（Node 直接跑真代码）。

`.compiler` 只能证明「类型没写错」，证明不了「翻章/进度/切段算得对」。
所以这里用 `.compiler` 自带的 ohos-typescript 把 **ReadBookViewModel + 它依赖的 core/theme/utils 真实源码**
转成 CJS，再把 IO 边界（DB、章节缓存、HTTP、本地文件）换成假模块，跑断言。

```bash
cd /vol3/1000/hermes/legado-harmony
node tools/reader-verify/build.js   # 转译 + 生成假模块到 tools/reader-verify/out/
node tools/reader-verify/test.js    # 跑断言
```

预期输出：`全部通过：130 条断言 / 24 组用例`。

## 覆盖的调用链

| 用例 | 验的是什么 |
|---|---|
| 缓存命中优先 / 本地书 / 网络书 | 三路加载链的优先级与互斥（缓存命中不再读文件 / 不发请求） |
| 网络失败 / 缺书源 / 目录为空 / 书不存在 | 错误分支都有可读文案，且 contentSource 归 NONE |
| 上下章切换 / 卷名跳过 / 预取 | `isVolume` 跳章、进度复位、±1 章正文进缓存 |
| 进度保存与恢复 | `durChapterPos` 是**字符偏移**；重开会话回到同一位置 |
| 滚动增量换算 | onScroll 的增量 → 累计偏移 → 字符偏移（含 clamp 与符号常量） |
| 进度自动保存节流 | 3 秒窗口内不重复写库，越过窗口后写一次 |
| 段落切分 / 去重复标题 | 空行丢弃、行首尾全角空格 trim、首段不缩进、charCount 口径 |
| 替换净化 / 净化开关落库 | 正则与纯文本规则、坏正则只跳过不中断、开关回写 ReadConfig |
| 繁简转换 | t2s / s2t 走 utils/CjkConvert 真表，且切换后重算段落 |
| 重新分段 | 错断合并、引号对话切段、英文句点修正 |
| 阅读设置 | 字号/行距/段距 clamp、主题与字体持久化、脏 JSON 回落 |
| 点击分区 / 目录窗口 / 百分比文案 | 一期交互的边界值 |

## 假模块（在 build.js 里以字符串形式定义）

`data/db/DbProvider`、`data/repository/{Book,Chapter,BookSource}Repository`、`data/dao/ReplaceRuleDao`、
`service/ChapterCache`、`book/TxtParser`、`rule/engine/AnalyzeRule`、`net/HttpClient`、`utils/FileUtils`。

假模块只做两件事：从 `globalThis.__readerFake` 取夹具、把调用记进 `calls`。
断言里既检查状态字段，也检查「该调的调了 / 不该调的没调」（三路互斥就是这么验的）。

改真实源码后不需要动这里，重跑 build 即可；改了构造函数签名才需要同步假模块。
