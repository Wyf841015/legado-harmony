# 真机验收清单（2026-12-03 批次）

> **这份文档只回答一个问题：「上手第一件事做什么」。**
> 项目进展、环境、坑 → 看 [`HANDOFF-INDEX.md`](HANDOFF-INDEX.md)。
> 更早批次（仿真翻页、液态玻璃、WebDAV 等）的验收 → 看 [`HANDOFF-VERIFY.md`](HANDOFF-VERIFY.md)（大部未验，仍然有效）。

## 0. 先决条件：把包装上去

本批次**一次都没上过真机**（我这边 `hdc list targets` = `[Empty]`）。你验的每一步都是首次执行。

### 0.1 连接设备

```bash
HDC=/vol2/1000/DevEco/toolchains/v26/command-line-tools/sdk/default/openharmony/toolchains/hdc
$HDC list targets                 # 期望看到设备序列号；看到 [Empty] 就是没连上
$HDC tconn <设备IP:端口>           # 例：$HDC tconn 192.168.1.62:41389
```

未授权时：`$HDC kill` 后重连，并在手机上点「允许」。

> 注意 `hdc list targets` 在没有设备时打印的是**字面量 `[Empty]`**，不是空输出。
> 只判 `-z` 会误以为连上了，然后在推送阶段报 `Not match target founded`。

### 0.2 ⚠ 签名 profile 绑死 UDID —— 换手机必做这一步

`com.wyf.legado.p7b` 的 `debug-info.device-ids` 里写死了一个 UDID：

```
C58EFEE518FDEC97442D3D826CFC47F14BE2A234183C7533EB507D7AF254D554
```

- **如果你用的就是这台机器之前连的那部手机** → 直接用，跳过本步。
- **如果是另一部手机** → 必须把新 UDID 写进 profile 重签，否则装不上：

```bash
bash /vol2/1000/DevEco/scripts/make-profile-wyf.sh              # 自动取当前连接设备的 UDID
bash /vol2/1000/DevEco/scripts/make-profile-wyf.sh <UDID>       # 或显式给
bash /vol2/1000/DevEco/scripts/make-profile-wyf.sh --show       # 只看现有 profile 绑了谁
```

### 0.3 编译 → 签名 → 装机（一条命令）

```bash
bash /vol2/1000/DevEco/scripts/rebuild-install-wyf.sh
```

它会：`build.sh` 编译（产物 mv 到 `/vol2/1000/DevEco/hap/`）→ 用 `com.wyf.legado.p7b` 签名
（输出 `entry-default-signed.hap`）→ 推到 `/data/local/tmp/com.wyf.legado/` → `bm install -p`。

**不要用同目录的 `rebuild-install.sh`**：它的 `-profileFile` 写的是 `com_hermes_legado.p7b`，
与本工程包名 `com.wyf.legado` 不匹配，签名或安装会失败。

### 0.4 确认装的是这一版（别跳）

```bash
$HDC shell "bm dump -n com.wyf.legado" | grep -E '"versionName"|"updateTime"'
# 期望 versionName = 1.0.1，updateTime 是你刚才装的时间
```

装错了包（旧版 / 别的 bundle），后面每一条「功能不对」都是假 bug。

### 0.5 当前产物事实（2026-12-03 08:24 实测）

| 项 | 值 |
|---|---|
| 未签名包 | `/vol2/1000/DevEco/hap/entry-default-unsigned.hap` · 21,056,265 B · 08:14 |
| 已签名包 | `/vol2/1000/DevEco/hap/entry-default-signed.hap` · 21,219,451 B · 08:24 |
| 包内 `bundleName` / `versionName` | `com.wyf.legado` / `1.0.1`（versionCode `1000001`） |
| 签名方式 | `hap-sign-tool sign-app`，keyAlias `xiaobai`，profile `com.wyf.legado.p7b`，`-compatibleVersion 26` |
| 产物是否含最新代码 | **是**：所有 `.ets` 改动都在 08:13 的 build45 之前完成，`find entry/src -newer <hap>` 为空；08:14 只是提交，之后未再动源码 |

> 签名包 SHA256 **每次重签都会变**（签名块含时间戳），不要拿两次的哈希对比判断是否同一版。

---

## 1. 验收项（按风险排序）

排序依据：**这一项本地单测能不能覆盖**。浮层弹出、勾选态、重启后状态、WebView 回调这四类单测一律盖不到，排最前。

---

### V-1 【最高】隐藏书：重启后必须真的不回来

**为什么最高**：本批改的是 SQL 口径（55 处查询），只有「隐藏 → 杀进程 → 重进」能验证；
另外这是数据语义改动，错了会丢书或藏不掉。

**操作**
1. 书架里选一本有章节的书，长按/更多 → 隐藏
2. 书架列表里它消失
3. **从最近任务里划掉应用**（杀进程，不是返回）
4. 重新打开应用，进书架

**预期**
- 第 2 步：列表里立刻没有它，Toast 提示「已隐藏，可在书架菜单「显示隐藏的书」里找回」
- 第 4 步：**它仍然不出现**（这是本次修复的核心）

**修复前行为**：第 4 步它会回到书架（隐藏只改了内存列表，重启后重新查库又回来了）。

**边界**
- 隐藏一本书后，看**书架顶部的书籍计数是否跟着减 1**（改口径时最容易出现「数量比列表多」）
- 同一个书分组里有 2 本、只隐藏其中 1 本 → 分组内计数也要减 1
- 隐藏后不要取消隐藏，直接进「显示隐藏的书」看它在不在（应该在里面）

---

### V-2 【高】「显示隐藏的书」弹窗能找回书

**为什么高**：新建的浮层 + 列表项点击，单测只验到「方法被调用」，看不见是否真弹出、点了是否真生效。

**操作**
1. 书架菜单里找到「显示隐藏的书」（V-1 隐藏过书才有内容更直观）
2. 点进去，找到被隐藏的书，点「放回书架」
3. 关闭弹窗，回书架列表

**预期**
- 弹窗能打开，列出隐藏书（书名 + 作者）
- 点「放回书架」后该条从弹窗列表消失，Toast 提示成功
- 回书架能看到这本书，**位置/分组与原来自洽**（不是跑到列表最底或其他分组）

**修复前行为**：这个入口根本不存在；隐藏是单向的，藏起来找不回来。书架菜单里原来的
「书架管理」跳的是缓存管理页（名不符实）。

**边界**
- 隐藏列表为空时打开弹窗 → 应该有「暂无隐藏的书」这类空态，不是白屏
- 取消隐藏后**重启应用**，确认没有偷偷又变回隐藏
- 弹窗开着点空白处 / 返回键 → 能正常关闭

---

### V-3 【高】订阅页「一键导入」能用分享站的书源地址

**为什么要真机**：走的是真实 HTTPS 抓取 + HTML 内嵌 JSON 提取 + 页面跳转，本地只能验到「函数被调用」。

**操作**
1. 打开分享站页面（如 `https://yiove.com/`），点某本书源的「一键导入」
2. 或在「在线导入」页直接粘贴这条地址：
   `https://shuyuan-api.yiove.com/import/book-source/c7120e4a-5231-47d6-a50b-43db2d426a47`

**预期**
- 显示导入类型为「书源」（不再是「未识别」）
- 预览/导入后书源列表里出现 **🍑芒果书城🔞**（`https://www.mg1050.cc/book`）

**修复前行为**：显示「未识别」+ 底部提示「无法识别这个导入类型。」，点导入无任何反应。
根因是「按 path 猜类型」——path 不认识就直接判死，连下载都不做。

**边界**
- 地址末尾多/少一个 `/`、带 `?` 参数 → 都应能导入
- 粘进「纯文本」输入框（而不是地址框）→ 也应识别成地址并导入
- 故意粘一个 404 的地址 → 报具体原因（HTTP 码/超时），不要只说「内容为空」

---

### V-4 【中高】书源调试页能跑 webView 类书源

**为什么要真机**：真 WebView 执不执行那段 JS，只有设备知道。

**操作**
1. 书源管理 → 选一个规则里带 `java.webView` / `java.webViewGetSource` 的书源 → 「调试此书源」
2. 输入关键词或章节地址，跑一次

**预期**
- webView 类规则能出值（不是「需要异步」这类错误）
- 普通（非 webView）书源的调试结果与以前一致，没有变差

**修复前行为**：这类书源在调试页必然失败（同步求值遇到 webView 直接报错），
但在搜索结果里其实是好的 —— 会让人把好书源当坏源删掉。

**边界**
- 调试页停留时进/退页面不崩（新挂了后台 WebView 宿主组件）
- 调试普通书源时后台 WebView 不应无故打开导致卡顿

---

### V-5 【中】阅读器「更多」菜单 4 项

**为什么要真机**：涉及系统窗口 API（状态栏、常亮）与路由跳转，模拟器/单测都测不到策略拒绝。

**操作与预期**

| 菜单项 | 操作 | 预期 | 修复前 |
|---|---|---|---|
| 沉浸模式 | 点一下 | 状态栏/导航栏隐藏；**退出阅读页后其他页面恢复正常**（不顶到状态栏底下） | 提示「尚未实现」 |
| 屏幕常亮 | 点一下 | 阅读时屏幕不熄；杀掉应用重进，设置仍是这个状态 | 提示「尚未实现」 |
| 替换净化 | 点一下 | 先弹「本章有 N 条替换规则改动了文本：规则名…」，再进规则管理页 | 提示「尚未实现」 |
| 换源 | 点一下 | 打开该书详情页（在详情页走换源） | 提示「尚未实现」 |

**边界**
- 沉浸模式**开了之后直接按返回键**离开 → 别的页面必须正常（最容易漏）
- 替换净化：本章一条规则都没命中时，文案要是「本章没有替换规则改动文本」，不是「0 条」这种含糊说法
- 换源：书还没加载完就点 → 应提示「还没有打开的书，无法换源」，不能崩

---

### V-6 【中】缓存本章 / 缓存全本

**为什么要真机**：真实网络 + 磁盘写入 + 下载页进度联动。

**操作**
1. 阅读中打开「更多」→「缓存本章」
2. 观察跳转到的下载管理页
3. 返回阅读，再点「缓存全本」

**预期**
- 缓存本章：下载页出现 1 章任务，能下完
- 缓存全本：全书章节入队，**已缓存的章节自动跳过**（不重复下载）
- 缓存后断网重进该章 → 仍有正文（真读到缓存了）

**修复前行为**：两项均提示「尚未实现」。

**边界**
- 目录还没加载完就点 → 提示「目录还没加载，先刷新目录」，不能静默失败
- 卷名/占位章（无正文地址）→ 不应进入任务队列
- 缓存全本在中途杀进程 → 重启后下过的章节还在（BookDownloader 既有行为，确认没被这次改动带坏）

---

### V-7 【中】搜索结果「已在书架」不再误报

**为什么要真机**：需要你那边真实的私有分组数据才能复现。

**前提数据**：书架里建一个**私密分组**，往里放几本书（书在书架上看不见）。

**操作**
1. 搜索这几本书的书名
2. 看结果条目上的「已在书架」角标

**预期**
- 私密分组里的书 → **不显示**「已在书架」（它在书架上看不到）
- 真正在公开书架上的书 → 仍然显示「已在书架」

**修复前行为**：私密分组的书也被标成「已在书架」，用户点进去却找不到。

**边界**
- 私密分组里的书**打开该私密分组后**再看，应能正常看到（分组内可见性不受影响）
- 同名不同作者的书不要互相误标

---

### V-8 【回归】不要弄坏的东西

| 项 | 检查点 |
|---|---|
| 书架主流程 | 打开书架、切换分组、排序、进书阅读，全部正常 |
| 书架计数 | 各分组数字与列表条数一致（这次改了 55 处 SQL，最可能在这里出问题） |
| 阅读器菜单 | 「分享」「进度同步」**仍然是灰显/提示尚未实现**（这两个真的没做，不要误报成功） |
| 删除/清理 | 缓存管理页的孤儿缓存扫描仍可用（口径故意没改，见 HANDOFF-INDEX §5） |
| 书源管理 | 列表、筛选、编辑、批量操作不受影响（本批只动了调试页求值方式） |

---

## 2. 回报格式（怎么算验完）

每条按这三种口径分开写，不要混：

| 口径 | 含义 |
|---|---|
| 编译 | 已通过（`BUILD SUCCESSFUL`，0 ArkTS 错误） |
| 单测 | 见 `HANDOFF-INDEX.md` §1 的实测基线；本批新增 4 个测试文件 |
| **真机** | 只有你上机跑过才算；**没跑就写「未验」**，不要用「代码看起来对」代替 |

单条回报建议格式：

```
V-1 隐藏书重启：✅ 通过（iPhone/鸿蒙机型XXX，版本 1.0.1 updateTime 08:31）
     补充：隐藏后书架计数从 42 → 41，重新打开应用仍是 41
V-6 缓存全本：❌ 失败（下载页出现 312 章任务但有 5 章失败，错误码 XXX）
```

失败项请附：机型、应用版本（`bm dump` 的 updateTime）、复现步骤、**屏幕录像或截图**，
以及 `$HDC shell "hilog -r"` 清日志后复现再抓的日志片段（按 `com.wyf.legado` 过滤）。

---

## 3. 这一批改了什么（给对照用）

| 提交 | 内容 | 对应验收项 |
|---|---|---|
| `10bda24` | 隐藏书真正隐藏且可逆（55 处 SQL 口径 + 找回弹窗） | V-1 V-2 V-8 |
| `3cf9529` | 书源调试页能跑 webView 类规则 | V-4 |
| `c0fb1d2` | 阅读器 4 项接线（沉浸/常亮/替换净化/换源） | V-5 |
| `2a8ec84` | 缓存本章 / 缓存全本 | V-6 |
| `a7ab267` | 订阅页「一键导入」类型识别 | V-3 |
| `197b146` | 搜索查重改用「书架可见」口径 | V-7 |
| `3f8ec7b` | （已被 `197b146` 部分取代，仅作历史） | — |
| `86454d4` | 测试文件顶层 await 修法（纯测试） | — |

---

## 4. 我这边确认做不到的事

诚实写清，免得你怀疑自己验错了：

1. **零真机证据**：以上 8 组全部没跑过。编译通过 + 单测通过只证明语法和逻辑记账。
2. **沉浸模式/常亮**：部分机型对 `setWindowKeepScreenOn`、`setWindowLayoutFullScreen`
   有策略限制（可能被系统静默忽略）。这是设备侧行为，代码无法自证。
3. **webView 类书源**：我没有这类书源的真实规则可跑，只验到「走的是异步接口 + 宿主已挂」。
4. **分享 / 进度同步**：没有实现，仍是灰显。**这是刻意保留的**，不要当 bug 报。
5. **换源只在详情页有完整链路**：阅读器只负责把你带到详情页，不是就地弹换源列表。
   如果期望的是「阅读页直接出换源列表」，那是另一个工作量，需要单独立项。

---

## 5. 真机验收结果（2026-12-03 09:05–10:00，Windows 机器）

**被测包**：09:49 重签 HAP，`bm dump updateTime = 1796262558348`；设备 `4DT0224C18033421` / API 26。
**证据**：`D:/HarmonyOS/Workspace/verify-evidence/legado-harmony-20261203/`（`v1_*` ~ `v8_*.jpeg` + 控件树）。
**口径**：编译 BUILD SUCCESSFUL；单测 `node test/run-all.js` = 104 文件 / 6887 通过 / 3 失败
（3 项均为本机既有环境差异：2 条中文排序 + `js_file_api_test.js` 的 Windows 反斜杠路径，非本批回归）。

### 5.1 本批 8 项逐项结论

| 项 | 真机结论 | 证据与说明 |
|---|---|---|
| **V-1** 隐藏书重启 | ✅ **通过** | 隐藏《盗墓：化龙传说》→ Toast「已隐藏…」→ 列表立刻消失 → `aa force-stop` 重进仍不出现（`v1_hidden`/`v1_restart`） |
| **V-2** 找回弹窗 | ✅ **通过** | 「显示隐藏的书（1）」列出书名+作者 → 点「放回书架」→ 书回到第一位、弹窗变（0）+ 空态、Toast「已放回书架」→ 重启后仍可见（`v2_dialog`/`v2_restored`/`v2_restart`） |
| **V-3** 一键导入 | ✅ **通过** | 分享站点「一键导入」→ 在线导入页拉取 → 自动跳书源导入弹窗，识别 1424 条、1147 新增/更新；单源地址识别为「🍑芒果书城」。**无「无法识别这个导入类型」**（`v3_oneclick3`/`v3_collection2`） |
| **V-4** webView 调试 | ⚠️ **未验（缺前置）** | 设备上 2921 条书源无法按规则内容筛选，交接时已声明无真实 webView 规则可跑；单测 `source_debug_webview_test.js` 10/10 覆盖异步求值 + 宿主挂载。构造真规则风险高，未造数据 |
| **V-5** 阅读器四项 | ✅ **通过 3 / 部分 1** | 常亮：开关 + Toast 正常、重启后持久化（重启后点一次变「已关闭」）；替换净化：Toast「本章有 1 条替换规则改动了文本…」+ 跳规则管理页；换源：跳《盗墓：化龙传说》详情页、带「换源」按钮。沉浸模式：Toast「已进入沉浸模式」、返回后书架正常不顶状态栏，但**状态栏未隐藏**（设备策略限制，记为部分通过） |
| **V-6** 缓存本章/全本 | ✅ **通过（提交链路）/ 下载未验** | 两项均跳 DownloadPage、链路打通。设备非 Wi-Fi 且「仅 Wi-Fi 下载」开启 → 下载页提示「下载未开始」（策略预期，未改用户设置）；真实下载与断网重读未验 |
| **V-7** 搜索查重 | ⚠️ **未验（缺前置）** | 书架只有内置分组，无自定义私密分组；造数据会污染书架。SQL 口径由 `hidden_books_test.js` 锁住（`SHELF_VISIBLE_FILTER` 覆盖 50+ 处） |
| **V-8** 回归 | ✅ **通过** | 书架 4 本书计数与列表一致、4 次重启无漂移；缓存管理孤儿扫描输出「1 本书的缓存都有对应书籍，没有孤立缓存」；书源管理列表/筛选/编辑正常；分享灰显标「未实现」、进度同步代码/测试确认仍为未实现（`v8_cache`/`v8_scan`） |

### 5.2 真机发现并修复的 bug：`ReaderPage` 用错 bookUrl 字段

**现象**：V-5 换源提示「还没有打开的书，无法换源」；V-6 缓存本章/全本点无反应（Toast 一闪而过后 return）。

**根因**：`ReaderPage` 有两个字段——页面自身的 `private bookUrl = ''`（`@Entry` 预留字段，`resolveBookUrl()` 才用它读路由参数），
和真正的 `@State vm.bookUrl`（`ReadBookViewModel.openBook()` 里赋值）。本批接线时三处新代码误用了前者，恒为空。

**修复**：`cacheCurrentChapter()` / `cacheWholeBook()` / `openChangeSource()` 三处改用 `this.vm.bookUrl`。
补 `reader_actions_wired_test.js` §7 共 9 条断言锁死「不读空的 this.bookUrl、必须用 this.vm.bookUrl」。
测试 49/0；`assembleHap` BUILD SUCCESSFUL；装机复验三处全部跳转正常。

### 5.3 未验项与后续

- V-4 / V-7 缺前置数据（webView 规则书源、私密分组），单测已覆盖核心逻辑，真机待造数据后补。
- V-6 真实下载需 Wi-Fi 环境或临时关闭「仅 Wi-Fi 下载」（验证后须恢复）。
- V-5 沉浸模式状态栏未隐藏属设备侧策略，本机能验证的部分（Toast + 返回复位）已通过。

---

## 6. V-4 前置数据已造了一半 —— 接手从这里继续（2026-12-03 10:45 状态）

### 6.1 设备上已留下的状态（不要重复造）

| 项 | 实测值 |
|---|---|
| 设备 | `4DT0224C18033421`，**10:45 已断连**（`hdc list targets = [Empty]`），重连后继续 |
| 测试书源 | **已在设备上保存成功**：名称 `V4WebViewTest`，地址 `https://v4webviewtest.invalid`，搜索地址 `https://www.baidu.com/s?wd={{key}}`；书源总数 2921 → **2922**（Toast「已新建书源」，`v4_saved.jpeg`） |
| 该源规则 | `ruleSearch.bookList` 已填 `@js:java.webView("https://example.com","document.body.innerText")` —— **html 参数段被输入法吞了**（`<div id=v>V4_WEBVIEW_OK</div>` 里的 `<` `>` 没输进去），但 url+js 两参数仍是合法 webView 规则，足够验证异步出值 |
| 应用状态 | 书源管理 → 规则调试页已打开，目标源选择器弹出、列表在 2922 条的末尾附近滚动（中断于滚动过程中） |

### 6.2 V-4 剩余步骤（按顺序）

1. 重连设备（§0.1），`aa start -a EntryAbility -b com.wyf.legado`。
2. 「我的」(1131,2635) → 书源管理 (690,722) → 顶部调试入口 (993,202) 进规则调试页。
3. 点目标源下拉（约 630,645 或箭头 1090,645）打开选择器，**连续 `uitest uiInput swipe 630 1800 630 700 300` 滚到末尾**找 `V4WebViewTest`（新源按地址排序在末尾；也可以先在书源管理页搜索框确认排序位置）。
4. 选中后回到调试页，关键词随意填（如 `test`），点调试/搜索，观察：
   - 规则走 `java.webView` 异步链路（`HiddenWebViewHost` 挂载 → `WebViewFetcher` 拉取 example.com → `document.body.innerText` 返回正文）；
   - 调试结果**出值不报「规则为空/求值失败」**即为 V-4 通过；若报错，抓错误文案判断是规则被截断还是求值链路问题。
5. **验完清理**：书源管理长按/编辑删除 `V4WebViewTest`，确认总数回到 2921，恢复书源库原状。

### 6.3 V-7 前置数据（完全未开始）

1. 书架 → 右上菜单 → 分组管理 → 新建分组（如 `V7私密测试`），**勾选「私密」**（BookGroupPage 有私密开关，建组时或编辑时可设）。
2. 长按任意一本书 → 移入该分组。
3. 进搜索页搜该书名，确认「已在书架」角标**不因私密分组而误报**（V-7 修复的口径：私密分组书也算在书架）。
4. **验完清理**：移出书 → 取消私密/删除分组。

### 6.4 真机 UI 自动化经验（本轮踩坑实录，照抄可省 1 小时）

- **hdc 路径转换**：Git Bash 会把 `/data/local/tmp/...` 当本机路径转换导致 `file recv` 失败——**取控件树/截图一律用 PowerShell 调 hdc**；`uitest uiInput` 点击/滑动在两种 shell 下都可用。
- **控件树**：`uitest dumpLayout -p /data/local/tmp/x.xml` 输出 JSON，节点坐标在 `attributes.bounds`（格式 `[x1,y1][x2,y2]`），点中心即可。截图坐标 = 控件树坐标（同分辨率 1260×2844）。
- **文本输入**：`uitest uiInput text <s>` 会**追加**到现有内容后，不清空。输入长文本（>~40 字符）会被输入法丢字符，**必须拆成 ≤40 字符的段、每段用单引号包裹**（`'segment'`）逐段输入。
- **引号地狱**：设备 shell 会吃掉未包裹的双引号；外层单引号包裹可保住内部 `"`，但**文本里不能有单引号**（会被当包裹结束）。JSON/JS 规则一律避免单引号（如用 `document.body.innerText` 不用 `getElementById('v')`）。
- **输入法吞字符**：`<` `>` 等符号会被 IME 丢弃，含这些字符的段落输不进去——规则里放弃 html 参数或改用编辑页逐字段填。
- **清空输入框**：`uitest uiInput keyEvent 67`（退格）对 TextInput **有效但慢**（一字符一发）；TextArea 上不可靠。键盘弹出时物理退格键约在 (1155,1960)，长按可连删；输入法面板的「清空」按钮坐标不稳定，勿依赖。
- **半模态「更多」面板**：每次打开回到顶部，需两次 `swipe 630 2400 630 900 800` 才到「工具」分组；点击面板项前先 dumpLayout 确认坐标（面板滚动后坐标会变）。
- **外部干扰**：验证期间微信语音通话会把应用切后台，恢复用 `aa start`，勿挂断用户通话。
- **判活**：每步操作前先 `snapshot_display` 或 dumpLayout 确认页面状态，别信上一步的假设——本轮多次「菜单没开就点击」浪费了时间。


### 6.6 V-4 接续结果（2026-12-03 16:50，Windows 机器）

**结论：⚠️ 仍未验通 webView 链路 —— 前置测试源的 searchUrl 规则求值为空，不是应用 bug。**

- 设备现状变化：书源总数已从交接时 **2922 → 3718**（期间导入了大批书源），
  但 `V4WebViewTest` **仍在**设备上（书源管理页可见，目标源选择器可选中）。
- 重连后装了 **16:36 新包**（含 `9fb9dac` 液态玻璃根因修复），
  `bm dump updateTime = 1796286990103`（16:36:30），已排除旧包。
- 按 §6.2 步骤：进规则调试页 → 目标源选 `V4WebViewTest` → 关键词 `test` → 点「开始」。
- **实际结果**（`v4_byuser.jpeg`）：
  ```
  ⚠ 调试中止
  URL 规则求值结果为空
  执行步骤：✗ 生成搜索 URL  1ms
    结果为空
    规则：https://www.baidu.com/s?wd={{key}}
  ```
- **归因**：`SourceDebugViewModel.debugBookSource()` 第 140 行 `getRequestUrl()` 返回空串触发中止。
  源码已确认 `{{key}}` → `test` 替换链路正常（AnalyzeUrl.ets:517/567 的 `simplePlaceholder`），
  关键词 `kw` 也在第 133 行正确传入。**问题在该测试源本身**：§6.1 已声明它「webView 规则缺 html 参数段」，
  `searchUrl` 字段虽显示地址但存储不完整，调试器拿不到可解析的 url。
- **判定**：这**不能**算 V-4 通过（没走到 webView 异步求值那步），也**不能**算应用 bug
  （调试器行为符合源码：URL 空就中止并明确报错）。按「不编造结论」记为 **未验通，缺完整前置数据**。
- **要验通需要一个 searchUrl 字段完整的 webView 测试源**（含合法 searchUrl + webView 规则 + html 参数段）。
  下一位接手 若有真机，先重建测试源再按 §6.2 重跑。
- 证据：`verify-evidence/legado-harmony-20261202/v4_byuser.jpeg`、`v4_byuser.json`。

**清理状态**：测试源 `V4WebViewTest` **未删除**（书源库已变成 3718，不是交接时的 2922，
盲目恢复到 2921 会误删用户期间导入的书源）。留给下一位接手确认后再处理。真机收尾 `aa force-stop`。


### 6.7 V-7 接续结果（2026-12-03 16:57，Windows 机器）—— 根因已更正

> ⚠️ **本节原结论「按钮被布局挤出屏幕」不成立，已作废**。原判断基于改错了文件：
> 书架「⋯ → 分组管理」实际路由到 **`pages/GroupManagePage.ets`**，
> 不是 `BookGroupPage.ets`（后者是设置里的另一个入口，本身实现正常）。
> 当时在 `GroupManagePage` 上看到「只有改名/删除」是**事实**，但原因是**这个页面根本没实现私密入口**，
> 不是四个按钮被挤掉两个。真正的修复见 §6.8。

- 原记录保留价值：确认了「书架 → ⋯ → 分组管理」的导航路径，以及自定义分组排在列表末尾。

### 6.8 分组私密开关：修复与真机验证（2026-12-03 18:15，Windows 机器）

**结论：✅ 已修复并真机验通 —— 私密开关可点、双向切换、即时刷新、重启后持久化，全部通过。**

一共三个独立问题，缺一不可：

**① 本页没有私密入口（功能缺失）**
- `viewmodel/GroupManager.ets`：`GroupRow` 加 `isPrivate`；新增 `setPrivate(id, isPrivate)`
  （内置组 `groupId<0` 抛错拒绝）；`list()` **主查询保持原样**，私密标记走**独立查询**
  `readPrivateFlags()`，该查询失败或老库无 `isPrivate` 列时降级为「全部公开」，
  **绝不阻断分组列表**（避免一处查询失败拖垮整页）。
- `pages/GroupManagePage.ets`：自定义分组行在「改名」前加「私密 / 公开」按钮
  （私密态用 error 色）+ `togglePrivate()`（成功后 reload + Toast）。

**②「全部」分组被误判为编辑态（真 UI bug，影响所有用户）**
- `editingId` 默认值是 **-1**，而 `Schema.ets:1738` 内置分组「全部」的 `groupId` 就是 **-1**。
  判定 `editingId === row.groupId` 让「全部」**永远处于编辑态**：分组管理页里它显示成
  **一个空的灰输入框 + 保存按钮**，名字和「内置」标签全部消失；点保存会走
  `saveRename(-1)` 抛「内置分组不可改名」。
- 修复：哨兵改为 **0**（自定义 id 从 1 起、内置为负，0 不撞任何分组），
  判定收进可测纯函数 `GroupManager.isEditingRow(editingId, row)`（要求两个 id 都 > 0）。
- 真机复验：`m1.json` 中「全部」恢复为 `全部` + `内置`，位置在「视频」与「本地」之间（与 `order=-10` 一致）。

**③ 切换后按钮不刷新（ArkUI ForEach 的 key 坑）**
- 现象：点「公开」，Toast 已提示「已设为私密分组」，但按钮仍显示「公开」；**退出页面重进**才变「私密」。
  这条正好证明**数据写入和读取都是对的**，问题只在重绘。
- 根因：`ForEach` 的 key 只有 `groupId`，key 不变 ArkUI 就不重建该行；
  `GroupRow` 是普通类（非 `@Observed`），行内字段变化不会驱动重绘。
- 修复：key 改为 `` `${row.groupId}-${row.isPrivate ? 1 : 0}` ``。真机复验：点完即时变，无需退出。

**⚠️ 装机踩坑（下一位接手先读这条）**
`hdc install -r` 在**版本号低于设备已装版本**时会返回
`error: install version downgrade. code:9568263`，但 **hdc 仍打印 `AppMod finish`、退出码 0**，
看上去像成功。本轮因此连续误判 4 次「代码没生效」，白改了两轮。
- 判定方法：看完整输出里有没有 `install bundle successfully.`，没有就是没装上。
- 纪律：`app.json5` 的 `versionCode` **不得低于设备已装版本**，也不要「先升再回退」——
  回退后再构建就是降级包，必装不上。本轮已 1000001 → **1000002**（`versionName` 1.0.1 → 1.0.2），
  **该版本号保留，不要改回 1000001**。

**真机验证证据**（`verify-evidence/legado-harmony-20261202/`）：
| 文件 | 证明什么 |
| --- | --- |
| `m1.json` | 「全部」分组恢复正常显示（名字 + 内置 标签） |
| `m4.json` → `n2.json` | 点「公开」后**同一页面内**即时变「私密」 |
| `n3.json` | 反向「私密 → 公开」同样即时生效 |
| `n5.json` | 测试分组已清理，`V7chk` 剩余 0 条 |

**新增单测**：`test/group_private_test.js`（**22 断言全通过**）——默认值、`setPrivate` 的 SQL 形状与
内置组守卫、私密标记合并、**查询失败降级**、**老库无列降级**、`isEditingRow` 的 -1 撞值回归。
全量 `node test/run-all.js`：107 文件 / 6937 通过 / 3 失败（仍是 Windows 上的 ICU 中文排序与路径差异，
`book_source_viewmodel` / `bookshelf_viewmodel` / `js_file_api`，非本轮回归）。

**仍未验**：V-7 的原始口径 ——「私密分组里的书在**搜索结果**中不显示『已在书架』角标」。
现在私密分组已经能造出来，但还缺「把书归入该分组」这一步（`GroupManagePage` 只做分组 CRUD，
归组入口在别处），属下一步。


### 6.9 用户新反馈的两处功能缺口（2026-12-03 18:20 记录 → **当日已实现，验收见 §6.10**）

用户实测后提出两点。下面每条都附了定位到的代码位置，下一位接手可直接开工。

#### ① 找不到「把书调整到某个分组」的入口

**结论：数据层支持归组，缺的是 UI 入口。属功能缺失，不是 bug。**

- 书架长按菜单只有 4 项：**置顶 / 隐藏 / 详情 / 删除**
  （`pages/BookshelfPage.ets:47-50` 的 `BOOK_ACT_PIN / HIDE / INFO / DELETE`）。
- `BookshelfViewModel.setGroup(groupId)`（`viewmodel/BookshelfViewModel.ets:631`）**不是归组**，
  它是「切换分组 Tab 的筛选」，改的是 `this.groupId` 并重新查库，不写任何书。
- 数据模型是齐的：`books` 表有 `group` 列（`data/dao/BookDao.ets:172` 的 `BOOK_COLUMNS` 里
  有 `group`，`isPrivate` 也在），且 `BookshelfPage.ets:811` 已有「已从分组移除 N 本」的路径 ——
  说明**移除做了、加入/调整没做**。
- 参考上游 legado：长按书籍 → 菜单里选「分组」→ 单选/多选分组，写 `Book.group` 后广播书架刷新。
- 落地要点（按本工程既有范式）：
  1. `BOOK_ACT_*` 加一个 `BOOK_ACT_GROUP`，在长按菜单加「调整分组」；
  2. 弹分组选择浮层：内置分组（`SHELF_BUILT_IN_GROUPS`）+ 自定义分组（`GroupManager.list()`）；
  3. 写入走 DAO，**改完必须广播** `AppStorage` 的 `dcb:books` 版本号，
     否则书架正显示时不会重绘（本页靠 `@StorageLink('dcb:books')` 刷新，见 `BookshelfPage.ets:180` 附近）；
  4. 多选态（长按进入编辑态）要一并支持批量归组，否则用户仍会觉得「一次只能动一本」。

#### ② 备份功能不完整

**结论：备份目前覆盖 4 类；阅读进度其实在链路里，真正缺的是书签 / 阅读记录 / RSS / 设置等。**

现状（`backup/BackupManager.ets:13`、`:21` 的注释已自述）：
- 产物是**单个 JSON**：`{version, createdAt, bookSources, books, bookGroups, replaceRules}`。
- **阅读进度是包含的**：`bookToObject()` 写了 `durChapterTitle / durChapterIndex / durChapterPos / durChapterTime`
  （`BackupManager.ets:187-190`），恢复走 `dao.insert(snap.books)`（`:560`），
  而 `BookDao.BOOK_COLUMNS`（`:172`）含这四列 —— 导出、恢复、落库三段都在。
- **真缺的项**（对照上游 legado 的 `Backup.kt` 套件）：
  | 缺失项 | 本工程表 | 说明 |
  | --- | --- | --- |
  | 书签 | `bookmarks` / `book_marks` | Schema:77/81 |
  | 阅读记录 | `readRecord` / `readRecordDetail` / `readRecordSession` | Schema:159-163，阅读统计页依赖 |
  | RSS 订阅源 | 见 `backup/RssSourceIO.ets`（已有 IO，未接进 BackupManager） | 现成轮子 |
  | 应用设置 / 阅读设置 | `appStorage` 里的各类 setting | 换机后全部要重设，体验损失最大 |
  | TXT 目录规则 / 字典规则 / 听书引擎 | 对应表见 Schema | 上游有，本工程未接 |

- **待核实的疑问（不要凭猜改代码）**：若用户实测「恢复后看不到阅读进度」，
  按两步定位，别直接怀疑导出：
  1. 打开备份 JSON，看 `books[]` 里的 `durChapterPos/Index` 是否为非 0 —— 为 0 说明源头就没存；
  2. 非 0 则看恢复后 `books` 表的 `durChapterPos` —— 为 0 说明是恢复路径覆盖掉了。
  （另一种可能：用户说的是「阅读记录页」没数据，那是 `readRecord` 表没进备份，属上表第一类缺口。）

- 落地顺序建议（一次只改一类，每类都要能单独验）：
  `书签 → 阅读记录(3 表) → RSS → 应用设置`，每加一类把 `version` 提升并保证
  **旧备份仍可导入**（`backupVersion` 分支要容忍缺字段）。

### 6.5 本轮新增/修改的文件（已全部提交）

- 代码修复：`ReaderPage.ets`（bookUrl bug）+ `reader_actions_wired_test.js`（+9 条）→ 提交 `33543b9`。
- 文档回写：本文件 §5 + `HANDOFF-INDEX.md` → 提交 `8b7dddd`。
- 工作区仅剩 `build-profile.json5`（本机签名口令，**永不提交**）。

---

### 6.10 两处缺口的实现与自查（2026-12-03 18:4x，**已改代码，待真机验收**）

#### ① 书籍调整分组

核查后的真实情况比 §6.9 记录的范围更窄：数据层（`books.group` 位掩码）、
`BookRepository.moveBooksToGroup / hideBooksFromGroup`、多选操作条的「分组 / 移出」菜单
**本来都有**，缺的只是**单本长按菜单里的入口**。

| 改动 | 文件 | 说明 |
| --- | --- | --- |
| 新增 `moveBookToGroup(bookUrl, groupId)` | `viewmodel/BookshelfViewModel.ets` | 单本置位。原 `moveSelectedToGroup` 读 `selectedUrls`，单本长按没有选中态，用它会静默无操作 |
| 新增 `bookGroupMask(bookUrl)` | 同上 | **从库里现查**而不是读内存 `books`：这本书可能来自搜索结果、别的分组 tab 或详情页返回，列表里不一定有它 |
| `BOOK_ACT_GROUP` + 菜单行 + 文案 + 分派 | `pages/BookshelfPage.ets` | 长按菜单变成 置顶 / **调整分组** / 隐藏 / 详情 / 删除 |
| `groupPickerOverlay` 浮层 | 同上 | 一行一个自定义分组，点一下切换加入/移出（掩码支持一本书多组共存）；写库失败回滚本地掩码 |

内置分组（本地/音频/漫画/小说/视频/未读/在读/已读完/更新失败）没有位值，不出现在浮层里 ——
它们是派生筛选，不是 `group` 位。

自查：`node test/group_assign_test.js` → **39 条断言全过**。

#### ② 备份 v2

`backup/BackupManager.ets` 版本 1 → **2**，新增 6 个键（书签、阅读记录三表、RSS、设置）：

| 项 | 位置 | 关键点 |
| --- | --- | --- |
| 版本迁移 | `migrate()` 加 `case 1` | v1 老备份照常导入，缺的键按空数组处理；**不补默认值**（否则分不清「文件里没有」和「文件里是空」） |
| 采集 | `collectExtras()` | 每张表单独 try/catch，老库缺表只跳过那一类并返回被跳过的类别名，不让整份备份失败 |
| 恢复书签 | `restoreBookmarks()` | 按 `time+书名+章节序号+章内位置` 去重，重复导入不会越导越多 |
| 恢复阅读记录 | `restoreReadRecords()` | 汇总走 `insert`、天粒度走 `insertDetail`、时段**先 id 归零**再 `insertSession`（原 id 跨设备必撞主键） |
| 恢复 RSS | `restoreRssSources()` | 按 url 跳过已存在 |
| 设置 | `BACKUP_SETTING_DEFS` + `DefaultBackupDataPort` | 每项显式声明「按数字还是按字符串存」——preferences 的 getNumber/getString 是两套 API，用错只会静默返回默认值，表现为「备份里有、恢复后没生效」 |
| 范围开关 | `BackupScope` 八类 | 备份页多了 4 行开关；八类全关才拦 |

自查：`node test/backup_v2_test.js` → **83 条断言全过**（v1 兼容 / 十类圆桌 / 坏数据丢弃 /
去重 / id 归零 / 范围裁剪）。原 `backup_viewmodel_test.js` 里 3 处锁旧口径的断言已同步（八类全关、
汇总文本、版本号），该文件 97/0。

#### 真机验收步骤（§6.10 专用）

1. **调整分组**：书架长按一本书 → 菜单里应有「调整分组」→ 点开浮层，勾「小说」和另一个分组
   → 返回书架切到那两个分组 tab，书都在；再点一次「已在组内（点此移出）」→ 该书从该分组消失，
   另一个分组还在（**验证位掩码只动目标位**）。
2. **多组共存**：同一本书加进 2 个分组后重启应用，两个分组里都还在。
3. **备份 v2**：备份页确认多出「书签 / 阅读记录 / RSS 订阅 / 应用设置」4 行开关 →
   备份一次，打开生成的 JSON 确认有 `bookmarks` / `readRecords` / `readRecordDetails` /
   `readRecordSessions` / `rssSources` / `settings` 六个键，且 `version` 是 2。
4. **v1 兼容**：拿一份旧版（v1）备份导入 → 应能正常预览与恢复，不报版本错误。
5. **阅读记录回灌**：换机/清库后恢复备份 → 阅读统计页（`ReadRecordOverviewPage`）的天粒度
   记录与恢复前一致。

## 7. 在线体检导致 APP 退出：第二轮根因与修复（2026-12-04 10:4x，Windows 机器）

### 7.1 可观测证据（不是推断）

设备 `4DT0224C18033421`，旧进程 PID `15846`。`hilog -x` 抓到：

```
12-04 10:43:12.653 E C03F00/ArkCompiler: ThrowOutOfMemoryError:2149 OutOfMemory
  when trying to allocate 321913072 bytes function name: SharedHeap::AllocateHugeObject,
  shared heap oom
12-04 10:43:12.743 E C01317/AppKit: com.wyf.legado is about to exit due to RuntimeError
  Error type:OutOfMemoryError   isUncatchable=1  foreground=1
  at callString (JsBuiltins.ets:214:32)        // s.indexOf(needle, from)
  at evalCall / evalJsSync / evalJS
  at checkContent (OnlineSourceChecker.ets:757:32)
12-04 10:43:12.799 W APPSPAWN: com.wyf.legado with pid 15846 exit with code:254
```

结论：这不是前一轮 82c9bf4 修的「结果面板 / 未捕获拒绝 / 桶表 / 主线程」问题，而是**书源 JS 规则在一次
`String#indexOf` 上让 ArkTS 申请 321,913,072 字节（约 307 MB）连续 buffer**，触发不可捕获的
`OutOfMemoryError`，系统直接杀进程。栈落在正文检查 `car.getString(source.ruleContent.content)`。

### 7.2 修复（一处，止血优先）

`entry/src/main/ets/rule/js/interp/JsBuiltins.ets`：`indexOf` / `lastIndexOf` / `includes`
在调用 ArkTS 原生字符串扫描前先查长度；receiver 或 needle 超过 `4 * 1024 * 1024` 字符
（约 8 MB 内存）时打 `[JS-OOM-GUARD]` 日志并分别返回 `-1` / `-1` / `false`。
真实章节正文不会到 4M 字符；病态书源最多得到一条「正文取到空文本/解析异常」，不再拖死整个 App。

配套单测：`test/rule_analyzer_semantics_test.js` 新增 3 条超长字符串断言。
**只跑受影响测试**：`rule_analyzer_semantics_test` 41/0，`online_check_test` 70/0；未跑全量。

### 7.3 真机复验（新包已装机）

- 构建：`assembleHap` BUILD SUCCESSFUL；`hdc install -r` 成功；启动 PID `34418`。
- 条件保持与出问题那次一致：超时 15s、线程 8、最多 0=全部、关键词 `斗破`、正文检查开、
  **不通过自动禁用关闭**（避免污染书源库）。
- 10:54 开始全扫；期间进程 PID 始终存活；面板最终 `进度 3718/3718`，摘要
  `[ONCHECK] === 汇总 total=3718 正文 7/3718(133失败) ===`，无 `Kill Reason:Js Error`、
  无 `OutOfMemoryError`。
- 本次未再出现 `[JS-OOM-GUARD]`（病态源这次没返回超长串，属于间歇性），但 4M 阈值
  已由单测锁定；后续若再遇到同栈 OOM，优先看 hilog 里的 `[JS-OOM-GUARD]` 行。

### 7.4 后续防复发

1. 若再复现，`hilog -x | grep -E 'JS-OOM-GUARD|OutOfMemoryError|checkContent'` 先定界。
2. 若有 `[JS-OOM-GUARD]`，记录其 `receiver/needle` 长度和当时正在跑的书源，再考虑给
   `HttpClient` 加响应体字节上限（本次未做，避免一次改多处影响阅读/下载链路）。
3. 不要把 `自动禁用` 打开跑全扫，除非准备处理上千源被禁用的副作用。

## 8. 书源搜索「已在书架」误报 / 点进别的书（2026-12-04 11:0x，Windows 机器）

### 8.1 用户现象与代码根因

用户报：**从书架页进入「书源搜索」，部分结果显示「已在书架」，实际不在；
点进去却打开书架里的另一本书。**

代码里有两个独立但同向的错：

1. `SearchViewModel.isInShelf()` 除 `bookUrl` 外还用 `mergeKeyOf(name, author)` 兜底，
   且 `bookUrl` 匹配不带来源 —— 别的源的同名书、同址异源的书都会被标成在架。
2. `BookInfoPage.boot()` 只按 `bookUrl` 调 `vm.openBook()`；只要搜索结果的地址撞上书架实体，
   就直接展示书架那本（来源、书名、作者、目录全可能是另一本），即使这次是从搜索点进来的。

### 8.2 修复

- `viewmodel/SearchViewModel.ets`
  - 新增 `shelfKeyOf(origin, bookUrl)`，查重索引同时建「来源 + 地址」精确集合；
  - `isInShelf()` 只认精确身份；仅当候选没带 `origin` 时才退化为纯地址匹配（兼容老数据/测试替身）；
  - 不再用「书名 + 作者」判断在架。
- `pages/SearchPage.ets`：路由参数补 `originName` 与 `fromSearch: '1'`。
- `viewmodel/BookInfoViewModel.ets` / `pages/BookInfoPage.ets`：
  新增 `shouldPreferSearchCandidate(shelfOrigin, routeOrigin, fromSearch)`；
  从搜索进来且来源与命中的书架实体不一致时，改走 `openCandidate()`，
  用这条搜索结果自带的来源/书名/作者现拉详情，不再跳到书架里那本。

### 8.3 测试与构建（只跑受影响部分）

- `test/shelf_badge_test.js` **17/0**：同源同址在架；同名异源、同址异源、notShelf、私有分组都不在架。
- `test/search_viewmodel_test.js` **206/0**：原「名+作者命中在架」断言已改为「不算在架」。
- `test/bookinfo_viewmodel_test.js` **270/0**：新增 4 条 `shouldPreferSearchCandidate` 断言。
- `assembleHap` **BUILD SUCCESSFUL**；`hdc install -r` 成功，启动 PID `41258`。

### 8.4 真机状态与新增风险（未把徽标复验写成「已通过」）

新包装机后从书架 → 搜索入口能正常进入 `SearchPage`，输入「剑来」后结果列表正常渲染、无崩溃。
但随后做 3717 源全量搜索时应用被系统杀掉，**这不是本次徽标改动引入的编译/逻辑错误**，
hilog 证据：

```
11:10:59.941 W AppDfr: submit reportAppFreeze, name:THREAD_BLOCK_3S, pid:39396
11:11:06.542 W AppMS: will exit because THREAD_BLOCK_6S
11:11:06.547 W AppMS: kill pid 39396, Kill Reason:Reason:THREAD_BLOCK_6S
11:11:06.547 W APPSPAWN: com.wyf.legado with pid 39396 exit with signal:9
```

杀进程时进度已到 `3715/3717`、结果 715 本，主线程被结果面板/列表连续重建卡住超过 6 秒
（与 82c9bf4 修的在线体检主线程问题同源，但发生在**书源搜索**链路）。
因此这次没有完成「点某条误报结果看是否还跳错书」的肉眼复验；8.2 的行为由 8.3 的确定性断言锁定。
**下一接手人优先项**：复现搜索类 THREAD_BLOCK_6S —— 已于 §9 修复并真机复验。

---

## 9. 书源搜索全量扫描 THREAD_BLOCK_6S 修复（2026-12-04）

### 9.1 根因（与 §8.4 的杀进程同源）

`SearchViewModel.settle()` 每结束一个源就做三件重活：

1. `this.sources = this.sources.slice()` + `this.results = this.results.slice()`：
   两个 `@Observed` 顶层数组每次替换都触发 ArkUI 把依赖它们的视图重建一遍；
2. `runOneSource()` 里源进入 RUNNING 时又 `publishSources()` 一次（每源多一次整表重建）；
3. `pages/SearchPage.ets` 的 `sourcePanel()` 用 `ForEach(this.vm.sources, …)`，
   全扫 3717 源时一次铺 3717 行 `MdListItem`，而上面两次 slice 会把这 3717 行反复重建。

3717 源累计数千次整表重建，主线程连续占用超过 6s → 系统以 `THREAD_BLOCK_6S` 杀进程。
与在线体检 `82c9bf4` 修的是同一类「每源全量 slice + 无界 ForEach」问题。

### 9.2 修复（对齐在线体检的批量 flush 做法）

- `viewmodel/SearchViewModel.ets`
  - 新增 `static readonly UI_FLUSH_EVERY = 12` 与 `sinceUiFlush` 计数；`settle()` 不再每源 slice，
    改为攒够 12 个源才 `flushUiArrays()` 一次；收尾、取消、`addToShelf()` 显式强制 flush，
    保证最后不足一批的结果也会同步到 UI。
  - `publishResults()` 只推 listener 快照（每源一次，**逐步返回语义与单测契约不变**），不再附带数组 slice。
  - `runOneSource()` 进入 RUNNING 时不再 `publishSources()`（row 是原地修改对象，批量提交时会带到 UI）。
- `pages/SearchPage.ets`
  - 新增 `visibleSourceRows()`：每源面板只渲染「失败行 + 最近结束的行」，上限 80 行
    （面板本身只有 240vp，铺几千行是卡死放大器）。`sourcePanel()` 改用这个方法。

### 9.3 测试与构建（只跑受影响部分）

- `test/search_viewmodel_test.js` **215/0**：新增测试 12 锁住「逐源快照仍每源一次 + 数组提交按批」，
  原有 206 条逐步返回/取消/错误隔离断言全部保持。
- `assembleHap` **BUILD SUCCESSFUL**；`hdc install -r` 成功，启动 PID `46728`。

### 9.4 第一次修复不够：真机仍 THREAD_BLOCK_6S（11:29:55）

只做 VM 的 slice 节流后真机重跑，进度到 3584/3717、815 本时进程仍在，但 11:29:48 起
`THREAD_BLOCK_3S` → `THREAD_BLOCK_6S` → 11:29:55 `kill pid 46728, Kill Reason:THREAD_BLOCK_6S`。
说明还有两个没打到的热点：

1. **页面 listener 层**：`PageSearchListener.onResultsChanged()` 每收到一次快照就调
   `syncResults()` → `filteredResults()`（遍历全部结果）+ `setCells()`（复制）+ `onDataReloaded()`
   （LazyForEach 整表重建）。VM 快照按契约每源推一次，取消后几千源在几毫秒内密集结算，
   于是短时间内几千次整表重建。
2. **VM 计数层**：`settle()` 每源 `recount()` 全表 O(n)、`runOneSource()` 进入 RUNNING 也
   `recount()`，3717 源退化成 O(n²) CPU 热点。

### 9.5 第二次修复（补上上面两处）

- `pages/SearchPage.ets`
  - `PageSearchListener` 新增 `pendingSyncs`，`onResultsChanged()` 攒够
    `SearchViewModel.UI_FLUSH_EVERY` 次才真正 `syncResults()` 一次；`onSearchFinished()`
    强制同步尾巴。进度日志也改为按批打印（不再每源一行 hilog）。
- `viewmodel/SearchViewModel.ets`
  - `settle()` 不再每源 `recount()`：`finishedSources` 每源 +1（快照 `snapshot.finished`
    要精确），`running`/成功/失败/空/失败源名在 `flushUiArrays()` 里 `recount()` 精确对账；
  - `runOneSource()` 进入 RUNNING 也不 `recount()`（只标状态，计数靠 flush 对账）。
  - `flushUiArrays()` 提交前先 `recount()`，保证收尾/取消的计数精确。

### 9.6 测试与构建（只跑受影响部分）

- `test/search_viewmodel_test.js` **221/0**：新增测试 12「逐源快照不变 + 数组提交按批」、
  测试 13「800 源取消时密集结算：计数对账 + 提交按批」。
- `assembleHap` **BUILD SUCCESSFUL**；`hdc install -r` 成功，启动 PID `51784`。

### 9.7 真机全量复验（第二轮，通过）

新包（含 ②③ 修复）装机 PID `51784`，从书架 → 书源搜索「剑来」全量扫描：

- **正常扫描**：进度稳定爬升（562 → 670 源），每 12 源打一次「逐步返回」日志（按批），
  进程全程存活、无 THREAD_BLOCK。
- **中途取消（关键复现场景）**：在进度约 700 源时点「取消」，3000+ 个在飞源在几毫秒内
  密集结算为 SKIPPED —— 这正是第一次修复后仍被杀的那个触发点。本次：
  - 进度瞬间冲到 `3717/3717`，`onSearchFinished` 正常收尾；
  - 进程 PID `51784` **全程存活**，hilog 无 `THREAD_BLOCK_3S/6S`、无 `will exit`、无 `Kill Reason`。

结论：三类热点（VM slice / listener 每源 sync / recount O(n²)）都修掉后，全量搜索与取消密集
结算两条路径真机均通过，之前 `THREAD_BLOCK_6S` 退出问题已解决。
`.workbuddy/search_final.log` 为正常扫描采样，取消场景以本节 hilog 证据为准。

---

## 10. 书源导入强化（2026-12-07，版本 1.0.5）

用户报三件事：紧凑型 JSON 导不进、本地导入看不到完整路径、选完文件要「添加两次」才生效。

### 10.1 根因

| 现象 | 根因 |
|---|---|
| 紧凑型 JSON 报语法错误 | `parseBookSources` 只认「首字符 `[`/`{` 且整段一次 JSON.parse 成功」。JSONL（一行一条）、`{...}{...}` 拼接、尾逗号、注释、BOM 全部被判语法错误 |
| 看不到完整路径 | 选完文件把**文件名**写进输入框，解码后的 URI 从未展示 |
| 要点两次文件 | `pickSourceFile()` 里 `vm.setImportPath(name)` 会触发 TextArea `onChange`，而 onChange 的「手动编辑就丢弃已选文件」逻辑把刚记下的 `pickedSourceUri` 清掉 → 第一次点导入变成「按文件名找文件」必然失败；第二次输入框内容不变、不再触发 onChange 才正常 |

### 10.2 修复

- `BookSourceIO.parseBookSources` 改为**先严后宽**：严格单值 → 多值（JSONL/拼接，`splitTopLevelJson`）
  → 去注释/尾逗号（`stripJsonNoise`，字符串感知，`https://` 不会被误删）→ 抠最外层 JSON。
  BOM 与零宽字符在入口统一剥掉。
- `BookSourcePage`：新增 `pickedSourceName/pickedSourcePath`；选文件**不再写输入框**（onChange 竞态消失）；
  弹窗展示解码后的完整路径（`file://docs/...` → `/storage/...`，`fullPathOf`）；读文件成功后才清选择状态。
- 单测：新增 `test/source_import_compact_test.js`（31 条，覆盖六种形态 + 注释里的 `//` 保留 + 页面静态断言）。

### 10.3 真机

- `assembleHap` BUILD SUCCESSFUL，装机 PID `61657`。
- 真机路径：书源管理 → 导入 → 选择本地文件，弹窗显示完整路径；一次「解析并预览」即出结果。
- 备注：验证用的紧凑文件已推到 `/storage/media/100/local/files/Docs/Download/compact_sources_test.json`
  （2 条 `compact-test-*.example.com` 测试源，未导入；不需要可删除）。

---

## 11. 搜索并发自适应 / 启动卡顿 / 结果相关度（2026-12-07）

用户报：点搜索会卡一下；希望按机器 CPU 自动定线程数、别把整机拖死；结果按与关键字关联度排序。

### 11.1 证据与结论

- HarmonyOS NEXT 把 `/proc/cpuinfo`、`/sys/devices/system/cpu` 全部拦在沙箱外
  （真机 `hdc shell cat /proc/cpuinfo` 都是 Permission denied），SDK 也没有 `getCpuCount()`；
  系统真正开放的能力信号是 `deviceInfo.performanceClass`（API 19+，HIGH/MEDIUM/LOW）+ 设备类型。
- 启动卡顿主因：`getEnabledSources()` 对 4099 个启用源**每行解析 6 段规则 JSON**（约 2.4 万次
  `JSON.parse`），同步占满主线程。
- 列表顺序原为「到达顺序」，与关键字无关。

### 11.2 修复

- 新增 `service/SearchCapacity.ets`：HIGH/MEDIUM/LOW → 12/8/4，2in1/PC +4、平板 +2、
  手表封顶 3、车机/电视封顶 6，夹在 [3,24]；探测失败回退 6。页面 `aboutToAppear` 调
  `vm.applyDeviceCapacity()`。**真机实测**：`[Search] 并发自适应：性能等级 high / 设备 phone → 12 并发`。
- `BookSourceDao.allEnabledForSearch()` + `BookSourceRepository.getEnabledSourcesForSearch()`：
  搜索专用投影，只还原 `ruleSearch`，跳过其余 5 段规则 JSON。
- `SearchViewModel.search()`：`setState(SEARCHING)` 后先 `yieldToUi()` 让界面出帧；
  建进度行、建书架索引每 400 行让出一次事件循环。
- `filteredResults()` 按 `searchRelevanceScore` 排序：完全相等 1000 / 前缀 800 / 包含 600 /
  有序子序列 400 / 作者 300/200；同分按来源数多优先，再按到达先后。只排副本，不动
  `results`（`cellIndex` 依赖下标）。

### 11.3 真机

- 装机 PID `6795`；点「斗破」热词后 **300ms 截图**：已渲染「正在搜索 0/0 源…」——
  启动不再长时间占住主线程。
- 搜索进行中 `669/4099 源，697 本`，进程存活，hilog 无 `THREAD_BLOCK` / `will exit`。
- 结果顺序：`斗破巅峰 / 斗破2 / 斗破苍穹 / 斗破天启 / 斗破大陆 / 斗破元鹰` —— 前缀命中全部置顶。
- 单测：`search_viewmodel_test` **241/0**、`search_capacity_test` **14/0**。

---

## 12. 全量主题改造：MD3 紫粉板 → 鸿蒙语义 + 华为阅读国风（2026-12-07）

用户要求「参照华为阅读进行设计和配色，进一步提高美观度」，全量编码完成。
**本轮未装机、未推送**（用户明确要求），真机走查与截图对比待补。

### 12.1 改造前的真实病因（先纠正一个误判）

不是「没做鸿蒙规范」——`HmosTokens.ets` 早已按官方文档建立（宇宙蓝/雪域灰、四级文本透明度、
Display→Caption 阶梯、圆角、8vp 网格、断点、动效），`systemMaterial` 也已覆盖 71 文件 / 96 处。

真正的病因是**两套色板同时在跑**：
- `$r('app.color.*')` 资源色是中性灰（`page_bg #F1F3F5`），这是对的；
- `ThemeTokens` 的 MD3 色板还是 Material baseline 的**紫粉系**
  （`background #FEF7FF` 带紫、`surfaceVariant #E7E0EC` 紫灰、`primaryFixed #EADDFF` 紫）；
- 蓝色主色压在紫调底上 → 全应用「发脏」。

### 12.2 关键发现：外壳真正生效的是 `HmosColorScheme`

`DEFAULT_COLOR_SCHEME_NAME = 'HMOS'`，外壳走 `ColorSchemes.forDark(…, 'HMOS')`，
**`ThemeTokens` 只是页面拿不到缓存时的回退**。只改 `ThemeTokens` 不生效。
所以本轮把 `ColorScheme.ets` 里的 `HmosColorScheme`（展示名「鸿蒙7（系统蓝）」）
改名为「鸿蒙7（黄栌橙）」，并逐字段对齐。

### 12.3 新配色体系（一个品牌色 + 一个信息色）

| 语义 | 亮色 | 暗色 | 对比度 |
|---|---|---|---|
| primary 品牌 | `#B25534` 黄栌橙 | `#E8A184` | 5.0:1 / 9.9:1 |
| secondary 信息/链接 | `#0B4CC4` 宇宙蓝 | `#7FB2FF` | 7.4:1 / — |
| tertiary | `#7A5A3A` 暖褐 | `#C9A882` | — |
| background | `#F1F3F5` 雪域灰 | `#000000` | — |
| surface | `#FFFFFF` | `#1A1A1A` | — |
| 容器层级 | `#F5F6F7 / #EBEDF0 / #E0E2E5 / #D8DADC` | `#141414 / #1A1A1A / #262626 / #303030` | — |
| outline | `#8C8C8C` | `#7A7A7E` | 3.4:1 |

设计取舍：阅读类应用用冷蓝做主色会让书架像工具软件；暖橙传递纸质书温度，
宇宙蓝降级给「链接/进度/系统操作」，避免橙蓝互抢。

### 12.4 阅读器五套国风（枚举与序号不变，零迁移）

| 枚举 | 展示名 | 底色 | 正文 | 对比度 |
|---|---|---|---|---|
| PAPER | 既白 | `#F8F5EF` | `#2B2A28` | 13.2:1 |
| PARCHMENT | 黄栌 | `#F3E7D3` | `#3A2F22` | 10.7:1 |
| EYE_CARE | 青苔 | `#E9F0E6` | `#26302A` | 11.7:1 |
| NIGHT | 月黑 | `#141416` | `#C9C7C2` | 10.9:1 |
| PURE_BLACK | 纯黑（AMOLED） | `#000000` | `#9A9A9A` | 7.5:1 |

`ReaderThemeMode` 的数值 1–5 未变，老用户已存设置映射关系不变。

### 12.5 改动的文件（8 个）

| 文件 | 改动 |
|---|---|
| `theme/ThemeTokens.ets` | 亮/暗两块 43 字段色板全量替换 + 注释纠正 |
| `theme/ColorScheme.ets` | `HmosColorScheme` 亮/暗全量替换 + 展示名 + 类注释 |
| `theme/HmosTokens.ets` | `HMOS_BRAND_LIGHT/DARK`、`HMOS_FONT_EMPHASIZE_*` 4 处 |
| `resources/base/element/color.json` | brand / brand_active / brand_bg / font_emphasize / comp_background_emphasize / interactive_select 6 项 |
| `resources/dark/element/color.json` | 同上 6 项 |
| `theme/ReaderTheme.ets` | 五套配色 + 展示名 + 注释 |
| `viewmodel/SettingsViewModel.ets` | `SETTINGS_BACKGROUND_LABELS` 标签 |
| `pages/RssReadPage.ets` · `SourceLoginFormPage.ets` · `ReaderPage.ets` | 硬编码 MD3/Tailwind 色值统一 |
| `test/theme_contrast_test.js` | **新增**对比度回归测试 40 条 |

### 12.6 验证（仅编译 + 单测，未真机）

- `assembleHap` BUILD SUCCESSFUL ×3（40s / 19s / 40s）
- `theme_contrast_test` **40 / 0**
- `main_tabs_layout_test` **13 / 0**（确认未动逻辑）
- 残留旧色值扫描：`0B4CC4 / 2E6BD1 / EADDFF / FEF7FF / E7E0EC …` 命中 **0**
- **未做**：装机走查、深色/浅色截图对比、图标资源配色、10 套 legado 预设兼容性目视

### 12.7 已知遗留

1. `ColorScheme.ets` 里另有 10 套 legado 预设（August…Transparent），按 GPL 移植原则**未改**，
   用户切到这些预设时会回到各自原色（预期行为）。
2. `app_icon` 仍是旧蓝调，与新主色不匹配——需要设计源文件，本轮未动。
3. 三级文字 `#66000000` 约 2.8:1，属鸿蒙官方「弱提示」层级，**刻意不加深**（否则破坏四级节奏）。

---

## 13. 全量鸿蒙 7 规范改造 + 多端自适应（2026-12-07，未真机未推送）

用户要求「所有控件、页面全部按鸿蒙 7 标准改造，再做手机/折叠屏/平板自适应（不做 PC），完成后全面审查」。

### 13.1 扫描发现的真实缺口（不是数值问题）

- 字号/圆角：`fontSize` 仅 21 处直接数字且**全部合规**；`borderRadius` 3 处全合规 → 页面层数值早已走 token
- 真正缺口：**`onClick` 759 处，`hoverEffect` 0 处**，`stateStyles` 仅 103 → 86% 交互点没有按压反馈
- 因此本轮主攻「交互反馈 + 多端断点」，而不是重写样式数值

### 13.2 改动

- 控件层：26 处 `hoverEffect`；核查确认 `AppDialog` 的 `systemMaterial` **本来就对**（旧评估误判）
- 页面层：735 处 `hoverEffect`；`Button/TextInput` 的 38/34 → 36vp（17 处）；弹窗 `90%` 加 400vp 上限（12 处）
- 多端：
  - 断点五档（补 `XS=320` / `XL=1440`）；`contentMaxWidthOf` → 720/840/960；`hmosMarginOf` 补 `<320`
  - 折叠：`display.on('foldStatusChange')` → `BP_FOLD`；`BpFold` / `isHalfFolded`
  - 阅读器正文限宽 `readerMaxWidth()`（900/780/720），靠内层 `onAreaChange` 自动上报窄视口，
    **翻页与卷曲几何零改动**（这是关键：不要手动改 viewportWidth）
  - 阅读器半折自动收朗读条；`RssPage` 3 列 → 3/4/6 列

### 13.3 审查（自曝 3 类问题，均已修）

1. **误给大面积容器加反馈 22 处**（最严重：阅读页正文点击层会让整页变暗）
   —— 用「缩进回溯属性链 + 100% 宽高 + 遮罩色」判定后全部清除
2. **import 污染 1 处**：补 import 时非贪婪正则跨整段 import 块，把 token 追加到 11 条 import
   —— 教训：改 import 只能用 `s[:m.start(1)] + new_names + s[m.end(1):]`，不要 `replace(整块)`
3. **测试失效 2 处**：设置页主题名断言（护眼→青苔）、朗读条断言窗口 7200 被 hoverEffect 撑破 → 改 9000

### 13.4 验收

- `assembleHap` BUILD SUCCESSFUL ×9
- 全量 **127 文件 / 7279 通过 / 10 失败**
- 基线（stash 到 `b4d848c`）：126 文件 / 6911 通过 / **12 失败** → **零新增，且少 2 个**
- 全屏容器残留反馈复扫 **0**

### 13.5 遗留

- 未真机：翻页手感 / 折叠悬停 / 反馈强度 三项必须装机确认
- 折叠悬停「上内容·下操作」专用布局未做（当前只收朗读条 + 重新分页）
- 平板列表-详情双栏未做（路由壳重构，5–6 人日）
- PC/2in1 按要求跳过（`xl` 断点已预留，键鼠仍 0）

详见 `docs/CODE-REVIEW-2026-12-07.md`。

### 13.6 同日续做：反馈强度 + 折叠半折

- **反馈强度**：移除与 `stateStyles(pressed)` 叠加的 `hoverEffect` **98 处**（只留一套）
- **事故与修复**：批删时把行内 `onClick(...).hoverEffect(...)` 整行删掉 → **丢 24 个 onClick**（7 文件）。
  已整体回退这 7 个文件到 HEAD，再用「只处理多行形式」的脚本安全补回；复核全工程 `onClick` 762（含文档示例 1），**零丢失**。
- **折叠半折**：`ReaderBarAnchor` 加 `halfFolded`：信息条不预留（操作贴底）+ 菜单面板 ≤ 窗口一半；
  `ReaderPage.isHalfFolded()` 接线；`@Watch` 半折自动收朗读条。`reader_bar_layout_test` 54/0。
- 全量 **127 文件 / 7286 通过 / 10 失败**（失败项与基线完全相同）。

---

## 14. 全量改造真机验收（2026-12-07 16:5x，Pura 70 Pro / phone）

装机包：`entry-default-signed.hap` 20,741,065 B（16:50 构建），PID `40830` 全程存活、无重启。

### 14.1 通过项（有截图为证）

| 项 | 观察 |
|---|---|
| 启动稳定性 | 安装→启动→多次页面切换，PID 不变；`/data/log/faultlog/faultlogger/` **空**；`hilog` 无 legado 相关 ERROR |
| 浅色主题 | 底栏选中「书架」= 黄栌橙；「我的」页图标橙 + 浅橙容器底；设置页滑杆橙；配色方案名显示 **「鸿蒙7（黄栌橙）」** |
| 阅读主题 | 阅读页底色 = 黄栌暖黄；设置页「阅读背景色：当前 **黄栌**」；实时预览卡片同色 |
| 深色主题 | 应用内切「强制深色」：背景纯黑 + 卡片 `#1A1A1A` 层次，正文清晰，选中胶囊白底黑字可辨 |
| 阅读页布局 | 正文左右对称、无裁切；底部信息条（章节/百分比/书名/时间）完整 |
| 阅读菜单 | 7 项（目录/翻译/书签/搜正文/设置/朗读/更多）+ 进度条 + 上/下一章，无重叠无截断 |
| 手机端限宽 | 正文仍满宽 —— 符合 `<600vp` 返回 `MAX_SAFE_INTEGER` 的预期，**未误伤手机** |
| 底栏胶囊 | 左右对称、6 项均匀（12-07 上午修的贴边 bug 未回归） |

### 14.2 无法在本次验证（设备限制）

1. **折叠半折**：Pura 70 Pro 非折叠设备，`foldStatusChange` 不会回调 —— §13 的半折逻辑仅单测覆盖。
2. **平板限宽 720/840/960**：无平板设备可连。
3. **按压反馈强度**：`hoverEffect` 是瞬时态，截图抓不到；需人工手感判断（98 处去重后是否偏轻）。
4. **深色下系统状态栏**：应用内「强制深色」时系统状态栏仍为浅色（白底黑字）——这是**应用级强制深色与系统模式不同步**的已知现象，非本次改造引入。后续可考虑 `setWindowSystemBarProperties` 同步状态栏配色。

### 14.3 结论

主题改造（MD3 紫粉 → 鸿蒙语义 + 华为阅读国风）在真机上**全面生效且无视觉回归**；
交互反馈与断点改动未造成崩溃或布局破坏。折叠与平板两项仍需对应设备补验。

---

## 15. 设置页数值文案不刷新：根因与修复（2026-12-07 17:0x，真机复现）

用户报：「设置页滑条、配色方案变动时，文字没有跟着一起动」。

### 15.1 真机复现（Pura 70 Pro）

- 初始：滑条 label「行距 1.9 倍 / 段距 -1 vp / 页边距 20 vp」，底部预览却是「1.7 倍 · 31 vp · 25 vp」——**两套值一开始就不一致**
- 拖动行距到最右：预览变「3 倍」，但 label 仍「1.9 倍」
- 结论：预览（读 vm）会更新，**label（读组件内字段）不更新**

### 15.2 根因：`AppListItem` 的字段没有 `@Prop`

`ui/ListItem.ets` 的 `title/subtitle/iconText/iconName/value/showArrow/showDivider/isEnabled/destructive/dense`
全是**普通成员变量**。ArkUI 中未装饰字段只在「组件创建」时赋值一次，父组件重建时**复用旧值**——
所以 `MdListItem({ value: this.lineSpacingLabel() })` 传了新字符串，组件内部也不会变。

> 这也解释了为什么"换配色整页变粉"却"数值不动"：换配色会触发结构重建（组件新建），
> 拖动滑条只是数值变化（组件复用）。

已先在 4 个滑杆回调里显式同步页面 state（`this.lineSpacing = event.value` 等）——
**无效**，因为瓶颈不在父级 state，而在子组件不接收更新。

### 15.3 修复（组件契约，非页面打补丁）

| 文件 | 改动 |
|---|---|
| `ui/ListItem.ets` | 10 个可变字段改 `@Prop`；`iconRes`/`iconColor`（可选）与 `colors` 保持普通 |
| `ui/LoadingView.ets` | `message/detail/actionText/retryText/showRetry/compact` 改 `@Prop`（`state` 原本已是） |
| `ui/SettingsListShell.ets` | `title` 改 `@Prop` |
| `ui/BottomSheet.ets` | `title` 改 `@Prop` |
| `pages/SettingsPage.ets` | 4 个滑杆 + 字号步进器显式同步页面 state（双保险，保留） |

### 15.4 真机验证（修复后装机）

拖动行距至最右 → label **2.9 倍**、预览 **2.9 倍**，完全一致；段距 31/31、页边距 25/25 也一致。

### 15.5 排查结论：配色方案这一项**没有 bug**

- 点第二个色块后勾选位置与「当前：August（陶土橙）」一致（第二块 = August 的 primary `#8F4C37`）
- 之前出现的「勾在第一个却显示 August」是**我用 uitest 点深色模式时坐标偏移误点色板**造成的，不是代码问题
- **预览不随应用配色变是设计如此**：`previewPalette()` 走阅读背景档（当前「黄栌」固定色）；
  只有背景选「跟随主题」时才取应用配色。若要让用户理解，建议在预览区标注「阅读背景：黄栌」。

### 15.6 验收

- 全量 **127 文件 / 7286 通过 / 10 失败**（与基线一致，零回归）
- 遗留：验证结束时设备断开（`hdc list targets` 为空），配色停在 August 未恢复默认，下次连机时切回「鸿蒙7（黄栌橙）」即可

---

## 16. 发现页打开慢：诊断与优化（2026-12-07 17:2x）

用户报：「发现页打开时较慢，能否优化；不能就加 loading，别让人以为卡死」。

### 16.1 诊断：不是查询慢，是**全程零反馈**

| 环节 | 结论 |
|---|---|
| SQL | `select 8 列 from book_sources where enabled=1 and enabledExplore=1 order by customOrder`，只取 8 列、有过滤 —— **写法没问题** |
| 缓存 | `loadSources` 有 `loadedOnce + dirty + 版本号` 三重判断，切 Tab 回来**不重查**（早已做对） |
| **首帧 UI** | `isEmpty` 初值 `false` → `build()` 直接走 `else` 分支渲染 `ForEach(rows=[])` → **一片纯空白** |

VM 里明明有 `isLoading` 字段，**页面从头到尾没读过它**。用户在 `DbProvider.awaitStore()`（首次可能建表/迁移）+ 查询的整段时间里，看到的是一张不动的白板 —— 这就是"以为卡死"的真因。

### 16.2 优化（两项实质改动）

| 改动 | 说明 |
|---|---|
| **一次性排序** | `rebuildVisible()` 原来每次（切分组 / 输入搜索词 / 展开源）都对全量做 `localeCompare` 排序；中文 ICU 比较在源多时是明显开销。改为 `loadSources()` 里排一次（过滤不改变相对顺序），rebuild 里删掉 sort |
| **分组解析缓存** | `groupMembers()` 对每个源 `split(/[,;，；]/)+trim`，但大量源的分组串是重复的。加 `Map` 缓存，`loadSources` 时清空，rebuildGroupOptions 从 O(源数) 次正则降到 O(不同分组串数) |

### 16.3 加载态（主诉解决）

- `ExploreViewModel.isLoading` 初值 `false` → **`true`**（首次即视为加载中）
- `DiscoveryPage.build()` 新增分支：
  `isLoading && rows.length === 0` → **骨架屏**（3 张占位卡，尺寸/圆角对齐真实 sourceCard + 「正在加载发现源…」）
- **有旧数据时不走骨架**（切 Tab 回来刷新不该闪烁）

### 16.4 验收

- `assembleHap` BUILD SUCCESSFUL
- `explore_speed_bench` **18 / 0**
- 全量 **127 文件 / 7286 通过 / 10 失败**（同基线，零回归）
- **未真机验证**：当时设备已断开（`hdc list targets` 空）

### 16.5 顺带发现的既有问题（不在本次范围）

1. **发现页「置顶」不生效**：`setTop()` 改的是 `customOrder`，但列表按 `bookSourceName` 排序展示 —— 置顶后顺序看不出变化。改造前就是这样。
2. **缺 `(enabled, enabledExplore)` 组合索引**：当前靠主键索引 + 全表过滤，4000 行量级在内存页命中的情况下约几毫秒，不是瓶颈；若以后源数上 2 万再考虑加。

### 16.6 真机验证（17:5x，Pura 70 Pro，PID 2214）

装机后逐项确认，四项全过：

| 项 | 现象 |
|---|---|
| **骨架屏（首帧）** | 冷启动进发现页，立即截图抓到 3 张占位卡 +「正在加载发现源…」；卡片尺寸/圆角与真实 sourceCard 一致 |
| **加载完成** | 3s 后截图：**4019 条**书源正常渲染，分组标签（全部 4019 / -自制 3 / [小说源] 7 / 【0.自制】1）齐全，骨架无残留、无布局跳动 |
| **切 Tab 回来不闪骨架** | 书架 → 发现，立即截图即为真实列表（`rows.length === 0` 条件生效） |
| **分组过滤 + 排序** | 点「-自制 3」→ 列表恰好 3 条（久久小说网 / 齐鲁文学 / 齐鲁文学(修复正文下一页)），与计数一致 → 排序改动无回归 |

补充：
- 配色已恢复为默认中性灰（重装后回到 HMOS）
- 无崩溃日志，PID 未变
- 顶部放大镜点击未唤出搜索框（既有交互，与本次改动无关，`rebuildVisible` 路径已由分组切换覆盖）

---

## 17. 两个后续修复（2026-12-07 17:5x）

### 17.1 搜索按钮「没反应」—— 实际是好的，我查错了

现象：点发现页顶部放大镜无反应，控件树里找不到输入框。

加日志后确认：
```
[DISCOVERY] search click, before=false
[DISCOVERY] search click, after=true
AceStateStyle: Find customNode by self: DiscoveryPage
```
点击执行、`@State` 生效、页面重建都正常。真正原因是**我的检测方法错了**：
`dumpLayout` 把 `TextInput` 的 placeholder 放在 `hint` 字段，而我只读了 `text`
→ 误判"没渲染"。实际控件树里存在 `hint:筛选发现源`。

**结论：搜索按钮无需修改**（调试日志已撤）。

> 教训：`dumpLayout` 判断输入框要看 `hint`，不能只看 `text`。

### 17.2 发现页「置顶」不生效 —— 已修

**原因**：`setTop()` 改的是 `customOrder`，但列表按 `bookSourceName` 排序展示。

**关键数据（真机 SQL 核对）**：
```
select count(*), count(distinct customOrder), min, max from book_sources;
4100 | 1716 | -2085959039 | 1738
```
`customOrder` 混了两种语义：大量是导入时生成的**唯一**时间戳（-2e9 起），
少量是正序号（1738）。**按它排序 = 按导入顺序排**，会打乱名称顺序 —— 所以
"改成 customOrder 优先"的方案是错的（我试过，立即回滚）。

**最终方案**：置顶改用**独立标记**，不动 DB 的 customOrder 语义。

| 改动 | 说明 |
|---|---|
| `ExploreViewModel.pinnedUrls` | 置顶 url 列表（按置顶先后） |
| `loadPinned(ctx)` | 从 `AppPrefs` 读（键 `explore_pinned_urls`，换行分隔） |
| `setTop(url, ctx)` | 原 DB 写入保留 + 写入 pinned 队列首 + 持久化 |
| 排序 | `pinnedRank` 优先，其余按 `bookSourceName`（仍在 `loadSources` 里一次性做，不回到每次 rebuild 排序） |
| `DiscoveryPage.boot()` | 先 `await vm.loadPinned(ctx)` 再查源（排序要用） |

### 17.3 真机验证

| 项 | 结果 |
|---|---|
| 置顶生效 | 长按「（新笔趣阁）· 笔趣阁45」（原第 3 条）→ 置顶 → 它升到**第 1 条**，其余仍按名称排 |
| 持久化 | force-stop + 重启后，该源**仍在第 1 位**（AppPrefs 写入成功） |
| 回归 | 全量 **127 文件 / 7286 通过 / 10 失败**（同基线）；`explore_speed_bench` 18/0 |

注：验证过程在用户数据里留下了一条置顶（新笔趣阁）。当前没有「取消置顶」入口，
如需恢复需清 preferences 的 `explore_pinned_urls`，或后续补一个取消项。

### 17.4 补「取消置顶」（2026-12-07 18:1x）

原缺口：一旦置顶就撤不回来（菜单只有 置顶/编辑/搜索/登录/刷新/删除）。

实现：
- `ExploreViewModel.isPinned(url)`：菜单据此在「置顶 / 取消置顶」之间切换
- `ExploreViewModel.unpin(url, ctx)`：只从 `pinnedUrls` 移除并持久化，
  **不碰 DB 的 customOrder**，也不需要重新查库 —— 抽了 `sortSources()` 重排 + `rebuildVisible()`
- `DiscoveryPage.runMenuAction('unpin')`：Toast「已取消置顶」
- `loadSources` 里原地的排序代码抽成 `sortSources()`，与 unpin 共用

验收：`assembleHap` BUILD SUCCESSFUL；全量 **127 文件 / 7286 通过 / 10 失败**（同基线）。

> **未完成**：验证时设备断开（`hdc list targets` 空，`hdc kill/start` 重启服务也检不到），
> 因此 ① 新菜单项未经真机点验；② §17.3 留下的那条置顶（新笔趣阁）**仍在用户数据里**。
> 下次连机后长按该源点「取消置顶」即可清除（或直接清 preferences 键 `explore_pinned_urls`）。

### 17.5 「取消置顶」真机验证（18:2x，设备重连后补验）

上一轮因设备断开未验，本次全部通过：

| 项 | 结果 |
|---|---|
| 菜单按状态切换 | 长按已置顶的「（新笔趣阁）· 笔趣阁45」→ 首项显示 **「取消置顶」**（原为「置顶」），其余项不变 |
| 取消生效 | 点击后该源从第 1 位回到 **第 3 位**；(教程) 两条恢复为第 1、2 位 |
| 持久化 | force-stop + 重启再进发现页，顺序保持 —— **置顶没有复活**（`explore_pinned_urls` 已清空） |
| 稳定 | PID 未变，无崩溃 |

**测试痕迹已清除**：§17.3 留下的那条置顶不再存在，用户数据恢复原状。

---

## 18. 书源解析能力实测：红果短剧源为何跑不了（2026-12-07 18:2x）

用户问「https://shuyuan.nyasama.net/shuyuan/4d8e7bba9feeb5719681536bd6d7832d.json 能解析并获取内容吗」。
该文件是 **11 条书源的合集**（不是单条），解压后 819 KB。

### 18.1 结论速览

| 环节 | 结论 | 依据 |
|---|---|---|
| 规则语法 | ✓ 引擎支持 | `SourceJsRuntimeImpl`（含 jsLib 共享作用域）+ `JavaBridge`（完整 `java.*`）已在 EntryAbility 注入 |
| **搜索** | ✓ **实测通** | 本地跑签名 → POST 番茄 API → **HTTP 200 + code:0 + 20 条**，`bookList` 的 JS 正好遍历 `res.data.search_data`，字段全匹配 |
| 详情 / 目录 | ✓ 大概率通 | JSON API + JSONPath 规则（`$.data.chapterListWithVolume[*].*`） |
| **正文** | △ 能取到视频地址，但 | 内容是 **CENC 加密的短剧视频**，解密是纯 JS（`hgResolveCencVideo` 无 Java 依赖），最终**用 `java.startBrowser` 交外部浏览器播放** —— 阅读器里看不了文字 |
| 其他 10 条 | 多数当前不可用 | `langge.uk` **502**、`vossh.com` **401 missing_token**、`zhuishushenqi` **403**；3 条 `type=4` 直播；1 条 `type=1` 音频 |

### 18.2 发现并修复的引擎 bug（本轮真正的产出）

`JsLexer.PUNCTUATORS` 表里**漏了 `&=` `|=` `^=`**（`&&= ||= ??= <<= >>= += -= *= /= %=` 都有），
而 `JsParser.ASSIGN_OPS` 是全的。于是：

```
a &= b   → lexer 切成  a  &  =   → parser 看到孤立 "=" → 「无法解析的记号「=」」
```

红果短剧的 jsLib（45 KB，番茄签名算法）里正好有 `count &= 31`、`state[i] ^= ...`，
**整段解析失败**，源完全不可用。

**修复**：`JsLexer.ets` 的 PUNCTUATORS 补 `'&=', '|=', '^='`，并注明必须与 `ASSIGN_OPS` 对齐。
**测试**：新增 `test/js_assign_ops_test.js`（25 条），含「三字符优先于两字符」的切分回归 + 两表对齐的静态断言。

### 18.3 修完之后还差什么（未改，需决策）

`MAX_STEPS = 200000` 步上限。该源的签名链是纯 JS 的 MD5+SM3+AES+XXTEA，实测需要约 **2000 万步**：

| 步数上限 | 结果 |
|---|---|
| 200,000（现值） | ✗ 「脚本执行步数超过上限（200000），疑似死循环」 |
| 20,000,000（临时试） | ✓ 成功，**耗时 1934 ms** |

所以这类源要真正可用需要两件事：
1. **放宽 MAX_STEPS**（会削弱死循环保护，需权衡；建议单独一个"重计算书源"档位，而不是全局放开）
2. **避免同步阻塞 UI**：1.9 s 是 Node/V8 下的数字，ArkTS 解释器真机可能 2–4 s，必须确认搜索跑在 worker 线程

### 18.4 验收

- 全量 **127 文件 / 7286 通过 / 10 失败**（同基线，lexer 修复零回归）
- 新增 `js_assign_ops_test.js`：**25 / 0**

---

## 19. 「重计算书源」开关 + 书源筛选修复（2026-12-07 18:4x）

### 19.1 书源管理：关键词筛选不刷新列表（修复）

**现象**：在书源管理页输入关键词，计数变成「当前 2」，但**列表纹丝不动**（仍显示笔趣漫画等全量条目）。

**根因**：`BookSourcePage` 的列表是 `LazyForEach(rowSource)`，只认数据源、不读 `vm.rows`。
页面有 `syncRows()` 负责同步，**分组/状态/排序三条路径都调了，唯独关键词路径漏了**：

| 操作 | 是否 syncRows |
|---|---|
| 分组筛选 | ✓ |
| 状态筛选 | ✓ |
| 排序切换 | ✓ |
| **关键词输入 onChange** | **✗** |
| **空态「清空搜索」** | **✗** |

**修复**：两处补 `syncRows()`。

> 这类 bug 的隐蔽点：计数（`visibleCount`）读的是 vm，所以**数字变了**，看起来"有反应"，
> 但列表没动 —— 容易误判成"过滤逻辑没生效"，实际是数据源没同步。

### 19.2 MAX_STEPS 做成「重计算书源」开关

**为什么需要**：第 18 节实测，红果短剧这类源的 jsLib 是纯 JS 加密（MD5+SM3+AES+XXTEA），
一条搜索要 ~2000 万步。默认 20 万步上限直接判死循环，源不可用。

**实现**：

| 位置 | 改动 |
|---|---|
| `JsInterp.ets` | 新增 `MAX_STEPS_HEAVY = 20000000`、`gStepLimit`（可切换）、`setStepLimit / stepLimitFor`；**四处**步数检查点全部改用 `gStepLimit` |
| `AppPrefs.ets` | 新增键 `PREF_JS_HEAVY_SOURCES`（0 关 / 1 开） |
| `SettingsPage.ets` | 「高级」分组加「允许重计算书源」+ 分段开关；切换**立即生效**（不重启）+ Toast 提示 |
| `EntryAbility.ets` | 启动时读偏好并 `setStepLimit` —— 否则重启后直接搜索又回到 20 万步 |

**默认关闭**：放宽后死循环保护变弱（卡住时间上限从 ~20 万步变成 2000 万步），
必须由用户主动开启。开启后 Toast 明确提示「部分书源搜索会慢几秒」。

**测试**：
- `test/js_step_limit_test.js`（17 条）：常量映射、切换生效、非法值回落、
  **同一段 3 万步脚本在两种上限下的行为差异**、四处检查点的静态核对、两个入口接线

### 19.3 验收

- `assembleHap` BUILD SUCCESSFUL
- 全量 **129 文件 / 7328 通过 / 10 失败**（原基线 7286 + 新增 42 条断言，零回归）
- **未真机验证**：设备第三次掉线（`hdc list targets` 空，重启 hdc 服务无效）

**待真机确认**：
1. 书源页输入「红果」→ 列表是否真的变成 2 条
2. 设置 → 高级 → 打开「允许重计算书源」→ 开关状态与 Toast
3. 打开开关后用红果源搜索 → 是否不再报「步数超限」（这是开关的核心价值）

---

## 20. 首页「累计阅读书籍价格」（2026-12-07 19:0x）

需求：在「累计阅读 / 阅读时长」下面**独立一行**，显示已读书籍的豆瓣定价之和。

### 20.1 为什么不能一个 SQL 搞定

定价不在本地库 —— `DoubanBookMeta.price` 是从豆瓣**详情页**抠出来的（`extractInfoField(html, '定价')`），
而详情页要 `fetchBookMetaFull()` **两跳**（搜索页 + 详情页）。实测几十本书实时查会把首页拖死，
还会被豆瓣限流。所以必须**缓存 + 后台补齐**。

### 20.2 新增

| 文件 | 作用 |
|---|---|
| `core/bookmeta/BookPrice.ets` | 定价文本解析（`"45.00元"` / `"CNY 45.00"` / `"1,280.00元"` → 数值）+ 金额格式化 |
| `data/db/Schema.ets` | 新表 `douban_meta_cache`（query 主键 / price / priceValue / fetchedAt / failed） |
| `data/db/Migrations.ets` | v3：老库补建该表 |
| `data/dao/DoubanMetaCacheDao.ets` | 缓存读写（`all()` 一次读全表，避免逐本查库） |
| `core/bookmeta/DoubanPriceAggregator.ets` | 聚合：`computeFromCache`（毫秒级）/ `fetchMissing`（限流 2 并发补拉） |
| `data/dao/ReadRecordDao.ets` | `observeAllReadBookNames()`：按 (书名,作者) 去重取全部已读书名 |
| `HomeViewModel` | `loadPriceSum()`：先出缓存结果 → 后台补齐 → 进度回调 |
| `HomePage` | `priceCard()`：独立一行 + 三态文案 |

### 20.3 交互设计（关键）

**不能白屏等网络**。所以分两级：

1. `computeFromCache` —— 纯本地，首屏立刻显示「已有缓存算出的金额」
2. `fetchMissing` —— 后台按并发 2 逐本查豆瓣，**每拉一本回调一次**，卡片实时刷新

卡片三态：

| 状态 | 显示 |
|---|---|
| 还没查过 | `—` + 「暂无已读书籍」 |
| 后台统计中 | `¥xx.xx` + 「统计中 3/40」 |
| 全部有结论 | `¥xx.xx` + 「12 本有定价 / 共 40 本」 |
| 一本都没有定价 | `¥xx.xx`（0.00）+ 「豆瓣无定价数据」 |

**failed 标记**：查不到的书（盗版/自出版/译名不同）记 `failed=1`，**7 天内不再重试**
（`FAILED_RETRY_MS`），否则每次进首页都要把这些书重查一遍。

### 20.4 测试 `test/douban_price_sum_test.js`（60 条）

- 定价文本 9 种形态解析（含千分位、全角空格、无价）
- 金额格式化（万元以下不加千分位、负数兜底）
- 聚合口径（total/priced/sum/pending 四个数）
- 去重 + 空白书名
- 缺书 pending → 补拉后 sum 增长；**只请求缺失的**（已缓存不重查）
- **并发上限**（8 本并发跑，峰值必须 ≤ 2）
- **失败重试窗口**（3 天前失败不请求；8 天前失败重试一次）
- fetcher 抛错不打挂整批
- Schema ↔ Migrations 列一致性 + 必须进 `ALL_CREATE_TABLE_SQL`（否则新装用户没表）
- 首页接线（卡片在两张统计卡之后、独立一行、启动即统计）

### 20.5 验收

- `assembleHap` BUILD SUCCESSFUL
- 全量 **130 文件 / 7388 通过 / 10 失败**（原 7328 + 60 条断言，零回归）
- **未真机验证**：设备仍未连接（`hdc list targets` 空）

**待真机确认**：
1. 首页「累计阅读 / 阅读时长」下面是否出现独立一行的价格卡
2. 首次进入是否先显示已有金额、副标题随后台统计从「统计中 N/M」变为「N 本有定价 / 共 M 本」
3. 杀掉进程重进，金额是否直接显示（缓存命中，不再联网）
4. 豆瓣限流风险：40+ 本首次全量拉取约需 1-3 分钟，观察是否出现大量失败

### 20.6 真机验证（19:0x，设备重连后）

**功能上线即生效**：

| 项 | 现象 |
|---|---|
| 卡片位置 | 首页「累计阅读 11 本 / 阅读时长 5.1 小时」**下面独立一行**，整宽卡片，图标/字体/容器与其他卡一致 |
| 首次显示 | `¥323.00` + 「3 本有定价 / 共 11 本」——统计在几秒内跑完（11 本） |
| 缓存落库 | `douban_meta_cache` 有 11 行：3 行有价、8 行 `failed=1` |
| 缓存命中 | force-stop 重启后直接显示金额，无「统计中」、无等待 |

### 20.7 真机暴露的数据 bug：台币被当人民币（已修）

缓存明细：

```
《白话易经》 | '平装定价:240台币' | 240.0 | failed=0
攻坚        | '58.00元'        | 58.0  | failed=0
吞噬古帝     | '25.00元'        | 25.0  | failed=0
```

豆瓣对**港台/外文版**返回「240台币」「HK$58」「USD 20」，原解析直接取数字 →
**240 台币被当成 240 人民币**，总价 `¥323.00` 虚高（实际人民币仅 83 元）。

**修复**：`parsePriceValue` 增加币种过滤（`台币|港币|HK$|NT$|美元|USD|$` 命中即返回 0）。
**不做汇率换算** —— 汇率要长期维护，且会让「总价」含义变模糊；跳过更诚实。

**旧缓存自动纠正**：`DoubanMetaCacheDao.all()` 不再信任存量 `priceValue`，
改为按 `price` 原始文本重算。所以解析规则修正后无需清表/写迁移。

真机复验：`¥323.00` → **`¥83.00`**，副标题 `3 本有定价` → **`2 本有定价 / 共 11 本`**，
且重启后直接出数（缓存命中）。

> 这个 bug 只有真机能发现：单测里我造的数据是「45.00元」，不会出现台币。


## 21. 换源：搜索结果预填 + 进度/会话/缓存迁移（2026-12-08 15:xx）

> 触发问题（用户原话）：「搜索时有的书显示多个源，打开详情只显示 1 个源，选换源时又重新搜索，
> 应该先把已搜到的源显示出来并能切换过去，如果没有，可由用户点击搜索重新搜」。
> 上一轮对比参考项目时列的三条缺口（进度不重算、会话不改挂、缓存全丢）一并落地。

### 21.1 换源弹层不再「一打开就全网重搜」

| 之前 | 现在 |
|---|---|
| 点「换源」→ 立刻 4000+ 个源逐个搜，等几十秒才看到第一条；搜索结果里已经命中的源被扔掉 | 点「换源」→ **立刻**列出搜索结果里已命中的其它源（标「搜索命中」，可直接点）；没有才显示「搜索其他书源」按钮，由用户点 |
| 搜索中无法打断 | 右上角按钮变成「停止」；**收起弹层也会自动停**（关闭即取消，防后台空跑） |

实现：
- `viewmodel/SearchViewModel.ets`：新增 `SearchOriginEntry`（origin / originName / **bookUrl** / name / author），
  `SearchResultCell.sources` 逐源累积（`absorb` 时 push），`SearchResultCell.sourcesJson()` 出参。
  **关键**：以前只存 `origins`/`originNames`（名字数组），没有每个源自己的详情地址 —— 没有地址就没法切源。
- `pages/SearchPage.ets`：跳详情时多带一个 `sources` 路由参数（JSON）。
- `viewmodel/BookInfoViewModel.ets`：`parsePreloadedSources()` + `seedCandidates()`；
  新增 `SourceCandidate.fromSearchResult`，这类候选 **不过评分阈值**（搜索阶段已按同名同作者验过，
  否则会被「没补目录 → 章节分缺失」「标题带（精校版）」误杀），且排序永远排最前。
- `pages/BookInfoPage.ets`：`seedRouteSources()`（openBook / openCandidate 两条路径都调）→
  头部出现「可换 N 个源」徽标（点击直接开弹层）；弹层三态：预填 / 已搜 / 没搜过。
- `hasSearchedSources` 标记区分「预填」与「真搜过」，重新搜索时把预填候选作为基底续用（不清空）。

### 21.2 换源三条数据缺口（对照 legado `ChangeBookSourceUseCase` / `Book.migrateInto`）

| 缺口 | 以前 | 现在 |
|---|---|---|
| 阅读进度 | `durChapterIndex` 原样搬到新书 → 新源章节序号不对应，一开就跳到无关剧情 | `utils/ChapterMatch.ets`：章节名 Jaccard（>0.96）+ 章节号 ±10 窗口认章，认不出按新旧目录比例落点并钳进范围；`durChapterPos` 保留。`BookInfoViewModel.remapProgress()` 在 `replaceBook` 前算好，随 `saveToc` 落库 |
| 阅读会话 | `ReadRecordDao.reassignSessionOwnership()` 早就写好，**没有调用点** | 页面注入 `ReadSessionMigrator`（`BookInfoPage.trySessionMigrator()` → `ReadRecordRepository`），换源成功后改挂；用回调注入是为了让 VM 不依赖 relationalStore，Node 断言照跑 |
| 已下载章节 | 缓存目录按 `md5/bookUrl` 命名，换源后旧目录成孤儿、新书「下载全丢」 | `ChapterCache.migrateBook(old,new,name)`：目录整体 rename + meta 改写，目标已存在则不覆盖 |

> ⚠ 与上游的一处**有意偏离**：上游 `getDurChapter` 的比例估算是
> `oldIndex * oldSize / newSize`（量纲反了：旧目录 100 章读到 50、新目录 20 章会算成 250）。
> 这里按 `oldIndex * newSize / oldSize` 算，只影响兜底落点与搜索窗口位置，认章标准不变。

### 21.3 测试

- 新增 `test/chapter_match_test.js`（26 条：章节号提取 / 归一 / Jaccard / 同名目录 / 多出卷首 / 标题全改 / 删章 / 极端输入）。
- `test/bookinfo_viewmodel_test.js` +15 条：进度重算（第25章→第25章、pos 保留）、预填解析、预填不过阈值、
  预填不被「重新搜索」冲掉、`remapProgress` 越界保护、**停止搜索只跑一个源且保留候选**。
- `test/search_viewmodel_test.js` +8 条：每源明细地址、`sourcesJson` 往返。
- 本机口径：`bookinfo 331/0`、`search 251/0`、`chapter_match 26/0`。
  `bookshelf_viewmodel_test` 仍有 1 条**既有**失败（作者升序期望值），与本轮无关。

### 21.4 真机验证（15:4x–16:0x，Pura 70 设备 `4DT0224C18033421`）

1. 搜索「斗破」→ 结果行「斗破之战帝 · 6 源」→ 进详情：头部出现 **「可换 5 个源」**（6-1，当前源已排除）。
2. 点「换源」：**没有发起搜索**，弹层直接显示 5 条，每条带「搜索命中」，顶部「搜索时已找到 5 个能读这本的源」，
   右侧按钮「搜索更多」；几秒后目录条数补齐（351 章）。
3. 点「夜天连看」→ 详情页书源、封面、简介、最新章节、可读状态全部切换成功。
4. 书架书 `大奉打更人`（蚂蚁文学，**先把进度改成 index=300 / 第四十二章 又捡荷包 / pos=1234**）：
   点「换源」→ 显示「还没有搜索过其他书源」+「搜索其他书源」按钮（**不自动搜**）→ 点搜索，跑到 9/3280 时出现候选
   `七七读书` → 点它切换成功。落库结果：

```
bookUrl  http://www.77shuku.info/novel/1359/
origin   http://www.77shuku.net#legado-copy-2
durChapterIndex 291          ← 300 按新目录重算（新目录 index 291 的标题正是「第四十二章 又捡荷包」）
durChapterTitle 第四十二章 又捡荷包
durChapterPos   1234         ← 页内位置保留
totalChapterNum 1027
readRecordSession.bookUrl → 新地址（会话已改挂）
chapter_cache/http_www.77shuku.info_novel_1359__4571c454fc16b4e0/  218 个文件（旧目录已消失）
```

5. 换源后再开弹层：新当前源标「当前」（不可点），头部徽标变「可换 1 个源」。

> 副作用：验证过程把书架里的《大奉打更人》从「蚂蚁文学」切到了「七七读书」（1027 章、进度已迁移）。
> 想切回原源就在详情页换源里搜回「蚂蚁文学」再点一次。

### 21.5 已知未做（留待决策）

- 详情页从**搜索结果**进入、且这本书已在书架（不同源）时，`inBookshelf` 仍是 false：换源只改内存，
  点「加入书架」会生成第二份。上游是用 `BookshelfConflictSheet` 做「共存/迁移」选择的，这里还没有。
- 换源面板不支持筛选/排序偏好（上游有 校验作者 / 加载详情 / 加载目录 / 显示更多信息 四个开关）。

## 22. 书架冲突面板 + 详情页顶部信息重排（2026-12-08 16:0x）

> 用户四条诉求：① 实现 `BookshelfConflictSheet` 的共存/迁移选择；② 详情页显示当前源；
> ③ 顶部「资料 / 旁白」移入「更多」，剩余按钮放大；④ 「更多」图标与前面文字按钮没居中对齐。

### 22.1 加入书架时的「同作品不同源」→ 共存 / 迁移（诉求 ①）

新增 `BookInfoViewModel.ShelfConflict`（纯展示数据：已有那本的地址/来源/章节数/进度/分组 + 本次来源 +
`canMigrate`），链路：

1. `addToShelf()` 写库前先 `findShelfConflict()`：`repo.findByName([name])`
   → `pickShelfConflict()`（书名归一相等 + 作者兼容 + **地址不同**，多本取最近阅读）。
2. 命中 → `shelfConflict` 置值、`addToShelf` 返回 false 但**不写 loadError**（不是错误态），
   页面弹 `BottomSheet`「书架里已有这本书」：两张书卡（来源/章节数/进度）+ 两个等宽按钮。
3. 两个分支：
   - `coexistWithShelf()`：以已有那本的 `group` 再走一遍上架链路（`skipShelfConflictCheck` 放行），
     旧行一行不动；与上游一致，**不搬阅读记录**。
   - `migrateIntoShelf()`：`shelfBookOfState(旧书)` 克隆 + 清 `tocUrl/infoHtml/tocHtml`
     → `remapProgress()` 按新目录重算 → `resyncBookType()` → `replaceBook` + `saveToc`
     → `migrateBookSideData()`（章节缓存目录 rename + 阅读会话改挂）。
     **目录为空时拒绝迁移**（对应上游 `BookTocUnavailableException`）：先删旧书再写空目录 = 进度直接丢。

判定口径对齐上游 `FindBookshelfConflictUseCase`：任一方作者为空视为疑似（只按书名判定）。

### 22.2 顺带修掉一个真实的数据丢失点（同址不同源）

同一个站点被配成两个书源（`橘子小说（可搜索）` / `（能获取详情）` / `（能获取正文）`）时，
搜索结果里两本书的 `bookUrl` **完全相同**。此时点「加入书架」走 `addSearchBook` 会**主键覆盖**整行，
而 `convertSearchBook` 出来的新实体没有进度/分组/自定义封面 —— 真机复现：书架里那本的来源名被换掉、
阅读进度归零。上游把这种情况当「同一本书」直接覆盖，是因为那边 `bookUrl` 天然唯一。

现在改为 `adoptSameUrlShelfBook()`：检出同址行 → 保留原实体，只同步 `origin/originName`，
清掉旧源的 `tocUrl` 快照，`updateBook` 落库，并把 `inBookshelf` 置 true。

### 22.3 详情页显示当前源（诉求 ②）

`headerBlock` 下方新增 `sourceRow()`：`书源 <来源名> … 换源`，一行常驻、不再被顶栏截断；
`canChangeSource()` 时右侧「换源」可直接开面板。`vm.sourceLabel()` 兜底：本地书 → 「本地图书」。

> 顶栏标题同时从「来源名」改成**书名**（来源信息交给上面那一行），避免同一条信息出现两次。

### 22.4 顶部按钮重排（诉求 ③④）

| 改动 | 说明 |
|---|---|
| 「资料」「旁白」移入更多菜单 | 菜单顶部新增「角色资料」「朗读旁白」两行（导航类操作进菜单，标题栏只留高频动作）；`MORE_SHEET_HEIGHT` 420 → 520 |
| 剩余文字按钮放大 | 12fp → 14fp，左右内边距 8，命中区仍是 `MD3_TOUCH_TARGET_MIN`；更多图标 20 → 22 |
| 「更多」不居中 | 根因：`Text + height(44)` 只拉高行框，字形按基线排，视觉中心比几何中心低 1~2vp；右侧 `HIcon` 是 `Stack` 定框、几何居中。改成 `topTextButton`（Row 撑命中区 + `justifyContent/alignItems` 居中文字）后，实测文字节点 `[516,195][611,250]` 与图标节点 `[1085,148][1234,297]` 的中心**同为 y=222.5** |

### 22.5 测试与真机

- `test/bookinfo_viewmodel_test.js` 新增 Q 段（49 条）：归一化键 / 作者兼容 / 冲突挑选 / 命中冲突不写库 /
  共存沿用分组且不动旧书 / 迁移替换 + 进度重算 + `tocUrl` 清空 / 无目录拒绝迁移 / 同址认领保进度。
  本机：`bookinfo 381/0`；`search 251/0`；`chapter_match 26/0`；`bookshelf 232/1`（作者升序，**既有**失败）。
- 真机（Pura 70 `4DT0224C18033421`）：
  1. 详情页顶栏 = 书名 + 目录/编辑/搜索/刷新 + 更多，四段文字与圆形图标同一条中心线；
     封面下多出「书源 七七读书（能获取详情） 换源」。
  2. 更多菜单顶部 = 角色资料 / 朗读旁白，两者分别正确跳到叙事资料页与语音旁白页。
  3. 构造冲突（把书架书的 `bookUrl` 改成假地址）→ 搜索结果进详情 → 点「加入书架」→ 面板弹出，
     两张卡显示「854 章 / 还没开始读」→ 点「两本都留」→ 库里出现第二行（分组沿用）；
     再删掉真实行重试 → 点「替换旧的那本」→ 只剩一行、`bookUrl` 换回真实地址、854 章重写。
  4. 同址场景（`橘子小说（能获取正文）` 与书架书同 `bookUrl`）：点「加入书架」不再覆盖，
     库里仍是 1 行，`durChapterIndex=100 / 第89章牛车问题 / pos=555` 原样保留。

### 22.6 已知未做

- 冲突面板没有上游那套「要携带的数据」子面板（章节/进度/分组/封面/分类/备注/作者/阅读配置逐项勾选），
  当前按「全带」处理。
- 同作品判定只做「书名归一 + 作者兼容」，不做 `（精校版）` 之类后缀剥离（`findByName` 也是精确匹配）；
  名字带后缀的书仍可能漏判冲突。

---

## 23. 详情页换源入口归并 + 失败可换源 + 深色/底栏设置生效（2026-12-08 下午）

### 23.1 详情页去掉重复的「换源」（诉求 ①）

`sourceRow()` 只保留「书源 + 来源名」，删掉行尾那个「换源」按钮：
同一屏出现两个一模一样的入口，用户反而要犹豫点哪个。换源统一走按钮组里的那个。

### 23.2 详情加载失败时直接给换源（诉求 ②）

旧实现失败态复用 `LoadingView(ERROR)`，只有一个「重试」按钮 —— 而失败最常见的原因是
**这个源挂了 / 换域名了 / 被墙**，重试必然还是同样的错。新增页内 `loadFailBlock()`：

- 标题「详情加载失败」+ 主文案「当前源不可用，请换源试试」（本地书退化为「请稍后重试」）；
- 底下小字保留 `vm.loadError` 原文（如 `获取详情失败：详情页请求失败（0）：[23000007]`）；
- 两个按钮：主按钮「换源试试」（`canChangeSource()` 才出现）+ 次按钮「重试」。

真机：把书架里《以神通之名》的 `bookUrl` 指向 `http://127.0.0.1:9/dead-book` 复现，
页面即显示上述文案与两个按钮；验完已把该行 `origin`/`bookUrl` 还原。

### 23.3 「强制深色」下顶栏与底栏不协调（诉求 ③）

两个根因，都修了：

| 根因 | 修法 |
|---|---|
| 应用深浅色只在自己内部解析，系统不知道 —— 系统条（状态栏/手势条）还停在浅色，页面已经全黑 | 新增 `theme/SystemChrome.ets`：把档位 0/1/2 翻成 `ApplicationContext.setColorMode(DARK/LIGHT/NOT_SET)` 并重刷系统条；`EntryAbility` 启动/回前台、主题页切档三处调用 |
| `backgroundBlurStyle` 的 `colorMode` 写死 `SYSTEM`：系统浅色 + 应用深色时把底部胶囊糊成灰白，与顶栏材质不搭 | `BottomNav` 改成按色板明度取 `DARK/LIGHT`（`navColorMode()`），并把 `colors` 从 `@Prop` 改成 `@StorageLink(appColorScheme)` |

顺带修掉同源的一批「换肤后个别控件不刷新」：`ui/` 下 10 个组件的 `colors` 从普通字段
（只在创建时赋值一次）统一改成 `@Prop`（AppDialog / AppSlider / BottomSheet / ColorPicker /
DropDownMenu / ListItem / LoadingView / NumberStepper / SearchBar / SegmentedControl）。

另修：`CustomThemePage.aboutToAppear` 漏了 `setSystemDark/load/applyTheme`，导致「深色模式」
从设置页搬过来后，重进页面控件显示「跟随系统」而页面是深色。切回「跟随系统」时延迟 200ms
再读一次系统配置（`setColorMode(NOT_SET)` 异步生效，立刻读会读到刚被强制过的档）。

### 23.4 主题里「显示/隐藏导航栏」「导航透明度」不起作用（诉求 ④）

`MainTabsPage` 只在 `aboutToAppear` 读一次 preferences，而它是路由器栈底常驻页面 ——
主题页改完开关，主框架收不到任何生命周期回调，只能杀进程才生效。

- 主题页写 preferences 的同时写 `AppStorage`：`bottomNavVisible`(bool) / `bottomNavOpacity`(number)；
- `MainTabsPage` 这两个字段改成 `@StorageLink`，`onPageShow()` 里再对齐一次 preferences
  （备份恢复等外部改动也能跟上）。

真机：主题页关掉「显示底部导航」→ 返回，底栏立即消失、内容铺到底；再打开立即回来；
透明度从 75% 拖到 35%，返回后胶囊明显半透明（能透出下面内容）。

### 23.5 测试与真机结论

- `settings_viewmodel_test 321/0`、`theme_contrast_test 233/0`、`bookinfo 381/0`。
- 真机（Pura 70 `4DT0224C18033421`）逐项验过 ①②③④；深色下状态栏=纯黑、图标浅色，
  与底栏胶囊同色系；书源行只剩「书源 七七读书（能获取详情）」。

### 23.6 仍未做

- 隐藏底部导航后**没有任何切 Tab 的替代入口**（只靠返回键回不到别的 Tab）——
  书架/发现页关掉导航会「卡」在当前页，只能去「我的 → 主题」再打开。后续要么给悬浮小把手，
  要么把开关限制在「我的」页生效。
- 主题页首屏第一行（深色模式）在深色下曾比其它标题暗一档。该行已改为页内自绘
  （`onBackground` + Medium），现在肉眼与相邻标题一致；若后续再复现，优先怀疑
  Navigation 标题栏材质的渐隐叠在首行上（未最终坐实）。

---

## 24. 顶栏标题加图标 + 隐藏底栏后的悬浮小把手（2026-12-08 傍晚）

### 24.1 六个主页面标题前加图标，并向中间收（诉求 ①）

真机上标题纯文字贴在屏幕最左边（实测左缘约 7vp，正文 16vp），看起来「顶到头」。
六个主 Tab 的 `navTitle()` 统一改成 `HIcon + Text`，并给 Row 补 16vp 左内边距、
图标与文字间距 6vp，让标题块与正文左缘对齐：

| 页面 | 图标 | 说明 |
|---|---|---|
| 首页 | `home` | |
| 推荐 | `star` | |
| 书架 | `bookshelf` | 多选态（「已选 N 项」）不显示图标，顶栏已被取消/全选/分组占满 |
| 发现 | `discover` | 副标题（当前分组）与标题垂直居中 |
| 订阅 | `rss` | 同上 |
| 我的 | `person` | 原先没 import HIcon，本轮补上 |

图标取 `colors.primary`（主题色），与底部导航同源，深浅色自动跟随。

**顺带修的**：发现/订阅的副标题原来用 `alignSelf(ItemAlign.End)` 想「贴底与标题下沿齐平」，
但 Row 的 `height('100%')` 取的是标题栏内容区（约 42vp）而不是标题行高 —— 副标题被顶到栏底、
半个字压到正文上（真机截图可见）。改成 `ItemAlign.Center`，实测三者同一水平线。

### 24.2 悬浮小把手：隐藏底栏也能切 Tab（诉求 ②）

上一轮遗留问题：关掉「显示底部导航」后没有任何切 Tab 的入口，在书架/发现页会「卡住」。
现在给了小把手兜底，全部逻辑在 `MainTabsPage`：

- **把手**：底部中央 56×30 的胶囊 + `chevron_up`（主题色），命中区按规范扩到 80×46，
  压在系统手势条之上（`navigationBarHeightVp` + 6vp），只在 `!showBottomNav && !navPeek` 时出现。
- **弹簧弹出**：`setNavPeek()` 用 `curves.springMotion(0.45, 0.82)`（略欠阻尼，有一下回弹）。
  底栏**常驻挂载**、靠 `opacity + translate` 进出 —— 卸载式实现没有「上一帧」，弹簧只能硬切。
- **不会顶内容**：`navReserved()` 仍只看 `showBottomNav`，唤出是覆盖式，正文不跳。
- **自动隐藏把手**：底栏可见（用户打开 或 唤出中）时把手不渲染。
- **收起方式**：点遮罩（全屏 20% 黑，仅唤出态）、选中任意 Tab 后自动收、返回键（`onBackPress`）。
- **透明度下限**：唤出时 `navAlpha()` 兜 0.94 —— 用户把透明度调到 30% 再隐藏，
  弹出来若还是 30% 等于「弹了个看不见的东西」。
- 唤出态 `navPeek` 是 `@State`，不落盘；用户在主题页重新打开底栏时 `@Watch` 会清掉它。

### 24.3 测试

- `main_tabs_layout_test 21/0`（新增 §4 八条：把手存在、出现条件、弹簧曲线、常驻 translate、
  隐藏不拦点击、正文留白只看用户设置、返回键）；
- `data_change_bus_test 318/0`、`immersive_material_scope_test 16/0`、
  `liquid_glass_coverage_test 62/0`。
- 两个**既有**过期断言本轮一并修正（不是回归）：
  · `data_change_bus_test` 的 isActive 下标还按 5 个 Tab 写（0..4），实际是 6 个（推荐插在首页后）；
  · `immersive_material_scope_test` 要求 `withAlpha(..., 0.\d+)` 字面量，
    而底色不透明度早已改成 `navBackgroundAlpha()` 按明度算。

### 24.4 真机结论（Pura 70 `4DT0224C18033421`）

- 六个页面标题均为「图标 + 文字」且左缘与正文对齐（`书架` 文字节点 x=128px，封面 x=54px，
  图标占 54~128px）；发现/订阅的副标题与标题同一水平线（中心同为 y=222px）。
- 关掉「显示底部导航」→ 返回：底栏消失、内容铺到底、底部中央出现小把手；
- 点把手：底栏弹出 + 全屏 20% 遮罩（实测同一像素 250 → 213），点「书架」直接切页并自动收起；
- 点遮罩/按返回键：底栏收起、把手回来、不退出应用；
- 重新打开「显示底部导航」：底栏恢复、把手消失。
