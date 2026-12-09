# HANDOFF：2026-12-09 审查修复批次（状态文档）

> **接手第一件事：打开 [`HANDOFF-AUDIT-FIX-VERIFY-2026-12-09.md`](HANDOFF-AUDIT-FIX-VERIFY-2026-12-09.md) 并逐条验收。**
> 本文件只回答「现在到哪一步、改了什么、哪些故意没改、为什么」。
>
> 写作时间：2026-12-09 夜 · 所有环境事实在本机实测（命令与输出都在下面，不是抄的）
> 上一批次文档：[`HANDOFF-AUDIO-READER.md`](HANDOFF-AUDIO-READER.md)（同一天早些时候，**已部分失效**，见 §1.6）

---

## 0. 速览

| 项 | 值 |
|---|---|
| 工程根 | `/vol3/1000/hermes/legado-harmony` |
| 分支 / HEAD | `master` / `7166300` |
| 待推送 | **0**（已推到 `origin/master`，远端 SHA 实测一致） |
| 版本 | **1.0.8 / versionCode 1000008**（`AppScope/app.json5`、根与 entry 的 `oh-package.json5` 三处一致） |
| 本轮交付 | 10 个 commit：**P0 × 1、P1 × 11、P2 × 20** 修复 + 2 处既有测试缺口修正 |
| 证据状态 | **只有代码证据 + 单测证据。零设备证据**（`hdc list targets` = `[Empty]`，本轮改动一次都没上过机） |
| 未修 | **3 条**（都有明确理由，不是遗漏）见 §3 |
| 刻意不改 | **5 条**（看着像问题，实际成立）见 §4 |

**「零设备证据」不是谦虚话**：下面 §2 每一行改动都只过了编译与单测。音频播放、浮动条拖动、
切章连点、实况窗切换这些交互单测一律盖不到，**必须上机走一遍**。

---

## 1. 环境事实（本机实测，2026-12-09 夜）

### 1.1 构建

唯一正确命令（**不要用 `/vol2/1000/DevEco/scripts/build.sh` 编 legado 之外的工程**，
该脚本第 6 行硬编码 `PROJ=/vol3/1000/hermes/legado-harmony`）：

```bash
bash /vol2/1000/DevEco/scripts/build.sh
```

实测最后一次输出：`BUILD SUCCESSFUL in 49 s 283 ms`、`ERROR 数: 0`。

- 脚本行为：编译 → 把产物**剪切**到 `/vol2/1000/DevEco/hap/`（同时在 `$PROJ/Release/` 留一份）
- **`build-profile.json5` 里没有 `signingConfig` 段** → 编出来的永远是 **unsigned** HAP，
  签名是独立的一步，见 §1.2
- `/vol2` 是 btrfs trimacl 卷，落盘后权限可能变 000，脚本已显式 `chmod 644`

### 1.2 签名 + 装机（一条命令）

```bash
# 密码不在仓库里，通过环境变量传入；不给则回落到自签 xiaobai（华为设备会报 9568322）
WYF_KEYSTORE_PWD=<向用户索取> bash /vol2/1000/DevEco/scripts/rebuild-install-wyf.sh

# 只要重签当前 unsigned、不重编：
bash /vol2/1000/DevEco/scripts/rebuild-install-wyf.sh --sign-only
# 编译+签名但不推送安装：
bash /vol2/1000/DevEco/scripts/rebuild-install-wyf.sh --no-install
```

**实测核对过的事实**（这条链最容易出错，所以逐项验证过）：

> ⚠ **诚实标注**：签名脚本的**全文已逐行读过**，包名/profile 匹配、keystore 选择逻辑、
> `--sign-only` / `--no-install` 参数都是脚本里实现过的；但**完整签名流程本轮没有实跑**
> —— 缺 `WYF_KEYSTORE_PWD`（密码不在仓库，问用户要）。
> 所以「跑一次就能装上去」这一步是**未验证**的，第一次跑若失败请先看脚本第 4 段的
> `java -jar hap-sign-tool.jar sign-app` 那段和 `/tmp/sign-wyf.log`。

| 项 | 实测值 |
|---|---|
| `AppScope/app.json5` bundleName | `com.wyf.legado` |
| `sign/com.wyf.legado.p7b` 里的 `bundle-name` | `com.wyf.legado` ✅ **匹配** |
| 同一目录另两个 p7b | `com.hermes.legado` ❌ **不匹配，别用**（`rebuild-install.sh` 默认用的就是它，签出来装不上） |
| 签名工具 | `/vol2/1000/DevEco/toolchains/v26/command-line-tools/sdk/default/openharmony/toolchains/lib/hap-sign-tool.jar` |
| 华为配套 keystore | `sign/app.p12`，密码走 `WYF_KEYSTORE_PWD`，别名默认 `xiaobai`（可 `WYF_KEY_ALIAS` 覆盖） |
| 自签回落 | `sign/xiaobai.p12`（密码硬编码在脚本里），**仅适合 OpenHarmony 设备**，华为设备报 9568322 |

### 1.3 调试 profile 绑死设备 UDID

`sign/com.wyf.legado.p7b` 里的 `device-ids` 只有一台：

```
C58EFEE518FDEC97442D3D826CFC47F14BE2A234183C7533EB507D7AF254D554
```

**换手机必须重新生成 profile**（`bash /vol2/1000/DevEco/scripts/make-profile-wyf.sh`），
否则报 9568322 / 安装被拒，而错误信息看起来像 HAP 坏了。

### 1.4 真机

```
$ /vol2/1000/DevEco/toolchains/v26/command-line-tools/sdk/default/openharmony/toolchains/hdc list targets
[Empty]
```

**当前没有设备连接**。连接方式（无线调试端口**每次重连都变**，以设备屏幕显示为准）：

```bash
HDC=/vol2/1000/DevEco/toolchains/v26/command-line-tools/sdk/default/openharmony/toolchains/hdc
$HDC tconn <设备IP:端口>      # 例：$HDC tconn 192.168.1.62:41389
$HDC list targets             # 必须非 [Empty]
```

注意 `hdc list targets` 无设备时打印的是**字面量 `[Empty]`** 而不是空输出 ——
只判 `-z` 会误以为连上了，然后在推送阶段报 `Not match target founded`。

若显示 `Unauthorized`：`hdc kill` 后重连，并在设备上点「允许」。

### 1.5 产物现状（**重要，不读这节会报假 bug**）

```
-rw-r--r--  23065888  Dec 10 05:46  entry-default-unsigned.hap          ← 未签名
-rw-r--r--  23192843  Dec  9 22:37  com.wyf.legado-1.0.8-...-signed-explorefilter.hap
-rw-r--r--  23193361  Dec  9 22:31  com.wyf.legado-1.0.8-...-signed-resume.hap
```

- 最近一个**已签名**包是 `22:37` 的，**不含本轮后面 5 个 commit**（P2 五批 + 测试修正）
- `05:46` 那个是**未签名**的，装不上机
- 源码目录最后一次提交是 `05:46:27`，HEAD 是 `05:47:05`，此后只有这次文档提交，工作树干净

**结论：装之前必须先重编重签**（§1.2），否则你验的是旧代码，报的每个「没修好」都是假的。
装后校验：

```bash
$HDC shell "bm dump -n com.wyf.legado | grep -E 'versionName|versionCode|updateTime'"
# 期望 versionName=1.0.8、versionCode=1000008、updateTime 晚于你的构建时间
```

### 1.6 与上一批次文档的关系

`HANDOFF-AUDIO-READER.md` / `-VERIFY.md`（同一天 16:07）里写的
「HEAD `5b8d80e` / 版本 1.0.7 / 产物 `065527`」**已全部作废**，当前是
「HEAD `7166300` / 1.0.8 / 无有效签名包」。那两份文档的**技术结论仍然有效**
（音频 URL 来源、`resourceUrl` 是死字段、播放器状态机设计），只是环境数字别用。
其 V1 环境自检请直接换成本文 §1。

---

## 2. 本轮改了什么（10 个 commit）

审查范围：`git log --since=2026-12-09` 当天新增/改动的约 40 个源文件（+7000 行量级），
分音频/朗读/实况窗、搜索/解析引擎/缓存、UI/路由/VM/DAO 三条线审。

| # | commit | 内容（问题 → 修法） |
|---|---|---|
| 1 | `986eacc` | **P0 搜索串台**：新一轮搜索吸收上一轮延迟结果 → `settle()` 加 `runId` 代际校验、8 个结算点全部传、解析 `await` 后补 `isStale`<br>**P1 书源列表行错位**：改权重后行错位/重复 → `sameRowOrder()` 先判结构再决定行级还是整表<br>**P1 实况窗跨会话互拆**：两个 AVSession 互抢 → `owner`/`epoch` + `destroy(onlyOwner)` |
| 2 | `61df41d` | **P1 错误态下「下一章」被困**：boot 失败时 `prepared` 恒 false，按钮只清提示就 return → `switchChapter(delta, force)`<br>**P1 目录令牌残留**：只写不清 → 加 `playerPendingTarget`/`Ts`、先取后删、一分钟时效、未就绪挂起<br>**P1 并发切章**：连点会跳错 → `switchSeq` 意图号 + `boot` 单飞 + `releasePlayerQuiet()` |
| 3 | `d189428` | **P1 @js 变量遮蔽**：`source`/`book`/`chapter` 作局部变量时方法调用全落到宿主分派 → 先查对象自身有无该方法<br>**P1 缓存无上限 + 失败不重试**：`MAX_ENTRIES` 淘汰、`flush` 失败自排退避重试、`AppPrefs.setBatch` 逐条容错<br>**P1 预取绕过 refreshContent**：缓存里存的是旧内容且永不重取 → 要刷新就不写缓存<br>**占位章自愈提前 return**：跳过替换规则与进度恢复 → `tocRefreshed` 标志代 return |
| 4 | `73b16a1` | **P1 `toggle` 在 idle 硬调 `play`**：reject 被吞、`_playing` 乐观置 true，之后再也不自动播（图标切了没声音）→ `wantPlay` 意图与 `_playing` 引擎状态分离<br>**P1 异步错误吞没**：`doPlay`/`doPause` await + catch 回滚<br>**P1 增量追加绕过过滤**：`passesFilter()` 全量/增量共用 |
| 5 | `633b66a` | **P2** `release/releaseAsync` 幂等；`syncMedia`/`setupMediaSession`/自动下一章补 `.catch`；`onBackPress` 栈底放行；浮动条拖动按屏幕尺寸钳制；`onActionEnd` timeout 存句柄；`SearchPage` 两处 `setTimeout` 存句柄并清理；被主动取消的请求不再误记 FAILED（看 `cancellation.cancelled` 而非 `paused`）；`@js` 并发注释与实现对齐 |
| 6 | `1041106` | **P2** 缓存 `touched` 水位（只判 `memory.has` 会漏「启动早期被删掉的键」，载入把磁盘旧值复活）；`clear()` 复位水位；`refreshTocFromSource` 只在章表**真变了**才清整书缓存；refresh 请求从 VM 级数组改按章 Map；`attach()` 返回令牌、`detach(token)` 核对后才解绑 |
| 7 | `1363d24` | **P2**「源自定义」菜单显隐改 `@State` 驱动（原来靠「开 BottomSheet 时恰好重渲染一次」的隐式依赖）；封面补全加轮次号 + 起始关键字校验；`@js` 求值告警进 `SearchSourceRow.warnCount`，0 结果且有告警时标 FAILED 并说明「可能是书源脚本失效」 |
| 8 | `453d297` | **P2** 未注入 `source/book/chapter` 的属性读取兜底补齐（`if (book.map)` 这类读法原来抛错，与注释承诺相反）；搜索 worker 加批次号（`pause` 后 `resume` 会让旧批醒来继续 take，实际并发翻倍） |
| 9 | `d50a949` | **P2** 浮动条封面自转按前后台门控（`EntryAbility` 发布 `AppStorage.appForeground`，`@StorageProp` + `@Watch`）；`backup()` 加 8MB 总量上限（它是主线程同步 `JSON.stringify`，base64 字体单条几百 KB） |
| 10 | `7166300` | 补 `reader_actions_test` 的 `sourceCustom` 证据项（既有缺口 107/1 → 108/0）；另在 `633b66a` 顺手修了 `search_resource_cleanup_test` 的过时断言（硬写 `new SearchWorkQueue(runnable)`，实参早已是 `normalSources`/`jsSources`） |

---

## 3. 没做的（3 条，有理由，不是漏）

### 3.1 用户可控正则无预算 —— ReDoS

书源规则里的正则是用户串，直接 `new RegExp(...)`，无长度/嵌套量词/耗时检查：

| 位置 | 用途 |
|---|---|
| `rule/xpath/XPath.ets:1209` | `new RegExp(pattern).test(source)` |
| `core/ReplaceRule.ets:119` | 替换规则 `compileRegex()` |
| `utils/DateUtils.ets:268` | 日期 pattern → 正则 |
| `rule/js/interp/JsInterp.ets:2832` | @js 正则字面量 |

一条写坏的规则（如 `(a+)+$`）会让主线程卡死，表现是**「搜索卡住不动、应用无响应」，且日志看不出是哪个源**。

**没做的原因**：纯静态预检会误伤大量合法书源规则（复杂正则在书源里是常态）。
要先定三件事才能动手：正则长度上限、嵌套量词检测规则、单次求值耗时预算（超时后怎么降级）。

### 3.2 解析让出按条数不按耗时

`viewmodel/SearchViewModel.ets:1783`

```ts
if (i > 0 && i % 15 === 0) { await yieldToUi(); }
```

每 15 条让出一次。但单条规则自身可能耗时数秒（@js 同步 HTTP、重正则），
15 条就是几十秒后才让出 —— 期间 UI 冻结，可能撞 THREAD_BLOCK 看门狗。

**改成「每 N 条 或 累计耗时 > 50ms 就让出」**，需要在解释器里埋耗时统计，回归面大，值得单独一轮。

### 3.3 Tabs 与横滑区手势冲突

`pages/MainTabsPage.ets:453` 是 `.scrollable(true)`，全仓 `grep onGestureJudgeBegin` = **0 处**。
分类条 / 分组条滑到边缘后继续拖，手势会传给父 Tabs，切到相邻页。

**没做的原因**：用户明确要求「不管导航栏是否显示都能左右滑」，
而「子 Scroll 到边界后把横滑交给父 Tabs」是 ArkUI 框架行为，硬拦有让横滑区自身失效的风险。
**先在真机上确认是否真的误切页**（验收清单 V9），确认了再定方案。

---

## 4. 刻意不改（看着像问题，实际成立）—— 不要「修」它

| 项 | 为什么不算缺陷 |
|---|---|
| 休眠倒计时每秒写 `@State`（`AudioPlayPage` `sleepRemain`） | 它只被按钮那一个 `Text` 依赖，ArkUI 依赖追踪下只有那个 Text 重建，不是「整页重建」。改成分级粒度反而牺牲 m:ss 显示精度 |
| `preUpdateJs` 每次刷新目录都执行 | 这是**上游语义**（更新目录前执行一次），不是重复执行缺陷。`BookInfoViewModel.tocUrlRefreshed` 守卫防的是重拉详情循环 |
| `AVPlayer.seek/setSpeed/setVolume` 用 `try/catch` 而不用 `.catch` | ArkTS 类型里**只有 `play/pause` 返回 Promise**，这三个是同步 `void`。按「都该 `.catch`」改会编译失败 |
| `AudioFloatOverlay.timer` 只建立不清理 | 进程级单例（`attach` 后活到进程结束），有 `if (timer >= 0) return` 幂等保护。只影响测试/热重载，运行期无害。要补就加个 `detach()` |
| 拼音排序 2 条测试失败（`bookshelf_viewmodel_test`、`book_source_viewmodel_test`） | **既有失败，与本轮无关**：本地 ICU 中文排序差异；本轮未改这两个 VM（`git diff` 为空）。**不要去改松断言** |

---

## 5. 审查时被推翻的结论（避免重犯）

本轮用了 3 个 subagent 并行审 + 自己 grep 交叉验证。**subagent 的结论不能直接采信**，
以下三处经回读代码验证是错的：

1. **「`destroy()` 迟到会把新会话置空」—— 不成立**。`MediaSessionBridge.destroy()` 首行就同步
   `this.session = null`，后续只操作局部变量。真正的交错点是 **`stopKeepAlive`**：
   旧会话的收尾会停掉新会话刚申请的保活（表现「熄屏约 30 秒后音频被冻结」）。
   → 修法用 `owner` + `epoch`，不是「别调 destroy」。
2. **「拦截前先查 `scope.has()`」—— 会引入新 bug**。`JsObjects` 注入的是**只读 JSON 快照**，
   没有函数成员；先查 `scope.has` 会让原本「静默返回空串」变成「报错」。
   → 正确修法：对象**自身**有该方法就走正常求值，否则走宿主分派兜底。
3. **「AVPlayer 五个方法都返回 Promise」—— 错**。只有 `play/pause` 是。照它改编译失败了一次。

**通用教训**：subagent 报的 `file:line` 要逐条回读确认。本轮另有 2 处行号对但结论过时。

---

## 6. 本轮踩到的坑（写给下一个 agent）

| 坑 | 现象 | 处置 |
|---|---|---|
| `git commit -m` 里带反引号 | bash 报 `syntax error near unexpected token '('`，message 被截断但 commit 成功 | 写 `.git/COMMIT_EDITMSG_xxx` 再 `git commit -F` |
| Python 脚本多段替换中途 `assert` 失败 | 前面的替换在内存里成功、文件**未写入**（写盘在最后一行）；若先改了下游文件就会半途不一致 | 每段单独 assert，或先全部 assert 再统一写。本轮 `AudioSession.ets` 因此漏过一次，靠编译错误才发现 |
| 并行跑全量测试 | `bookinfo_viewmodel_test` 报 379/2，单独跑 381/0 —— **测试间污染** | 交接基线用串行（本机串行约 10+ 分钟） |
| 测试汇总行格式不一 | 「N 通过 / 0 失败」「通过 86 / 失败 0」「264 条通过 / 0 条失败」「通过 16/16」四种并存 | 用 `project-handoff-documentation/scripts/fail-closed-test-baseline.js` 取数，不要手写循环 |

---

## 7. 基线实测值

**取数时间**：2026-12-09 夜 · **HEAD `7166300`** · 串行、fail-closed 取数

```
文件数: 167  断言: 9324 通过 / 3 失败
结论: 3 个文件未通过
  · book_source_viewmodel_test.js  EXIT1
  · bookshelf_viewmodel_test.js  EXIT1
  · real_source_api_coverage_test.js  UNPARSED
```

取数命令（**不要手写 `for f in *_test.js` 循环**，本工程的汇总行有四种格式并存，
手写循环会把「看不懂输出」判成通过，交出一份虚高的全绿基线）：

```bash
cd /vol3/1000/hermes/legado-harmony
node /home/admin/.hermes/skills/project-handoff-documentation/scripts/fail-closed-test-baseline.js \
  --dir=test --pattern=_test.js --timeout=120000
```

串行一轮约 11~12 分钟，**不要并行**：实测 4 进程并发时 `bookinfo_viewmodel_test`
报 379 通过 / 2 失败，单独跑是 **381 通过 / 0 失败** —— 测试间污染。

### 3 个「未通过」的真实性质（**都不是本批引入的回归**）

| 文件 | 状态 | 性质 |
|---|---|---|
| `book_source_viewmodel_test.js` | EXIT1 | **既有失败**：1 条「名称按拼音序」断言，本地 ICU 中文排序差异。本批未改 `BookSourceViewModel`（`git diff` 为空） |
| `bookshelf_viewmodel_test.js` | EXIT1 | **既有失败**：同类拼音序（「作者升序（拼音）」）。本批未改 `BookshelfViewModel` |
| `real_source_api_coverage_test.js` | UNPARSED | **不是失败，是缺前置数据**：需先有 `.workbuddy/tmp/sources.json`（从真机 sqlite 导出的全部启用书源）。文件不存在时它打印「跳过」并以非 0 退出 |

**不要为了让基线变绿去改松这两条拼音断言的期望值。** 它们是环境差异，
在中文 locale 正确的机器上应该自己通过；改松了就再也发现不了真的排序回归。

### 旧基线已作废

`HANDOFF-INDEX.md` §0 里 12-03 块写的「**107 文件 / 6937 通过 / 3 失败**」是当时 Windows 机器的数，
**已作废**（本批新增了若干测试文件，且部分旧断言已更新）。以本节为准。

### 给真机 agent 的顺手机会

`real_source_api_coverage_test.js` 缺的那份数据，正好是接手人在连上真机后**几分钟就能拿到**的
——见验收清单 **V16**。它验的是「4083 个真实书源里用到的 `java.*` / `cookie.*` / `cache.*` /
`source.*` / `book.*` 接口，还有没有没实现的」，这是本项目最有价值的一条自动化验证。

---

## 8. 交出去之前自检

- [x] 环境命令都在本机实跑过（构建输出、`hdc list targets`、p7b `bundle-name` 都是实测）
- [x] 产物时间与源码最后改动时间真比过一次（§1.5），并给出装后校验命令
- [x] 零设备证据写在速览表里（§0），不是脚注
- [x] 刻意不做的 5 条保留（§4）
- [x] 未做 3 条带理由与「要先定什么」（§3）
- [x] 状态文档开头指向验收清单
- [x] 已提交并推送（`origin/master` = 本地 HEAD，三路核对一致）
