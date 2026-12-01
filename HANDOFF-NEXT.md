# 交接文档：从这里接手 legado-harmony

>
> ## 🗄 历史存档 —— 不是当前状态
>
> 本文是2026-11-30 的逐页对齐进度，其中「测试文件数（64）」「HEAD（cdd6d6f）」「包名（com.hermes.legado）」
> **均与现状不符**（现状：85 个测试文件 / `2c8d4d4` / `com.wyf.legado`）。
>
> **判断当前状态只看 [`HANDOFF-INDEX.md`](HANDOFF-INDEX.md)；上手验收只看 [`HANDOFF-VERIFY.md`](HANDOFF-VERIFY.md)。**
> 本文保留是因为任务定义、设计决策与踩坑经验仍有参考价值 —— 但任何**路径、命令、计数**都要重新核实。

> 写于 2026-11-30 15:00。本文是**独立自包含**的，不需要读完全部 `HANDOFF.md`（580 行）也能开工。
> 需要历史细节时再回查 `HANDOFF.md` §11–§19。

---

## 0. 30 秒速览

| 项目 | 路径 |
|---|---|
| 工程根 | `D:\HarmonyOS\Workspace\legado-harmony` |
| 上游参考（Kotlin，语义对照用） | `D:\HarmonyOS\Workspace\legado-harmony\.reference\legado-with-MD3`（稀疏检出，用 `git show HEAD:<path>` 读） |
| 主交接文档（历史） | `HANDOFF.md` |
| 本文 | `HANDOFF-NEXT.md` |
| **最新接手入口** | **`HANDOFF-PAGES.md`（2026-11-30 晚：74 页逐页核对 + 下一步优先级计划，P1-9~P2-12 完成记录仍在本文 §13.5）** |

**当前状态一句话**：P1-9 / P2-10 / P2-11 / P2-12 已全部完成（构建 + 本地测试通过，未提交、真机离线）；
74 页逐页核对已完成，结果与下一步计划见 **`HANDOFF-PAGES.md`**。

**接手第一件事**：读 `HANDOFF-PAGES.md` §0 与 §6 → 先 commit 当前 35 文件改动 →
修 P0 三件小事（pendingOpenBookUrl 死链、AboutPage 主页 URL）→ 设备在线后按 P1 验收上轮四项。

**绝对不要做的事**：不要因为「代码写完了」就认为功能可用。新增的一键导入类型只在构建/单测层通过；
布局类（漫画裁边/双页、段评气泡、性能浮层）虽已真机验过，但修改通用组件后必须重新上机。

---

## 1. 唯一阻塞项：真机离线

截至本文写作时：

```bash
HDC="/d/HarmonyOS/command-line-tools/sdk/default/openharmony/toolchains/hdc.exe"
"$HDC" list targets        # → [Empty]
"$HDC" kill && sleep 2 && "$HDC" list targets   # 仍 [Empty]
```

用户口头说「连好了」，但 hdc 侧始终看不到设备。**排查顺序**：

1. 手机上「开发者选项 → USB 调试」是否开启，插线后是否弹「允许调试」授权框（未授权会显示 `Unauthorized`）。
2. 换数据线/换 USB 口（充电线无数据能力很常见）。
3. `"$HDC" kill` 后重插；仍不行则 `"$HDC" tconn <ip>:<port>` 走无线（需设备与 PC 同网段）。
4. 以上都失败 → 明确告知用户「设备未连接」，不要反复空试。

---

## 2. 交付物（已就绪，可直接装）

| 文件 | 大小 | 时间 | 说明 |
|---|---|---|---|
| `entry/build/default/outputs/default/entry-default-signed.hap` | 17,239,559 | 11-30 12:42 | **装这个** |
| `entry/build/default/outputs/default/entry-default-unsigned.hap` | 17,095,747 | 11-30 12:37 | 签名源 |

装机：

```powershell
$HDC = "D:\HarmonyOS\command-line-tools\sdk\default\openharmony\toolchains\hdc.exe"
& $HDC list targets
& $HDC -t <设备序列号> install -r "D:\HarmonyOS\Workspace\legado-harmony\entry\build\default\outputs\default\entry-default-signed.hap"
```

> 装完**先核对版本**，别把旧包现象当 bug（HANDOFF §18.1 踩过）：
> ```powershell
> & $HDC -t <序列号> shell bm dump -n com.hermes.legado | Select-String "updateTime"
> ```
> updateTime 应晚于 11-30 12:42。

---

## 3. 环境事实速查（照抄可跑）

### 3.1 构建（只认这套）

```powershell
$env:DEVECO_SDK_HOME = "D:\HarmonyOS\DevEcoStudio\sdk"
$env:OHOS_HOME = "D:\HarmonyOS\DevEcoStudio"
$env:HOS_SDK_HOME = "D:\HarmonyOS\DevEcoStudio\sdk\default"
$env:PATH = "D:\HarmonyOS\DevEcoStudio\tools\hvigor\bin;D:\HarmonyOS\command-line-tools\ohpm\bin;" + $env:PATH
Set-Location "D:\HarmonyOS\Workspace\legado-harmony"
& "D:\HarmonyOS\DevEcoStudio\tools\hvigor\bin\hvigorw.bat" assembleHap --mode module -p product=default -p buildMode=debug --no-daemon
```

- **必须用 DevEco 自带 SDK 26**（`D:\HarmonyOS\DevEcoStudio\sdk`）。
  `D:\HarmonyOS\command-line-tools` 是 API 22，构建 API 26 项目会报 `00306042`，别用。
- 判据是输出 `BUILD SUCCESSFUL`，**不是** `.compiler/check.js`（见 §6.2）。
- 构建配置当前是**未签名模式**（`build-profile.json5` 已移除 `signingConfigs`）。
  所以 `assembleHap` 只产出 `-unsigned.hap`，签名必须**构建后手动做**（§3.2）。
  这是故意的：hvigor 的 `SignHap` 任务会因 material 加密 IV 校验失败而卡住整个构建。

### 3.2 签名（不需要华为账号，已验证可行）

签名材料在 `signing/`（已 gitignore，不会进 commit）：

| 文件 | 作用 |
|---|---|
| `signing/rebuilt.p12` | 我重建的 keystore，别名 `xiaobai`，密码 `LegadoHarmonyDebugSigning202611309`（34 位） |
| `signing/xiaobai-debug.cer` | **完整证书链**（3 级），必须用这个 |
| `signing/devleaf.cer` | 单叶子证书，**不能用**（会报 `11013004 Profile cert must a cert chain`） |
| `signing/com_hermes_legado.p7b` | profile，绑定 `com.hermes.legado`，debug 类型 |

```bash
cd "D:/HarmonyOS/Workspace/legado-harmony"
JAVA="/d/HarmonyOS/jdk-17.0.2/bin/java.exe"
TOOL="/d/HarmonyOS/DevEcoStudio/sdk/default/openharmony/toolchains/lib/hap-sign-tool.jar"
P="LegadoHarmonyDebugSigning202611309"
HAP="entry/build/default/outputs/default"
"$JAVA" -jar "$TOOL" sign-app -mode localSign \
  -keyAlias xiaobai -keyPwd "$P" \
  -appCertFile "signing/xiaobai-debug.cer" \
  -profileFile "signing/com_hermes_legado.p7b" \
  -inFile "$HAP/entry-default-unsigned.hap" \
  -signAlg SHA256withECDSA \
  -keystoreFile "signing/rebuilt.p12" -keystorePwd "$P" \
  -outFile "$HAP/entry-default-signed.hap" \
  -compatibleVersion 26 -signCode 1 -profileSigned 1
```

**签名材料来源**（材料丢了才需要重做）：项目根目录 `com_hermes_legado.zip`。
里面原 `xiaobai.p12` 密码未知，但 `key.pem` 是**明文私钥**，`xiaobai-debug.cer` 是 PEM 证书链。
重建 p12 的关键约束：**密码必须 ≥32 字符且长度为偶数**（hvigor 的密码规则）。
重建命令：

```bash
cd signing
openssl pkcs12 -export -inkey key.pem -in devleaf.pem \
  -certfile xiaobai-debug.cer -name xiaobai \
  -out rebuilt.p12 -passout pass:<≥32位偶数长度密码>
```

（`devleaf.pem` 是从证书链里 awk 抽出的第 3 个证书，与 `key.pem` 公钥一致，已验过。）

### 3.3 hdc 操作注意

- **Git Bash 会转义 `file recv` 路径导致拉取失败**，涉及文件传输一律用 PowerShell 调 `hdc.exe`。
- `uitest uiInput click/swipe/longClick` 在 **USB 下可用**；坐标用 `uitest dumpLayout` 的布局坐标（1260×2844），
  不要用截图缩放后的坐标（HANDOFF §18.4）。
- 收尾必做：`& $HDC -t <序列号> shell aa force-stop com.hermes.legado`

### 3.4 本地测试

```bash
cd "D:/HarmonyOS/Workspace/legado-harmony"
ok=0; bad=""
for f in test/*_test.js; do
  if node "$f" >/dev/null 2>&1; then ok=$((ok+1)); else bad="$bad $(basename $f)"; fi
done
echo "测试：$ok 通过 / 失败项:$bad"
```

**当前基线：60 / 63**（新增 `test/rule_batch_test.js` 14 项断言）。3 个失败**不是回归**，是 Windows 环境差异：

| 失败项 | 原因 |
|---|---|
| `book_source_viewmodel_test.js` | Windows Node 的 ICU **不含中文拼音数据**，`localeCompare` 按 Unicode 码点排，与 Linux/真机拼音序不同 |
| `bookshelf_viewmodel_test.js` | 同上 |
| `font_anti_crawler_test.js` | 测试引用 Linux 字体路径 `/usr/share/fonts/...`，Windows 不存在 |

已修复的：55 个测试文件硬编码 `/vol3/1000/hermes/legado-harmony`（107 处）→ 改为
`const __ROOT = require("path").join(__dirname, "..")` 动态解析。**若新增测试文件，请沿用 `__ROOT`，
不要写绝对路径。**

---

## 4. 待验收清单（第一优先）

验收总纪律：**先看现象，再判 bug**。布局类开关务必截图对比开/关两态。

### 4.1 A 组：本轮 26 项新增（全部未上机）

设置入口：我的 → 设置。**每项都要「改设置 → 返回 → 重进目标页面」**，因为部分消费方在页面 onAppear 读取。

#### A1 网络安全（2）

| 键 | 怎么验 | 期望 | 失败先看 |
|---|---|---|---|
| `setting.private.blockPrivateNet` | 开开关；把任一书源 URL 改成 `http://192.168.1.1/` 或 `http://127.0.0.1:8080/`，搜索 | 报「禁止访问局域网」类错误，请求根本没发出 | `net/HttpClient.ets` `validateUrl`、`utils/SyncHttp.ets`、`comic/MangaLoader.ets` |
| `setting.private.stripReferer` | 开开关；用一个会回显请求头的源（如 httpbin.org/headers 类）或看源站日志 | 请求头里没有 `Referer` | `HttpClient.buildHeaders`、`rule/engine/AnalyzeUrl.ets` `applyDefaultHeaders` |

> 这两项都在 4 个出站点做了拦截，只改 HttpClient 会被 AnalyzeUrl 的自动 Referer 兜底重新加回来——已一并处理。

#### A2 下载（3）

前置：有可下载的书 + 网络。

| 键 | 怎么验 | 期望 |
|---|---|---|
| `setting.download.threadCount` | 分别设 1 和 8，下载整本 30+ 章的书，比总耗时与 hilog 并发 | 8 明显更快；设 1 时几乎串行 |
| `setting.download.retry` | 设 0 与 3；弱网（开飞行模式再关、或限速）下下载 | 0 时一次失败即报错；3 时能自动恢复部分失败章 |
| `setting.download.wifiOnly` | 关 WiFi 走流量，点「下载全本」 | 被拦截并提示仅 Wi-Fi；开 WiFi 后正常下载 |

代码：`service/BookDownloader.ets`（构造读设置 + `SettingsBridge.onAny` 即时更新；`start` 入口 wifi 闸门；
`run` 里并发钳制）。`startResume` 复用 `start`，所以 wifi 闸门同样生效。

#### A3 实验室（6）

| 键 | 怎么验 | 期望 |
|---|---|---|
| `lab.enableJsEngine` | 关掉；用带 `@js` 规则的书源搜索/详情 | 返回空或报规则错，**不崩**；重开恢复 |
| `lab.strictRuleCheck` | 打开；导入一份故意写错 XPath 的书源 JSON | 被拒绝，提示具体规则名；关闭同文件可导入 |
| `lab.xpathCache` | 关掉；长列表（几百条搜索结果）滚动 | 功能正常，主观上略慢；无崩溃 |
| `lab.parallelParse` | 开/关各下载一本书 | 关闭时并发被钳到 1（串行），内存占用更低 |
| `lab.verboseLog` | 打开，操作几下；`hdc file recv` 拉 `filesDir/logs/app.log` | 文件有内容、含时间戳与级别；512KB 轮转 3 份 |
| `lab.showPerfOverlay` | 打开；进阅读页 | 右上角出现帧率/耗时浮层；关掉消失 |

> `verboseLog` 的日志目录 = 应用 `filesDir/logs/app.log`。定位方式（沙箱路径随设备/用户不同，别硬编码）：
> ```powershell
> & $HDC -t <序列号> shell "find /data/app -name app.log 2>/dev/null"
> ```
> 找到后 `hdc file recv` 拉出来看。代码位置：`service/AppLogger.ets`（`FileUtils.filesDir() + '/logs'`）。

#### A4 封面 / 缓存（3）

| 键 | 怎么验 | 期望 |
|---|---|---|
| `cover.cacheRemote` | 关掉 → 清应用缓存 → 开飞行模式 → 进书架 | 封面不显示（走网络失败）；打开开关并联网后封面落盘，再飞行模式仍显示 |
| `cover.quality` | low / medium / high 切换，看同一本书封面 | 加载量与清晰度有可见差异（通过 `Accept` 头表达，书源 CDN 不一定配合，见 §5.2 边界） |
| `other.cacheDirName` | 改成 `cache2`，**重启应用** | 缓存写到新目录；改回 `cache` 恢复（默认值不改系统路径，无迁移风险） |

#### A5 翻译（6）— 依赖网络，风险较高

前置：一本外文书（英/日）+ 可联网。

| 键 | 怎么验 | 期望 |
|---|---|---|
| `translate.targetLang` | 设 `ja`；打开英文书 → 翻译 | 目标语言是日语；设 `zh` 时为中文 |
| `translate.autoTranslate` | 打开；进入外文书 | 自动产出译文（不自动弹面板），点翻译按钮直接见译文 |
| `translate.keepOriginal` | 打开；看译文面板 | 译文下方有原文对照；关掉只剩译文 |
| `translate.mergeParagraph` | 开/关对比 | 开启时被换行切断的句子合并后翻译，语句更通顺 |
| `translate.endpoint` | 填自定义地址 | 请求打到自定义地址；留空用内置有道接口 |
| `translate.apiKey` | 配合自定义 endpoint | 作为 `key` 查询参数附加到自定义地址 |

> 内置有道接口可能因网络/风控失败。**验收重点是 UI 链路不崩、降级合理**，不是译文质量。

#### A6 漫画（3）— 布局类，风险最高

前置：一本漫画书（图片章节）。

| 键 | 怎么验 | 期望 | 备注 |
|---|---|---|---|
| `manga.rightToLeft` | 开/关 | 图片**水平镜像** | 当前是竖向条漫滚动，不是左右翻页，所以用镜像表达「从右到左」（见 §5.2） |
| `manga.cropBorders` | 开/关，看有白边的扫描页 | 四周白边被裁掉，画面放大 | 固定裁 2% + 放大 4%，**不是智能白边检测**（见 §5.2） |
| `manga.doublePageLandscape` | 横屏 rotate 后看 | 两页并排（`List.lanes(2)`）；竖屏单列 | 横屏检测靠 `windowSizeChange` 监听 |

#### A7 私密 / 段评（3）

| 键 | 怎么验 | 期望 | 备注 |
|---|---|---|---|
| `private.hideRecent` | 打开；回首页 | 最近阅读卡片消失，不留空白 | 与首页卡片显隐管理叠加生效 |
| `bubble.package` | 填 `bubblePackages/<目录名>` | 气泡样式按该目录 `style.json` 变化；留空用内置 | **需要书源支持 `ruleReview`**（见下） |
| `bubble.forceSoftware` | 开/关 | 气泡渲染路径切换（残影时打开） | 同上 |

> **段评气泡的重要前提**：本工程此前**没有段评数据链路**。本轮新建了 `ParagraphBubbleService`：
> 书源配置了 `ruleReview.reviewUrl` 时按段抓评论数，阅读页 `paragraphView` 在段尾渲染计数气泡。
> **如果测试用的书源没有段评规则，气泡永远不会出现——这是设计依赖，不是 bug。**
> 验收此项前，先确认手里有支持段评的书源；没有就明确记录「无法验证，缺前置数据源」。
>
> 另注：为避免一章发几十个请求，抓取**只覆盖前 12 个段落**（`fetchReviewCounts` 的 `maxSegments=12`），
> 且跳过长度 <10 的段落（标题/短句）。长章节后半部没气泡是预期行为。

### 4.2 B 组：§12 遗留 10 项（可能上轮已验，需复核）

| # | 改动 | 验证点 |
|---|---|---|
| 1 | `setWindowKeepScreenOn` | 阅读页不熄屏；**退出阅读页要恢复自动熄屏** |
| 2 | `PhotoViewPicker` 选背景图 | 选图成功、复制到 `filesDir/reader_bg/`、重启后仍在 |
| 3 | `DocumentViewPicker` 导出 | 书签导出 JSON/MD、替换规则导出 JSON 内容正确 |
| 4 | `ImageInterpolation` 画质档位 | low/medium/high 有可见差异 |
| 5 | 底部导航隐藏 | 不留空白条、透明度 <15% 时点不到 |
| 6 | 紧凑列表 `dense` | 行高变紧但热区仍够 44vp |
| 7 | 书名掩码 | 变 ●●●（长度保留）；长按显示真名 |
| 8 | 阅读时长 | 书架「32% · 3 小时 20 分」；同名不同书合并是已知限制 |
| 9 | 分组三件套 | 私密/下拉刷新/本组排序，重进仍在 |
| 10 | 两个整页新建 | 阅读概览页、单本阅读配置页能进不崩（**上一轮修过「缺少书籍参数」bug，重点复验**） |

---

## 5. 代码地图

### 5.1 新增 7 个模块（全部 `??` 未跟踪，提交时记得 add）

| 文件 | 职责 | 关键 API |
|---|---|---|
| `entry/src/main/ets/utils/SettingsBridge.ets` | 设置发布/订阅 + 同步读；统一键常量 | `bool(key,def)` / `text(key,def)` / `notify(key,value)` / `on(key,cb)` / `onAny(cb)`；`KEY_*` 常量（27 个键全在这里） |
| `entry/src/main/ets/service/AppLogger.ets` | 分级日志落盘 + 轮转 | `initAppLogger()` / `v/d/i/w/e(tag,msg)` / `logDir()` |
| `entry/src/main/ets/utils/NetworkStatus.ets` | WiFi 判定 | `isWifi()` / `canAutoDownload()`（`getDefaultNetSync` + `BEARER_WIFI`） |
| `entry/src/main/ets/rule/engine/RuleValidator.ets` | 书源规则语法校验 | `validateBookSourceRules(source)` / `validateRule(rule, field)` |
| `entry/src/main/ets/translate/TranslationSettings.ets` | 翻译 6 项统一读取（静态方法） | `endpoint()` / `apiKey()` / `targetLang()` / `autoTranslate()` / `keepOriginal()` / `mergeParagraph()` |
| `entry/src/main/ets/service/ParagraphBubbleService.ets` | 段评计数抓取 + 样式包 + 缓存 | `hasReviewRule` / `fetchReviewCounts` / `bubbleStyle` / `cachedReviewCount` / `forceSoftwareBubble` / `setReviewCount` / `clearAllReviews` |
| `entry/src/main/ets/components/PerfOverlay.ets` | 性能浮层 | 组件，`ReaderPage` 挂载 |

### 5.2 改动点（76 个文件，按域）

| 域 | 文件 | 改了什么 |
|---|---|---|
| 设置 | `settings/SettingsPageDefs.ets` | **27 处 `.todo()` → 0** |
| 设置 | `ui/SettingsListShell.ets` | 写值后 `SettingsBridge.notify`（原来只有崩溃开关一个硬编码分支） |
| 设置 | `utils/PrefsSettingsStore.ets` | 加 `readBool/readText/setCached` 同步接口 |
| 启动 | `entryability/EntryAbility.ets` | 启动 AppLogger、应用 `cacheDirName` |
| 网络 | `net/HttpClient.ets` | `validateUrl` 认全局私网开关；`buildHeaders` 剥离 Referer |
| 网络 | `rule/engine/AnalyzeUrl.ets` | 默认 Referer 兜底也服从 stripReferer |
| 网络 | `utils/SyncHttp.ets` | 书源 `@js` 直连点同样拦截 |
| 网络 | `comic/MangaLoader.ets` | 漫画图片直连点同样拦截 |
| 解析 | `rule/xpath/XPath.ets` | `compile` 支持关闭缓存 |
| 解析 | `rule/js/JsEvaluatorAdapter.ets` | 关闭 JS 引擎时 `evalJs/evalJsStructured` 返回空 |
| 解析 | `data/repository/BookSourceRepository.ets` | `addSource` 导入前严格校验 |
| 下载 | `service/BookDownloader.ets` | 读 threadCount/retry、即时更新、wifi 闸门、并发钳制 |
| 封面 | `viewmodel/BookInfoViewModel.ets` | `downloadCover` 服从 cacheRemote；`fetchBytes` 按档位设 Accept |
| 文件 | `utils/FileUtils.ets` | `setCacheDirName` 可配置缓存根 |
| 翻译 | `pages/ReaderPage.ets` | targetLang/endpoint/apiKey/autoTranslate/keepOriginal/mergeParagraph 接线 |
| 翻译 | `translate/TranslateEngine.ets` | `YoudaoTranslateEngine` 支持自定义 endpoint + apiKey |
| 漫画 | `pages/MangaReaderPage.ets` | rightToLeft 镜像 / cropBorders 裁剪 / doublePageLandscape lanes(2) / 横屏监听 |
| 首页 | `pages/HomePage.ets` | hideRecent 叠加显隐 |
| 测试 | `test/*.js`（55 个） | `/vol3` 硬编码 → `__ROOT` |

### 5.3 实现边界（**诚实标注，不要当 bug 修**）

这几项是「真实生效但语义简化」，接手者必须知道：

1. **`manga.rightToLeft`** = 图片水平镜像。当前阅读器是**竖向条漫滚动**，没有左右翻页场景，
   所以无法用「翻页方向」表达 RTL；镜像对日漫跨页有意义，但不是上游那种翻页方向控制。
   若将来做横向翻页模式，应改成控制翻页方向并去掉镜像。
2. **`manga.cropBorders`** = 固定裁 2% + 放大 4%，**不是智能白边检测**（没有读像素）。
   对明显白边的扫描页有效，对无白边页会轻微裁切内容。
3. **`lab.parallelParse`** = 控制 `BookDownloader.run` 的并发钳制（关闭时并发=1）。
   不是「多章解析并行」的独立调度器——本工程阅读是单章顺序加载，没有并行解析多章的场景。
4. **`cover.quality`** = 通过 `Accept` 头表达格式/质量偏好，**不改 URL**。
   书源 CDN 不识别 Accept 时无效果；这是为避免破坏 URL 签名做的保守选择。
5. **`bubble.*`** = 依赖书源 `ruleReview`。无段评规则的书源永远无气泡（见 §4.1 A7）。
6. **`translate.apiKey`** = 作为 `key` 查询参数附加到**自定义 endpoint**。
   内置有道接口不用它（有道用自己的签名参数）。

---

## 6. 已知问题（不要重复踩）

### 6.1 设备包版本陷阱

装完先看 `bm dump ... updateTime`。上一轮就出现过「隐藏书名没生效」「书架不显示时长」，
实际是设备还跑着 09:12 的旧包，而新 commit 是 10:40 的。**先验版本，再判 bug。**

### 6.2 `.compiler/check.js` 全量检查不可信

全量跑会报 **8300+ 假错**，根因是 `preprocess` 对 ArkUI 声明式语法（`build()` / `@Builder` 尾随闭包）
清空不彻底。**以 hvigor `BUILD SUCCESSFUL` 为唯一权威。**
单文件检查（`node check.js <file>`）对**不含 UI 的文件**是准的，可以用来快速查 API 类型——
本轮就是靠它抓到 `NetBearType.NET_WIFI` 应该是 `BEARER_WIFI`。

### 6.3 编译期抓到的 6 个真错误（已修，供参考）

| 错误 | 位置 | 修法 |
|---|---|---|
| `any/unknown` 不允许 | `ParagraphBubbleService` | `getElements` 返回 `ESObject[]`，加显式类型 |
| 字段 `enabled` 与 `CustomComponent` 基类冲突 | `PerfOverlay` | 改名 `overlayOn` |
| `sourceRepo` 不存在 | `ReaderPage` | 改用 `DbProvider.awaitStore()` + `BookSourceRepository` |
| `clip` 不接受对象字面量 | `MangaReaderPage` | 改 `clip(boolean)` + `scale` 放大 |
| `BookSource` 不接受 `null` | `ParagraphBubbleService` | 参数改 `BookSource \| null` 并在体内收窄 |

### 6.4 签名三连坑（都已在 §3.2 解决）

1. 原 `xiaobai.p12` 密码未知 → 用明文 `key.pem` 重建；
2. hvigor 密码规则：**≥32 字符且偶数长度**（32 位报错，34 位通过）；
3. `appCertFile` 必须**完整证书链**，单叶子证书报 `11013004`。

---

## 7. 交接纪律（用户明确要求过）

1. **不要报喜不报忧**。提交信息必须写「未实现/未验证」清单。
2. **不要编造验证结论**。本地 Node 打桩通过 ≠ 真机正确；ArkWeb / 系统库 / 网络 / 布局的结论必须真机实测。
3. **布局类改动必须截图对比开/关两态**（漫画 3 项、性能浮层、段评气泡、隐藏最近阅读）。
4. **每轮记录 `.todo()` 计数**作为诚实度指标，只应因真实现下降。
5. **真机收尾必做** `aa force-stop com.hermes.legado`。
6. 用户偏好：**中文回复**、**不要中途停下等确认**（除非真的缺前置条件，如设备、书源、账号）。

---

## 8. 建议接手顺序

1. **连设备**（§1）→ 装签名包（§2）→ 核 updateTime（§6.1）。
2. **先验 A6 漫画 3 项 + A3 的性能浮层 + A7 隐藏最近阅读**（视觉最直观，最快暴露「接线没生效」）。
3. 再验 A1 网络 2 项、A2 下载 3 项、A3 其余、A4 封面缓存。
4. **A5 翻译**单独安排（要网络 + 外文书，且内置接口可能不稳定）。
5. **A7 段评气泡**先确认有支持段评的书源，没有就如实记录无法验证。
6. 最后复核 B 组 §12 十项，重点第 10 项「单本阅读配置页」（上轮修过 bug）。
7. 全部验完 → 更新 `HANDOFF.md` 追加 §20（验收结果），并提交 commit（含「未验证项」清单）。

---

## 9. 真机验收结果（2026-11-30 15:55，接手时先看这节）

设备 `4DT0224C18033421` 已在线。装的是本轮重新编译+手签的包，
`bm dump updateTime = 1796025219657`（2026-11-30 15:53:39），已排除旧包陷阱。

### 9.1 通过项（真机实证）

| 项 | 结论 |
|---|---|
| 装机 | `install -r` 成功；启动正常、多页面可达、无白屏/崩溃 |
| A3 `lab.showPerfOverlay` | **开**：阅读页右上角出现深色浮层 `FPS≈60 刷新率 120 / 运行 Ns`；**关**：重进阅读页消失。开/关两态均截图 |
| A3 `lab.verboseLog` | 开 → 应用数据目录出现 `files/logs/app.log`（158 B，15:35）；关 → 不再新增。日志内容格式未直接读取（文件管理器无文本预览） |
| A7 `private.hideRecent` | 开并**冷启动**后首页「最近阅读」卡片消失、不留空白；仅切 tab 时 HomePage 实例复用不会刷新（小缺陷，未改） |
| B7 书名掩码 | 书架书名变 `●●●`；长按菜单仍显示真名 |
| B8 阅读时长 | 书架**列表视图**显示 `15分钟7秒` / `2分钟41秒`；网格视图不显示、也不显示百分比（与本文 §4.2 描述有出入） |
| B10 单本阅读配置页 | 书籍详情→更多→「阅读设置…」正确带书名进入完整配置页，无「缺少书籍参数」——上轮 bug 已真机复验修复 |
| 设置子页 | 封面/下载/翻译/漫画/气泡/其它/隐私/实验室各页 UI 与默认值齐全，值可读写（仅验证配置层） |
| 本地基线 | hvigor `BUILD SUCCESSFUL`；测试 59/62（3 项为 Windows ICU/字体路径差异）；`.todo()`=0 |

### 9.2 本次修复的真 bug

`PerfOverlay` 原先是 `ReaderPage` 外层 `Stack` 的**第一个**子项，被后续不透明正文层/底栏盖住：
`dumpLayout` 能看到 `FPS≈60` 文字，但**截图完全不可见**。已改为放在 `Stack` 最后，
并用 `Row + FlexAlign.End` 顶到右上角（`ReaderPage.ets`）。重建签名装机后两态复验通过。
教训：布局类功能必须截图，不能只看 dumpLayout。

### 9.3 未验证项（缺前置，不报喜）

- A6 漫画 3 项：漫画书架为空，**没有漫画书**，无法做镜像/裁边/横屏双页视觉对比。
- A7 段评气泡 2 项：手里没有配置 `ruleReview` 的书源，气泡不会出现（设计依赖，非 bug）。
- A5 翻译 6 项：无外文书，内置有道接口受网络影响；只验了设置页 UI 与取值。
- A1 网络 2 项 / A2 下载 3 项：未构造私网 URL 书源、弱网/流量环境，拦截与下载调度只做到配置层，未真机打请求验证。
- A3 其余 4 项（JS 引擎/严格校验/XPath 缓存/并发解析）：缺 `@js` 书源与错误规则样本，未验功能效果。
- A4 `cover.quality` / `cacheDirName`：需 CDN 配合与重启后文件核对，未做。
- B 组其余：选背景图、导出文件、画质档位、底栏透明度命中、dense 热区、分组三件套未逐项操作。

### 9.4 收尾状态

所有验收中改动过的设置**已恢复原值**：隐私 2 项 OFF、详细日志 OFF、性能浮层 OFF、
书架布局回网格。真机已 `aa force-stop com.hermes.legado`。

### 10. 发现页书源无法点击 —— 真机 bug 修复（16:09–16:35）

用户报「发现页书源无法点击」。真机定位到 `DiscoveryPage.ets` 三处问题（提交 `3575666` 引入）：
1. **书源卡片点击无反应（核心）**：`onClick` 其实**正常触发**（加临时 Toast 实测弹出「卡片点击已触发」，
   证明不是手势吞点击），根因是 `ForEach(this.vm.rows, ..., row.url)` 的 key 只取 `url`——
   `toggleExpand()` 重建 rows 后 key 不变，ArkUI 不重新渲染卡片，`expanded` 变化不体现。
   修复：key 改为 `` `${row.url}#${row.expanded ? 1 : 0}` ``。
2. 顶部搜索/刷新按钮失效：`Stack(){HIcon}` + `.animation()` 包装在 API 26 真机上 `onClick` 不触发
   （同页纯 `Text.onClick` 的分组条/`⇄` 按钮正常）。修复：去掉 Stack/animation，HIcon 直接挂 onClick。
3. 长按手势 `LongPressGesture()` 无参在 API 26 不触发 onAction，改为 `{ repeat:false, duration:450 }`
   （对齐 BookshelfPage/BookSourcePage）。长按菜单本身真机未逐项验收（次要，记录下来不报喜）。

**真机复验通过**（包 updateTime 1796027392065）：点书源卡片箭头 `›`→`⏷`、出现「该源没有配置发现分类」/
分类 chips；点 chip 正确跳发现结果页（标题+副标题+分类栏齐全，正文报 2300007 是书源服务器不可达，非 bug）；
搜索框「筛选发现源」正常弹出；卡片展开不影响其它项。hvigor BUILD SUCCESSFUL。

教训（补 §9.2）：**onClick 触发 ≠ UI 更新**。ForEach 的 key 必须包含所有影响渲染的字段，
否则 @Observed 里字段变了也不会重绘；排查时先用 Toast 区分「回调没触发」还是「状态没刷新」。

### 11. 订阅源「像网页一样打开」对齐上游（16:35–16:50）

用户报：订阅页现有的源在原项目可以像网页一样打开，本版本不行。
真机确认：点「阅读APP源 - AOAOSTAR」进「订阅文章 共 0 条 正在读取…」卡住。
查库 `rssSources`：`singleUrl=1`、`sortUrl='首页::https://legado.aoaostar.com'`、`startHtml=''`。

**上游处理方式**（`RssViewModel.kt:155-219` `openSource` + `resolveSingleUrl`，
`ReadRssViewModel.kt:123-179` `initData`）：
- `singleUrl=true` → 解析 sortUrl（取 `::` 后半段；@js/<js> 走 JS）→ http 开头 `OpenRead`
  用 WebView loadUrl 打开网页，非 http 交外部浏览器；
- `singleUrl=false` 且 `startHtml` 非空 → `OpenRead(startPage=true)` WebView 渲染起始页；
- 其余 → `OpenSort` 文章列表。

**本工程对齐实现**：
- `RssViewModel`：`RssSourceRow` 增加 `singleUrl/sortUrl/startHtml`；新增 static
  `resolveSingleUrl(source)`（`::` 切分，JS 分支降级返回 sourceUrl —— 本工程无 JS 引擎）。
- `RssPage.openSource(row)`：按上面三分支分流；singleUrl 走 `RssReadPage?openUrl=`，
  startHtml 走 `?startPage=true&startHtml=`，其余保持文章列表。
- `RssReadPage`：新增 `webUrl`/`startPage` 入参；网页模式 `Web({src: webUrl})` 直载；
  起始页模式用 startHtml 经 wrapHtml 渲染；openInBrowser/doRefresh/onBackPress 兼容网页模式。

**真机复验**（包 1796028440990）：点源后标题栏显示源名、ArkWeb 载入
`https://legado.aoaostar.com`，网页完整渲染（「阅读」APP 源/GitHub 徽章/书源·订阅源·
净化规则 etc 链接均 click=true）。对齐达成。JS 规则 sortUrl 与 startHtml 分支无样本未真机验。
收尾已 force-stop；onBackPress 兼容改动后需重新编译装机（已执行）。

## §12 发现页顶部按钮图标居中修复（2026-11-30 17:00）

**现象**：发现页顶部三个圆形按钮（搜索 / ⇄ / 刷新）中，搜索与刷新图标贴在圆形底色的左上角，未居中。

**根因**：`HIcon` 组件内部根节点是 `SymbolGlyph` / `Path`，二者默认顶左对齐。外部给 `HIcon` 设方形容器
（如发现页的 36vp 圆形按钮）时，20vp 图标固定在容器左上。对照：中间 `⇄` 是纯 `Text` 设了
`textAlign(Center)`，所以居中正常——三个按钮里只有两个 HIcon 偏。

**修复（最终方案，局部）**：`DiscoveryPage.topBar()` 把搜索/刷新按钮改为 `Stack(){HIcon}.width(36).height(36)`，
借 Stack 默认 `alignContent=Center` 居中；onClick 挂 Stack 上，不加历史上有事件的 `.animation()`。
中间 ⇄ 是 Text+textAlign(Center) 本就居中，未动。

**⚠ 踩坑与回归（重要教训）**：第一版曾在 `HIcon` 组件内部包 `Stack().width('100%').height('100%')`
做通用居中（包 1796029000579，图标确实居中、发现页验证通过），但**导致「我的」页全空白**——
`ui/ListItem.ets` 的 `defaultTrailing()` 里箭头是裸用 `HIcon`（无外部固定尺寸），100% 容器让它撑满
父 Row，把标题文字 Column 挤没（规则卡片只剩图标+箭头、文字全消失）。已回退 HIcon 全局改动，
改为上述发现页局部方案（包 1796029806858），「我的」页文字全部恢复。
**经验**：全项目通用组件（135 处调用）不要为了个别场景加 100% 尺寸容器；裸用组件必须保持内容尺寸。

**真机复验**（最终包 1796029806858）：
- 「我的」页：书源管理/替换净化/TXT 目录规则/字典规则/标签规则/高亮与自动分组/AI 对话等文字全部恢复。
- 发现页：三个按钮图标居中于圆形底色；搜索点击弹「筛选发现源」搜索框（无点击回归）。
- hvigor `BUILD SUCCESSFUL`。

*本文与 `HANDOFF.md` §19–§21 内容对应。若发现本文与代码不符，以代码为准，并回改本文。*

---

## §13 订阅页一键导入 + 「我的」页逐项核对与移交计划（2026-11-30 17:30）

> 本节是下一任 agent 的**接手入口**。先读 §3（构建/签名）、§6（踩坑）、§7（纪律），再读本节。

### 13.1 本轮已完成：订阅页「一键导入」链接

**参考项目实现（已核对源码）**
- `app/src/main/java/io/legado/app/ui/rss/read/RssReadWebController.kt`
  `shouldOverrideUrlLoading()` → `handleCustomScheme()`：遇 `legado://` / `yuedu://` 直接
  `startActivity<OnLineImportActivity> { data = url }`。
- `app/src/main/java/io/legado/app/ui/association/OnLineImportActivity.kt`
  解析 `legado://import/{path}?src={url}`，按 path 分流：
  `bookSource` → 书源管理导入；`rssSource` → 订阅源导入；`replaceRule`/`textTocRule`/
  `httpTTS`/`dictRule`/`theme` → 各自 ImportDialog；`readConfig` → zip 导入；
  `importonline` → host 分流或 `determineType()` 内容嗅探。
- 实测订阅源 `https://legado.aoaostar.com` 页面确实含 6 类链接：书源、订阅源、净化规则、
  阅读排版(readConfig)、主题、httpTTS，格式与上述一致。

**本工程落地（代码已写完，编译通过）**
| 文件 | 改动 |
|---|---|
| `entry/src/main/ets/pages/OnlineImportPage.ets`（新增） | 统一在线导入页：解析 scheme → 分流；书源/订阅源跳已有导入面板；规则/主题走拉取 + 预览勾选；readConfig 解 zip 映射 ReaderSettings；addToBookshelf 跳书源匹配；未知 path 做 `determineType()` 嗅探；httpTTS 并入 `TtsEngineStore` |
| `entry/src/main/resources/base/profile/main_pages.json` | 注册 `pages/OnlineImportPage` |
| `entry/src/main/ets/pages/RssReadPage.ets` | 两个 `Web` 组件都加 `.onLoadIntercept()`，拦截 `legado://` / `yuedu://` → 在线导入页；普通 http 链接照常加载 |
| `entry/src/main/ets/pages/WebViewPage.ets` | 同样加 `.onLoadIntercept()`，通用网页容器也支持一键导入 |
| `entry/src/main/ets/pages/BookSourcePage.ets` | `aboutToAppear()` 读 `qrImport` 预填并打开导入面板；扫码遇已识别但无入口的类型也跳在线导入页 |
| `RssSourceManagePage.ets` | 原有 `qrImport` 参数支持，无需改动 |

**验证状态**：`BUILD SUCCESSFUL`；`entry-default-signed.hap` 已生成。
**未验证**：真机离线（`hdc list targets` 无设备），未安装、未点击实测。设备恢复后按 §3.3 签名安装，
重点验：订阅页点「一键导入」→ 书源页导入面板预填 URL；点净化规则链接 → 拉取 `3f067eb2.json`
（20 条）预览勾选后落库；主题链接 → 预览勾选后存为自定义主题并换肤；排版链接 → 解 zip 写
`reader_settings.json`；addToBookshelf → 匹配书源后打开书籍详情。

**已知边界（不是 bug，是最小等价实现）**：上游 `determineType()` 已按 Content-Type /
JSON key 实现；readConfig 只映射双方共有排版字段，不导入字体/背景图/高亮规则二进制。
规则类导入**已加勾选预览**（见 §13.5 P0-2）：拉取后列出全部条目、比对数据库标记「新增/已存在」、
默认只勾选新增，可全选/取消、设置导入分组，确认后只导入选中项。

### 13.2 「我的」页逐项核对（基准：上游 `ui/main/my/MyScreen.kt`）

图例：**已对齐**＝功能主体具备；**部分**＝有入口/基础能力但缺关键子功能；**缺失**＝仅入口或占位；
**扩展**＝本工程多出的菜单，上游无此项。

| 菜单入口 | 上游实现 | 当前状态 | 主要缺口（优先级） |
|---|---|---|---|
| Web 服务 | `SwitchSettingItem` + 运行时地址副标题 + 复制地址/浏览器打开 | **已对齐（2026-11-30）** | 见 §13.5 P0-1；进程级单例、真实 IP、复制/浏览器打开均已落地，离页不 stop |
| 书源管理 | `OpenBookSourceManage` | **已对齐主体** | 批量发现/加移组/间隔体检、导入逐条勾选+保留原名已补（2026-11-30，见 §13.5 P1-4）；体检为离线静态校验（上游是网络探测，配置不可套用，见 §13.5）；导出上传书源服务器依赖上游 DirectLinkUpload 规则体系（本工程无，独立专项）；排序拖拽/需登录筛选（P2） |
| 替换净化 | `OpenReplaceRules` | **部分** | 列表/搜索/CRUD/开关/导出已有；深链导入预览+勾选、scope/excludeScope/timeout 编辑+正则校验、导出 JSON 补全字段均已补（2026-11-30，见 §13.5 P0-2/P1-5）；页内「导入」按钮与分组筛选仍缺（P1）；批量/拖拽（P2） |
| TXT 目录规则 | `OpenTxtTocRule` | **部分** | 字段/CRUD/搜索/开关/预览页已对齐；深链导入预览已补（2026-11-30），页内导入按钮仍缺（P1）；批量与拖拽排序（P2） |
| 字典规则 | `OpenDictRule` | **部分** | 5 字段 CRUD/开关/搜索已对齐；深链导入预览、改名能力（主键 name 改名需删旧插新）已补（2026-11-30，见 §13.5 P1-5）；页内导入按钮仍缺（P1）；批量与拖拽（P2） |
| 标签规则 | `OpenHighlightTagRule` | **已对齐主体** | 批量启用/禁用/删除已补（2026-11-30，见 §13.5 P2-10）；排序改为 ↑/↓ 按钮持久化，未做手势拖拽；替换/TXT目录/字典三页同步补齐 |
| 高亮与自动分组 | 上游 MyScreen 无此菜单 | **扩展/已对齐主体** | 复核上游 `TagGroupRule.kt` 只有 pattern/groupName/order 三字段、**无样式字段**；原「缺样式」是误记。样式属于 `HighlightRule`，其 SVG 下划线/背景图/九宫格/夜间色已在高级样式折叠区暴露（2026-11-30，见 §13.5 P2-10）；剩余未暴露：字体路径、段落间距、命中段长度偏移 |
| AI 对话 | `onNavigateToChat` | **已对齐主体** | 会话 CRUD/发送、停止生成（非流式如实标识）、消息复制、助手回复重新生成（旧分支保留）、reasoning 轨迹折叠、会话搜索与重命名均已补（2026-11-30，见 §13.5 P0-3/P2-12）；无工具调用轨迹/分支切换 UI/多模态消息 |
| AI 服务商 | 上游在设置里的 AiConfig | **已对齐主体** | 服务商 CRUD + 测试连接（拉 /models）+ 拉取模型落档案 + 4 个可用协议预设 + 自定义 Headers + text/image 标记均已补（2026-11-30，见 §13.5 P1-9）；Responses/Anthropic/images 协议无 Handler，如实不列出；自定义头优先级为本层差异 |
| AI 设置 | 上游 AiConfig 子页 | **已对齐主体** | 模型/提示词/摘要三 tab CRUD 已对齐；模型档案补服务商归属、能力位、温度/topP、推理档位，并接入 AI 对话/知识抽取调用侧（2026-11-30，见 §13.5 P1-9）；缺视觉/图像生成调用、提示词单项重置、摘要输出上限与模板编辑（P2） |
| 设置 | `onOpenSettings` | **已对齐主体** | 原记录的两项缺口经复核为**误报，无需实现**（2026-11-30，见 §13.5 P1-6）：多角色规则入口已整合在 VoiceSettingsPage；上游无「启用阅读记录」开关 |
| 书签 | `OpenAllBookmark` | **已对齐主体** | 备注编辑已补（2026-11-30，见 §13.5 P1-7）；书签/笔记双 tab 与笔记搜索依赖本工程缺失的划线数据链路（独立专项）；按书导出（P2） |
| 阅读记录 | `OpenReadRecord` | **已对齐主体** | 多选删除已补（2026-11-30，见 §13.5 P1-7）；三视图/同名合并/修复报告待做（数据层就绪，独立专项）；删除可恢复/日历翻月为误报，撤销 |
| 缓存管理 | `OpenBookCacheManage` | **已对齐主体** | 缺章节级下载/暂停/恢复/进度、书级下载控制、字数重统计 tab（P1）；书架/非书架分区/分组/排序（P2） |
| 文件管理 | `StartActivity(FileManageActivity)` | **部分** | 搜索与面包屑点击已补（2026-11-30，见 §13.5 P1-8）；「分享」为误报（上游无）；点文件打开需真机文件预览能力（独立专项） |
| 关于 | `OpenAbout` | **已对齐主体** | 项目主页/开源许可链接、崩溃报告入口、保存日志（DocumentViewPicker 导出 app.log + 轮转文件）均已补（2026-11-30，见 §13.5 P1-8/P2-12）；检查更新（GitHub Release + 下载安装）需网络/真机，转专项；「贡献者详情」误报（上游是浏览器开项目页）；隐私政策/许可内置 md 未做 |
| 退出 | `PrefClickEvent.ExitApp`（上游 `finish()`） | **有差异，建议保留** | 当前二次确认 + `terminateSelf()`，符合 HarmonyOS 破坏性操作规范；仅记录差异，不视为缺陷 |

**上游额外细节**：`MyViewModel` 通过事件总线监听 Web 服务状态；Android 17 起需申请本地网络权限。
HarmonyOS 侧无等价权限申请，改由 WebServicePage 内部管理，这是平台差异，不必硬对齐。

### 13.3 完善工作计划（按接手顺序）

**P0 — 先补"真断功能"（建议第一批做完再交验收）**
1. ~~**Web 服务状态对齐**~~ ✅ **已完成 2026-11-30**（见 §13.5；真机待验）。
   原计划：`MyPage.ets` + `WebServicePage.ets` + `service/WebServiceServer.ets`，
   建立进程级状态、MyPage 开关 + 地址副标题 + 复制/浏览器打开、离页不 stop。
   上游参考：`ui/main/my/MyViewModel.kt`、`MyScreen.kt` 的 `WebServiceSettingBlock`。
   验收（待真机）：开服务后返回「我的」，开关为开且副标题显示可访问地址；复制按钮写入剪贴板。
2. ~~**规则导入预览与勾选**~~ ✅ **已完成 2026-11-30**（见 §13.5；真机待验）。
   原计划：`OnlineImportPage.ets` 把"拉取即写库"改为解析 → 列表勾选（新增/已存在标记）→
   分组选择 → 确认导入。上游参考：`ui/association/ImportReplaceRuleDialog.kt`、
   `ImportTxtTocRuleDialog.kt`、`ImportDictRuleDialog.kt` 及各自 ViewModel。
   验收（待真机）：点净化规则一键导入，显示 20 条待选、默认只勾新增、可全选/取消、
   可设分组，确认后只落勾选项并可跳转规则页。
   注：三个规则**页内**的「导入」按钮/改名仍列在 P1 第 5 项，本项只覆盖深链导入链路。
3. ~~**AI 对话流式与停止**~~ ✅ **已完成 2026-11-30**（见 §13.5；真机待验，流式按降级路径处理）。
   对齐上游 `ui/ai/chat/AiChatScreen.kt` 的"停止生成"；流式因底层 `@ohos.net.http` 一次返回
   完整 body（无增量回调），按交接手册降级为**明确"非流式"标识 + 可停止**，不伪装。
   验收（待真机）：发送中按钮变「■ 停止」，点击中断请求且不落半截回复；顶栏/气泡标注非流式。

**P1 — 补齐主要子功能**
4. 书源管理四项：~~批量发现/加移组、导入逐条勾选+保留原名~~ ✅ **已完成 2026-11-30**（见 §13.5 P1-4）；
   ~~体检配置面板~~ / ~~导出上传~~ → **不适配，转独立专项**（见 §13.5 P1-4 说明）。
   文件：`BookSourcePage.ets`、`BookSourceViewModel.ets`。
   验收（待真机）：多选栏第二行「允许发现/禁止发现/间隔体检」；导入「解析并预览」列出 New/Update/Existing
   默认勾新增+更新、可全选、保留原名开关、确认只导勾选。
5. ~~规则类补字段与校验~~ ✅ **已完成 2026-11-30**（见 §13.5；真机待验）：替换规则暴露
   `scope`/`excludeScope`/`timeoutMillisecond` + 正则编译校验 + 导出 JSON 补全；字典规则改名。
   页内「导入」按钮仍缺（随 P1 其它项）。
6. ~~设置缺项：多角色规则入口、启用阅读记录开关~~ ⚪ **复核为误报，撤销**（2026-11-30，见 §13.5 P1-6）：
   多角色入口已在 VoiceSettingsPage；上游不存在「启用阅读记录」开关。不做假开关。
7. 书签/阅读记录/缓存：~~备注编辑、多选删除~~ ✅ **已完成 2026-11-30**（见 §13.5 P1-7）；
   其余经复核拆分：三视图/同名合并/修复报告/章节下载等数据层就绪或需网络，转独立专项（见 §13.5）；
   笔记双 tab 缺数据链路、删除可恢复/日历翻月为误报。
8. 文件管理搜索/面包屑、关于项目主页链接 ✅ **已完成 2026-11-30**（见 §13.5 P1-8）；
   「文件打开」「检查更新/下载安装」需真机能力、「分享」为误报，转专项/撤销。
9. ~~AI 配置补测试连接/拉模型/能力参数，并接入实际调用侧~~ ✅ **已完成 2026-11-30**（见 §13.5 P1-9；真机待验）。
   文件：`AiSettingsPage.ets`、`AiProfilesPage.ets`、`AiProvider.ets`、`AiChatDao.ets`、`AiProfileDao.ets`、
   `AiModelProfile.ets`、`AiChatViewModel.ets`、`BookLorePage.ets`。

**P2 — 体验与扩展**
10. ~~各规则页批量启用/删除、拖拽重排；高亮分组页按上游 `ui/tagGroupRule/*` 补样式项~~ ✅ **已完成 2026-11-30**（见 §13.5 P2-10；真机待验）。
    复核纠正：样式项属于 `HighlightRule`（`TagGroupRule` 上游只有 3 字段，本就无样式）；
    重排采用 ↑/↓ 按钮写回排序字段，手势拖拽未做（诚实降级）。
11. ~~本轮不支持的一键导入类型：`theme` / `readConfig` / `addToBookshelf`，以及 `determineType()` 嗅探~~
    ✅ **已完成 2026-11-30**（见 §13.5 P2-11；真机待验）。主题走预览勾选后存自定义主题并换肤；
    readConfig 解 zip 映射共有排版字段；addToBookshelf 复用书源匹配 + 书籍详情；
    未知 path 按 Content-Type / JSON key 嗅探。
12. ~~AI 消息复制/重生成/推理轨迹、会话搜索重命名；关于保存日志/项目主页~~
    ✅ **已完成 2026-11-30**（见 §13.5 P2-12；真机待验）。项目主页已在 P1-8 完成；
    保存日志走文档选择器导出，未做隐私政策/许可内置 md 与检查更新（需真机/网络）。

**每项的完成标准**：功能可在真机点通 → 对应本地单测或纯逻辑测试通过（如适用）→
`BUILD SUCCESSFUL` → 回写本文档对应行（把"部分/缺失"改为"已对齐"并注明日期）。

### 13.4 接手纪律（避免重复踩坑）

- **构建只认 DevEco SDK 26**：先设 `DEVECO_SDK_HOME=D:\HarmonyOS\DevEcoStudio\sdk` 等环境变量，
  命令见 §3.1；用 `D:\HarmonyOS\command-line-tools`（API 22）会报 00306042。
- **签名 HAP 必须手动做**（§3.2），`assembleHap` 只产出 unsigned。
- **当前真机离线**：不要浪费时间反复 `hdc list targets`；先做静态实现与单测，设备恢复后统一验收。
- **不要全局改 `HIcon` 加 100% 容器**（§12 会导致「我的」页文字消失）；要居中就在调用处包 `Stack`。
- 上游参考库是**稀疏检出**，很多 Kotlin 文件工作区不存在，必须用
  `git -C .reference/legado-with-MD3 show HEAD:<path>` 读取；不要因 `ls` 看不到就断言上游没实现。
- 本地测试基线 60/63（3 个 Windows 环境差异失败，见 §3.4），新增测试沿用 `__ROOT` 动态路径。
- 每次实质改动后：更新本文档 + 追加 `.workbuddy/memory/YYYY-MM-DD.md`（append-only）。

### 13.5 逐项完成记录（一项一更新，接手从这里往后做）

> 纪律：每完成 §13.3 的一项，先在本节追加记录、回改 §13.2 对应行，再开始下一项。

#### P0-1 Web 服务状态对齐 ✅ 2026-11-30（BUILD SUCCESSFUL，真机待验）

| 文件 | 改动 |
|---|---|
| `service/WebServiceManager.ets`（新增） | 进程级单例：持有 server/provider/端口；懒初始化 DB；`isRunning()/address()/start()/stop()`；用 `connection.getDefaultNetSync()` + `getConnectionPropertiesSync()` 取真实 IPv4（过滤 0.0.0.0/127.0.0.1/IPv6，拿不到回退 `<本机IP>`）；运行时每次读地址，WiFi 切换不用重启 |
| `pages/WebServicePage.ets` | 改纯 UI：删除原页面内 `AppContentProvider` 与 server 字段；`aboutToAppear` 从单例回填状态；`aboutToDisappear` 只停日志轮询、不再 stop 服务；文案改「离开本页服务仍会继续运行」 |
| `pages/MyPage.ets` | Web 服务卡片对齐上游 `WebServiceSettingBlock`：右侧 Toggle + 运行时地址副标题 + 「复制地址」「浏览器打开」两按钮；`aboutToAppear` 同步单例状态；折叠时显示"用浏览器写源或看书" |

**踩坑**：`ClickEvent` 无 `stopPropagation()`，Toggle 放在 `AppListItem.trailingSlot` 里要用
`Row().onTouch((e: TouchEvent) => e.stopPropagation())` 拦冒泡，否则切开关会同时跳进 WebServicePage。
**验收（待真机）**：开服务 → 返回「我的」开关仍开、副标题为 `http://192.168.x.x:1122/`；
复制按钮写剪贴板；浏览器打开按钮拉起系统浏览器；离页后服务仍在（WebServicePage 日志持续增长）。

#### P0-2 规则导入预览与勾选 ✅ 2026-11-30（BUILD SUCCESSFUL，真机待验）

| 文件 | 改动 |
|---|---|
| `pages/OnlineImportPage.ets` | `doImport()`（拉取即写库）拆成 `preparePreview()`（拉取 + 解析 + 比对）与 `confirmImport()`（只导入勾选）；新增 `ImportPreviewRow`（title/summary/exists/selected，默认 `selected = !exists`，对齐上游 `comparisonSource()`）；四类规则（替换/TXT目录/字典/httpTTS）解析成强类型数组按下标比对数据库（`findById` / `all()` id 集 / `getByName` / TTS `list()` 按 name）；预览列表用 `Checkbox({name}).select(row.selected)` + ForEach key 含 selected 保证刷新；全选/全不选；替换规则支持「设分组 / 追加到原分组」（去重合并）；确认后 `insert(...chosen)`，httpTTS 并入 `TtsEngineStore` |

**踩坑**：① ArkTS `CheckboxOptions` 无 `select` 字段，须用 `.select(bool)` 属性；
② 改 `@State` 数组元素属性不会触发刷新，`setRowSelected/selectAllRows` 末尾要 `previewRows = previewRows.slice()`；
③ ForEach key 必须含 `selected`（否则勾选后 UI 不更新，与 §发现页 ForEach 同一教训）。
**验收（待真机）**：订阅页点「净化规则」一键导入 → 拉取 `3f067eb2.json` → 显示 20 条、
新增默认勾选/已存在不勾 → 全选/取消生效 → 设分组 → 确认只导勾选项 → 跳规则页可见。
**边界**：规则页内「导入」按钮仍缺（P1-5）；本项只覆盖深链导入链路。

#### P1-4 书源管理：批量发现 / 间隔体检 / 导入逐条勾选 ✅ 2026-11-30（BUILD SUCCESSFUL，真机待验）

| 文件 | 改动 |
|---|---|
| `viewmodel/BookSourceViewModel.ets` | 新增 `setSelectedExploreEnabled(bool)`（复用单条仓库调用批量改发现开关）、`selectInterval()`（取选中项在当前可见列表最小~最大下标全选区间，纯逻辑可单测）；导入预览：`SourceImportItem` 类（name/url/status/oldName/selected）、`prepareImportPreview()`（解析+按 url 比对 existing，无旧=新增、lastUpdateTime 更大=更新、否则已存在，默认勾新增+更新）、`toggleImportItem`/`selectAllImportItems`/`selectedImportCount`/`setImportKeepName`、`confirmImportPreview()`（只导勾选，保留原名沿用库名） |
| `pages/BookSourcePage.ets` | 多选栏改两行（高度 60→96，每行 48vp）：第二行「允许发现/禁止发现/间隔体检」；`selectIntervalAndCheck()`；导入弹窗加逐条勾选列表（Checkbox + 全选/全不选 + 状态标签）+「保留原名」开关，按钮改「解析并预览 / 确认导入 N 条」 |

**未做（如实说明，非遗漏）**：
- **体检配置面板**：上游 `CheckSourceBottomSheet` 配置的是**网络体检**（超时/线程/域名/搜索/发现/详情/目录/正文探测 + 进度取消）；
  本工程 `BookSourceChecker` 是**离线静态字段校验**（文件头已声明），两者语义不通。强行加面板会造出"改了没反应的假开关"，
  故不做。若要真对齐需重写网络体检层（`requestInStream`/并发/取消），属独立专项。
- **导出上传书源服务器**：上游靠 `DirectLinkUpload` 规则 + `rule.uploadUrl` + multipart POST；
  本工程无任何上传地址配置体系，需新建配置+上传封装，且必须真机验网络。属独立专项。
- **加移组**已具备（`openGroupDialog` / `addGroupToUrls` / `removeGroupFromUrls`），无需新增。

**验收（待真机）**：多选栏第二行三按钮；导入「解析并预览」列出 New/Update/Existing，默认勾新增+更新，
全选/全不选生效，保留原名开关，确认只导勾选项。
**单测**：`book_source_viewmodel_test.js` 409/410（唯一失败「名称按拼音序」是 Node 无中文 ICU 的环境差异，与本项无关）。

#### P1-5 规则类补字段与校验 ✅ 2026-11-30（BUILD SUCCESSFUL + dict_panel 测试通过，真机待验）

| 文件 | 改动 |
|---|---|
| `pages/ReplaceRulePage.ets` | 编辑弹窗新增「作用范围 / 排除范围 / 规则超时（毫秒）」三个输入；`submitEditor()` 加正则编译校验（`new RegExp(pattern)` 失败即拒绝并提示原因）+ 超时数字校验；新增 `editError` 错误条 |
| `viewmodel/ReplaceRuleViewModel.ets` | `exportJson()` 从 7 字段补全到 13 字段（id/name/group/pattern/replacement/scope/scopeTitle/scopeContent/excludeScope/isRegex/isEnabled/timeoutMillisecond/order），导出再导入不丢字段 |
| `viewmodel/SmallRuleViewModels.ets` | `DictRuleViewModel.save()` 加可选 `oldName` 参数：改 name（主键）时先 `deleteByName(old)` 再 `insert(new)`，修复直接 `update` 改不到旧记录的 bug |
| `pages/DictRulePage.ets` | 编辑时记住 `fOldName`，提交时传给 `save()` |

**验收（待真机）**：替换规则编辑填非法正则（如 `[` ）保存被拒并看到原因；scope/排除/超时保存后列表与再编辑一致；导出 JSON 含全部 13 字段；字典规则改名后旧名消失、新名保留其余字段。

#### P1-6 设置缺项 → ⚪ 复核为误报，撤销（2026-11-30）

逐项复核后发现原核对结论不成立，**不造功能/假开关**：
- **「多角色规则」入口**：上游 `MultiRoleRuleRouteScreen` 实际是「朗读设置 hub」（只做菜单跳转：
  声音池 / BGM池 / 变声器 / 胶囊 / TTS 引擎 / 多角色识别 / 正则以角色，见上游 Screen 全文 114 行）。
  本工程 `VoiceSettingsPage` 已把这些入口整合齐全（云引擎 414、BGM 586、以角色正则 689、胶囊 818、
  多角色识别 851），`SettingsPage` 的「语音设置」入口指向它。无需再加。
- **「启用阅读记录」开关**：上游不存在该开关。`PreferKey` 只有 `readRecordDisplayMode`（显示模式），
  设置页 `ConfigNavScreen` 也无此条目。原结论系子代理推断，撤销。
**结论**：设置页 §13.2「已对齐主体」维持不变；本项无代码改动。

#### P1-7 书签备注编辑 / 阅读记录多选删除 ✅ 2026-11-30（BUILD SUCCESSFUL，真机待验）

先用只读子代理逐项复核上游源码（避免 P1-6 那种误报），把原缺口清单分成三类：
- **本轮已落地（数据层就绪、纯静态）**：
  | 文件 | 改动 |
  |---|---|
  | `viewmodel/BookmarkViewModel.ets` | `updateNote(time, note)`：按 time 找 mark，改 content，调 `BookmarkDao.update` 后重载 |
  | `pages/BookmarkPage.ets` | 卡片加「添加/编辑备注」按钮（`onTouch stopPropagation` 防误触跳转）；`noteEditorOverlay()` TextArea 编辑弹窗 |
  | `viewmodel/ReadRecordViewModel.ets` | `ReadRecordRow.key`（书名|作者|lastRead）；`selectedKeys/isMultiSelect`、`toggleSelect/selectAll/clearSelection/toggleMultiSelect/selectedCount`、`deleteSelected()`（按 key 匹配 entity 走 `dao.delete(...)`） |
  | `pages/ReadRecordPage.ets` | 顶栏「多选/完成」；列表多选操作栏（已选数/全选/取消/删除）；卡片 Checkbox + 多选模式下点击切换勾选而非跳书 |
- **转独立专项（真实缺口但工作量大/需网络）**：阅读记录 latest/aggregate/timeline 三视图、同名合并（DAO 已就绪）、修复报告（需新扫描逻辑）；缓存章节级下载/暂停/进度、书级下载控制（底层 `BookDownloader` 单任务，需多任务管理 + 真机联网）；字数重统计 tab。
- **缺数据链路（独立专项）**：书签/笔记双 tab + 笔记搜索——上游 `book_marks` 表本工程只在 Schema 建表，无 DAO 与划线写入路径，需新建。
- **复核为误报（撤销，不做假交互）**：「删除可恢复」上游只是"恢复删除确认提示"开关，非撤销已删记录；「日历翻月」上游热力图按数据范围渲染跨月网格，无翻月交互（上游有的是"点日期筛选"，可作新需求）。

**验收（待真机）**：书签卡片「添加备注」输入保存后显示；阅读记录顶栏「多选」→ 勾选 → 全选/取消 → 删除，记录真的减少。

#### P1-8 文件管理搜索/面包屑 + 关于链接 ✅ 2026-11-30（BUILD SUCCESSFUL，真机待验）

先复核上游（避免误报）后落地：
| 文件 | 改动 |
|---|---|
| `viewmodel/FileManageViewModel.ets` | `BreadcrumbItem` 类；`keyword` + `setKeyword` + `visibleRows()`（文件名 contains 过滤，对齐上游 SearchView）；`breadcrumbs()`（基于最长匹配分组根拆层级，根用分组标签，点任意级直达） |
| `pages/FileManagePage.ets` | 新增 `searchBar()`（输入/清除）与 `breadcrumbBar()`（横向滚动、当前级高亮、点击 `vm.enter()`）；文件列表改 `vm.visibleRows()` |
| `pages/AboutPage.ets` | 致谢区加「项目主页 legado」「开源许可 GPL-3.0」两个链接，`openUrl()` 走 `startAbility(viewData + browsable)` |

**复核结论**：
- 「文件分享」**误报**：上游 `file_long_click.xml` 只有删除，无分享。
- 「贡献者详情」**误读**：上游 contributors 项是浏览器开 GitHub 项目页，无应用内列表。
- **转专项**：点文件打开（上游 ACTION_VIEW + FileProvider，HarmonyOS 需沙箱 fileUri 授权，真机验）；
  检查更新（上游 `AppUpdateGitHub` 查 `api.github.com/repos/HapeLee/legado-with-MD3/releases` +
  自研 DownloadService + Android DownloadManager 装 apk；本工程需 `@kit.Request` 下载 + 拉起安装，真机验）；
  隐私政策/许可内置 md 展示、保存日志（本工程无 backupPath 配置，宜降级为本机日志导出）。
**验收（待真机）**：文件管理输入文件名过滤、面包屑点任意级跳转；关于页两个链接拉起浏览器。

#### P0-3 AI 对话「停止生成」+ 非流式标识 ✅ 2026-11-30（BUILD SUCCESSFUL + AI 测试通过，真机待验）

| 文件 | 改动 |
|---|---|
| `net/HttpClient.ets` | 新增 `RequestCancellation` 令牌（`cancel()` → `http.HttpRequest.destroy()`，bind/unbind 管句柄，默认 null 不影响现有调用）；`HttpRequest.cancellation` 字段；`request()` 循环取消后不重试、直接返回 error='已取消'；`perform()` 绑定令牌、catch 把 destroy 异常识别为「已取消」、finally 解绑 |
| `ai/AiProvider.ets` | `ChatRequest.cancellation` 字段；`AiHttpTransport.postJson` 加可选 cancellation 参数并透传给 `HttpRequest`；`OpenAiCompatProvider.execute()` 传递 req.cancellation |
| `viewmodel/AiChatViewModel.ets` | `stopGenerating()`（对齐上游 `streamingJob.cancel()`）；`send()` 创建令牌挂 req，取消时不落半截助手消息、不改标题；`wasStopped`/`isStreaming=false`/`isAwaitingReply()`；切会话 `openConversation()` 与 `backToList()` 自动停止 |
| `pages/AiChatPage.ets` | 发送按钮生成中切「■ 停止生成」（error 色）；顶栏「生成中…（非流式）」；新增 `pendingBubble()` 进度气泡说明非流式与可停止 |

**边界（诚实标注）**：底层 `@ohos.net.http` 一次返回完整 body，无 SSE 增量回调，
故**未做真流式渲染**（上游是 OkHttp BufferedSource 真流式）。本项按交接手册降级路径交付：
明确非流式标识 + 真正可中断的停止生成。真流式需换 `requestInStream` + SSE 分帧解析，列入后续。
**验收（待真机）**：发送中按钮变红「■」→ 点击后请求中断、无半截回复、Toast「已停止生成」；
切会话/返回自动停止；顶栏与进度气泡均标注「非流式」；AI 层 `run_ai_tests.sh` 全绿。

#### P1-9 AI 配置：测试连接 / 拉模型 / 能力参数 / 接入调用侧 ✅ 2026-11-30（BUILD SUCCESSFUL + AI 测试通过 + 本地基线 59/62，真机待验）

| 文件 | 改动 |
|---|---|
| `ai/AiProvider.ets` | `AiProviderConfig` 增 `modelsUrl/serviceType/topP/reasoningLevel`；`AiHttpTransport.getJson?()` + `HttpClientTransport.getJson`；`fetchModels()`/`testConnection()`（测试=拉 /models，文案对齐上游）；`AiAvailableModel.parseModelsResponse`（认 display_name/context_window 等）；`AI_PROVIDER_PRESETS`（OpenAI/DeepSeek/MiMo/OpenCode Go 四个可落地项）+ `applyAiProviderPreset()`；请求体支持配置级 topP 与 reasoning_effort（MiMo 不发、GLM 用 thinking 对象）、OpenCode 自动加 `x-opencode-session`；工厂返回具体类型以便配置页调 fetch/test |
| `core/AiModelProfile.ets` | `AiModelParams` 增 `reasoningLevel`；`setParams/paramsOrDefaults` 读写；`applyTo()` 把 topP/推理档位盖进 AiProviderConfig |
| `data/dao/AiChatDao.ets` | `ProviderProfileDao` 读全 `modelsUrl/modelsPath/headersJson/customHeadersJson` → `extraHeaders`，写回这些列；新增 `byId()`、`resolveForModel(modelName)`——按模型名匹配档案（modelId/displayName），用档案 providerId 选服务商并应用模型参数，找不到退回 firstEnabled |
| `data/dao/AiProfileDao.ets` | `ModelProfileDao.importModels()`：/models 拉取结果 upsert 成模型档案，按模型名保守推断能力位，不删除手工档案 |
| `pages/AiSettingsPage.ets` | 编辑弹窗补预设 chips、text/image 类型（`图像·未移植` 明确标识）、模型列表地址、自定义 Headers JSON、测试连接 / 拉取模型并保存按钮 + 结果状态；表单组装与落库共用 `buildConfig()`；顺手去掉右上「+」的 `.animation()`（§10 同款 API 26 点击失效隐患） |
| `pages/AiProfilesPage.ets` | 模型档案补服务商选择、能力位 chip（chat/reasoning/vision/tools/json）、温度/topP 校验、推理档位 chip；列表展示参数；说明卡改为「已接入调用侧」 |
| `viewmodel/AiChatViewModel.ets`、`pages/BookLorePage.ets` | 两条调用链都改走 `resolveForModel()`，请求 model 用解析后的 `cfg.model` |

**踩坑**：① ArkTS 的 try/catch 变量不能写类型注解，沿用项目惯例 `catch (e)` + `(e as Error).message`；
② `AiProviderFactory.create` 原来返回接口 `AiProvider`，配置页要调 `fetchModels/testConnection` 必须返回具体类；
③ 能力位常量在 `core/AiModelProfile`，不在 `ai/AiProvider`（首轮 import 错）。
**边界（诚实标注）**：Responses / Anthropic Messages / 各家 images 协议本层没有 Handler，只把 images 作为「已记录但不可调用」标记；
自定义头优先级是「本层 extraHeaders 覆盖内建头」，上游是协议头最高，属行为差异；图像生成、真流式、任务预设按 taskType 自动选择仍未做。
**验收（待真机）**：AI 设置新增 DeepSeek 预设 → 填 key → 测试连接显示模型数 → 拉取模型后「模型档案」页出现对应条目 →
改温度/推理档位 → AI 对话发送，请求体带对应参数；填非法 Headers JSON 被拒；图像类型保存后标注未移植、不发起请求。

#### P2-10 四页批量操作 + 排序持久化 + 高亮高级样式 ✅ 2026-11-30（BUILD SUCCESSFUL + rule_batch 14/14 + 基线 60/63，真机待验）

**先复核上游再落地**：`TagGroupRule.kt` 只有 `pattern/groupName/order`（无 enabled、无样式字段），
原交接文档「高亮分组页缺 SVG 下划线/九宫格/背景图/夜间色」是**误记** —— 这些字段属于 `HighlightRule.kt`（40 列），
本工程实体与 DAO 早已逐列齐备，缺的只是编辑 UI。

| 文件 | 改动 |
|---|---|
| `viewmodel/RuleBatch.ets`（新增） | 纯逻辑：`toggleKey/selectAllKeys/clearKeys/moveKey/rankOf`，全部返回新数组（@Observed 只认字段重赋值） |
| `viewmodel/ReplaceRuleViewModel.ets` | 多选态 + `batchSetEnabled`（走 DAO `updateEnabledBatch`）+ `batchDelete` + `moveVisible`（按 sortOrder 写回，重进仍在） |
| `viewmodel/SmallRuleViewModels.ets` | Dict/TxtToc/HighlightTag 三个 VM 同构补齐：勾选、全选/取消、批量启用/禁用/删除、moveVisible（分别写回 `sortNumber`/`serialNumber`/`order`；TXT 的 serialNumber 是上游排序字段，非章节序号） |
| `pages/ReplaceRulePage.ets`、`TxtTocRulePage.ets`、`DictRulePage.ets`、`HighlightTagRulePage.ets` | 顶栏「多选/完成」、批量操作条（已选数/全选/取消/启用/禁用/删除）、卡片 Checkbox、多选态屏蔽单击编辑与长按删除、↑/↓ 重排按钮；ForEach key 含选中态；长按统一改 `{repeat:false,duration:450}`（§10 API 26 教训） |
| `pages/HighlightGroupRulePage.ets` | 高亮编辑页加「高级样式」折叠区：SVG 下划线路径、下划线色/粗细/偏移、背景图路径/铺法（平铺/拉伸/裁剪/九宫格）/缩放、九宫格四边边距与手工开关、中间格左右偏移、边框色/粗细、四种夜间色；编辑时回填、保存时写回原列；未暴露的字体路径/段落间距仍保留原值 |

**边界（诚实标注）**：排序用 ↑/↓ 按钮持久化，未做列表拖拽手势（四页均是 `Scroll + Column + ForEach`，
改 List 拖拽会与长按删除/搜索态冲突，且当前真机离线无法验证手势）；不做假拖拽。
**验收（待真机）**：任一规则页点「多选」→ 勾选 2 条 → 全选/取消 → 批量禁用 → 列表开关同步变关 →
再批量删除条数减少；↑/↓ 后重进页面顺序保持；高亮规则编辑展开高级样式，填 SVG 路径与夜间色保存后再编辑仍回填。

#### P2-11 一键导入剩余类型 + determineType 嗅探 ✅ 2026-11-30（BUILD SUCCESSFUL + qr_import 118/118 + 基线 60/63，真机待验）

**先复核上游再落地**：`OnLineImportActivity.kt` 的 `else` 分支与 `importonline` 无 host 都走
`OnLineImportViewModel.determineType()`：Content-Type 为 `application/zip` / `application/octet-stream`
→ 按 readConfig zip 导入；其它 → 落临时 JSON 后 `BaseAssociationViewModel.importJson()` 按
`bookSourceUrl → sourceUrl → pattern → themeName → showRule → name+rule → name+url` 顺序嗅探。
`ReadBookConfig.configFileName` 是 **`readConfig.json`**（不是 `config.json`），已按此修正。

| 文件 | 改动 |
|---|---|
| `core/QrImport.ets` | 新增 `KIND_DETERMINE`；`isKindSupported()` 覆盖全部已接线类型；`kindOfPath()` 未知 path 与 `importonline` 无 host 都返回 `KIND_DETERMINE`；`kindOfJsonContent()` 严格按上游 key 顺序（数组只取 `$[0]`，不匹配返回 unknown）；裸 JSON 扫码按嗅探结果分类型 |
| `net/HttpClient.ets` | `StrResponse.bytes?: Uint8Array`；`perform()` 保存 ArrayBuffer 原始字节，供 readConfig zip 使用；文本请求行为不变 |
| `pages/OnlineImportPage.ets` | 进入页面即自动下载/解析；新增 `themeConfigsFromJson()`（上游 `ThemeConfigStore.Config` 的 `themeName` + `primaryColor` → 种子色）、主题预览勾选与保存/换肤、readConfig zip 解压 + `readConfig.json` → `ReaderSettings` 落盘、addToBookshelf 跳书源匹配、`determineImportKind()` 嗅探；`#requestWithoutUA` 现在真的带 `User-Agent: null`；保留「重新导入」按钮 |
| `pages/BookSourcePage.ets` | `aboutToAppear()` 读 `openBookUrl` 深链，书源加载完自动 `openBookByUrl()`；扫码裸 JSON 以 `{text, kind}` 转给在线导入页；顺手清掉一处重复 `@Builder` |
| `test/qr_import_test.js` | 新增 §11：Content-Type、7 种 JSON key 嗅探顺序、数组首元素、页面源码接线断言；原 §3/§4/§8 更新为「全部已接线类型都支持」 |

**边界（诚实标注）**：readConfig 只映射字号/行距(/行距增量换算)/段距/字距/页边距/首行缩进/背景档位；
上游字体文件、背景图、高亮规则资源不导入；主题只取一个主色种子生成 `CUSTOM#` 配色，
不导入上游 `ThemeExportData` 的整包视觉参数；批量 zip（外层套多个单样式 zip）只处理顶层 `readConfig.json`。
**踩坑**：① 上游配置文件名是 `readConfig.json`，`config.json` 会解包失败；
② `BookSourcePage.ets` 有一处残留的重复 `@Builder`，补深链后才暴露，已删；
③ 重试按钮原调用旧方法 `preparePreview()`，重构成 `prepareImport()` 后 ArkTS 直接报属性不存在，已统一。
**验收（待真机）**：订阅页点主题链接 → 预览主题列表 → 勾选后自定义主题页出现该配色并即时换肤；
点 readConfig → 显示「已导入阅读排版配置」，进阅读设置字号/行距已变；点 addToBookshelf →
匹配到书源后打开书籍详情；造一个 `importonline` 无 host 的链接 → 按响应 Content-Type 自动走排版或 JSON 导入。

#### P2-12 AI 消息操作 + 关于保存日志 ✅ 2026-11-30（BUILD SUCCESSFUL + AI 测试 246/246 + 基线 60/63，真机待验）

**先复核上游再落地**：`AiChatContract.kt` 的 `AiChatIntent` 明确有 `RegenerateMessage` /
`RenameConversation`；`AiChatViewModel.regenerateMessage()` 用 `parentMessageId` 找父提问、
`historyBeforeParent` 组历史、`saveRegeneratedMessage()` 落新分支，UI 只观察 `isSelected=1` 的消息。
`AiChatMessageUi.reasoning` 来自 `parts.reasoningContent()`；`AboutIntent.SaveLog` 导出日志文件。

| 文件 | 改动 |
|---|---|
| `data/dao/AiChatDao.ets` | `byConversationSelected()`（只取 isSelected=1）、`unselectBranches(parentMessageId)`、`setSelected(id, bool)`；复用已有 9 列分支字段，不改表结构 |
| `viewmodel/AiChatViewModel.ets` | `ChatBubble` 补 reasoning/parentMessageId/branchIndex；`reasoningOfParts()` + `partsOfMessage()`（reasoning 分段不污染正文）；`regenerateMessage()` 按父提问组历史、旧分支取消选中、新分支落库；`renameConversation()`、`visibleConversations()` 搜索过滤；发送时写入 parentMessageId 与 reasoning |
| `pages/AiChatPage.ets` | 气泡内「复制」+「重新生成」+「展开/收起思考过程」+「第 N 版」；会话列表搜索框（VM 纯过滤）；当前会话「重命名」弹窗；复制走 pasteboard，不假装有工具轨迹 |
| `pages/AboutPage.ets` | 诊断卡新增「保存日志」：`flush()` 后汇总 app.log + app.1~3.log，经 `DocumentViewPicker.save` 由用户选落点；没有日志时如实提示需先开「详细日志」 |
| `test/ai_provider_test.js` | 新增 §20：源码接线断言 + `parseChatResponse()` 的 reasoning_content 解析 |

**边界（诚实标注）**：重新生成只做新分支落库 + 默认选中，不做上游的分支切换 UI（`<n/m>` 翻页）；
思考过程是非流式响应里一次性返回的 `reasoning_content`，不是真流式 token；工具调用轨迹
（toolTrace）本工程 provider 没有 Handler，不伪造；保存日志只导文本日志，不做 heap dump。
**踩坑**：ArkTS 禁止无类型对象字面量，`partsOfMessage()` 里的分段必须显式声明 `ChatMessagePart` 类。
**验收（待真机）**：进 AI 对话 → 发一条含思考的模型回复 → 气泡出现「展开思考过程」且正文不含思考文本；
点「复制」粘贴得到正文；点「重新生成」→ 显示「第 2 版」且正文更新；会话列表搜索标题能过滤；
当前会话点「重命名」保存后列表标题变化；关于页点「保存日志」选择位置后得到 txt 文件。
