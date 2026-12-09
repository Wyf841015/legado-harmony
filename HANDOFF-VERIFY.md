# 真机验收清单（HANDOFF-VERIFY）

> ## 📌 两份验收清单，按批次取用
>
> - **2026-12-03 批次**（隐藏书可逆 / 一键导入类型识别 / 调试页 webView / 阅读器 4 项接线 /
>   缓存本章全本 / 查重口径）→ [`HANDOFF-REALDEVICE-VERIFY-2026-12-03.md`](HANDOFF-REALDEVICE-VERIFY-2026-12-03.md)。
>   装包前置（编译 / 签名 / UDID / 确认版本）统一看那份的 §0。
> - **更早批次**（仿真翻页、朗读条、图标 Symbol 化、液态玻璃、WebDAV、书源页排版等）
>   → 本文，V-1…V-16 **仍然有效且大部分未上机**，两边都要验。
>
> 👉 2026-12-02 15:00 之后接手，直接跳到 [§22 接手起点](#22-接手起点2026-12-02-1500-交接)：
> §22 给了三步顺序（装包验图标 → 补 V-14 → 修测试）和当时机器状态；
> §1 是测试基线口径；§2 是 V-1…V-15 的完整操作定义；§10 之后全是历史证据。
>
> 当前 HEAD / 基线 / 两台机器的环境事实见 [`HANDOFF-INDEX.md`](HANDOFF-INDEX.md)（权威入口）。

> **2026-12-02 修订**：基线数字、包名、签名说明、新增验收项已按当前代码实测更新。
> 项目整体现状与环境事实见 [`HANDOFF-INDEX.md`](HANDOFF-INDEX.md)（权威入口）。
> 本次修订前，本文的基线写的是「64 个测试文件 / HEAD = cdd6d6f / 包名 com.hermes.legado」，
> 三项全部与现状不符。

> 写于 2026-12-01 00:10。**接手人第一件事就是照本文逐项上机验证**。
>
> 背景：从 `14751ea` 到 `cdd6d6f` 一共 13 个 commit、22 个文件、+2161/−20 行，
> **全部只过了编译（hvigor）和本地单测（node），一次都没上过真机**。
> 这些改动里浮层弹出、勾选态、定时器跳秒、按钮跳转、picker 回调等行为，
> 本地单测完全覆盖不到——所以下面的每一项都必须实机点一遍。

---

## 0. 环境（本机是 Linux，不是 Windows）

上一版 `HANDOFF-PAGES.md` 是按 Windows 写的，本机实际是 Linux，两套路径对照如下。
（该文档已于 2026-12-09 清理时删除 —— 里面是 Windows 路径逐页表，本机全部不适用；
需要回查用 `git show 67016b1:HANDOFF-PAGES.md`。）

| 用途 | Linux（当前实际） | Windows（旧文档，仅备查） |
|---|---|---|
| 工程根 | `/vol3/1000/hermes/legado-harmony` | `D:\HarmonyOS\Workspace\legado-harmony` |
| 构建脚本 | `/vol2/1000/DevEco/scripts/build.sh` | PowerShell + hvigorw.bat |
| 产物目录 | `/vol2/1000/DevEco/hap/` | `entry/build/default/outputs/default` |
| hdc | `/vol2/1000/DevEco/toolchains/v26/command-line-tools/sdk/default/openharmony/toolchains/hdc` | `D:\HarmonyOS\...\hdc.exe` |
| 签名工具 | `/vol2/1000/DevEco/toolchains/v26/command-line-tools/sdk/default/openharmony/toolchains/lib/hap-sign-tool.jar` | 同结构 |
| JDK | `/vol2/1000/DevEco/jdk/bin/java` | `D:\HarmonyOS\jdk-17.0.2\bin\java.exe` |
| 签名材料 | `/vol2/1000/DevEco/sign/` | `signing/` |

**磁盘约束**：`/vol3` 只有约 17G，`/vol2` 有 3.5T。构建产物一律落 `/vol2/1000/DevEco/hap/`，不要占 `/vol3`。

### 0.1 构建

```bash
cd /vol3/1000/hermes/legado-harmony
bash /vol2/1000/DevEco/scripts/build.sh 2>&1 | grep -E "ERROR 数|BUILD (SUCCESSFUL|FAILED)"
# 判据：ERROR 数: 0
# 产物：/vol2/1000/DevEco/hap/entry-default-unsigned.hap
```

### 0.2 签名

> ## ⛔ 先读这段，否则一定卡住
>
> **`/vol2/1000/DevEco/sign/` 里现存的 3 个 p7b 全部不是本应用的包名：**
>
> | 文件 | 里面的 `bundle-name` |
> |---|---|
> | `com_hermes_legado.p7b` | `com.hermes.legado` |
> | `selfsign-com.hermes.legado.p7b` | `com.hermes.legado` |
> | `xiaobai-debug.p7b` | `org.ohosdev.anime` |
>
> **当前应用包名是 `com.wyf.legado`**（`AppScope/app.json5`，2026-11-28 由 `com.hermes.legado` 改来，见 `e5be90e`）。
> 直接拿上面的 p7b 签本应用的 HAP，`hap-sign-tool` 会因 profile 与包名不匹配而失败。
>
> **修法**：把 `/vol2/1000/DevEco/scripts/build-sign-chain.sh` 与 `resign-setup.sh` 里的
> `BUNDLE=com.hermes.legado` 改成 `BUNDLE=com.wyf.legado`，跑一次 `build-sign-chain.sh`
> 重新生成 p7b，再用下面命令签名。
>
> 另外：p7b 的 `debug-info.device-ids` 里硬编码了设备 UDID，**换手机必须重新生成 profile**。

```bash
cd /vol3/1000/hermes/legado-harmony
JAVA=/vol2/1000/DevEco/jdk/bin/java
TOOL=/vol2/1000/DevEco/toolchains/v26/command-line-tools/sdk/default/openharmony/toolchains/lib/hap-sign-tool.jar
SIGN=/vol2/1000/DevEco/sign
HAP=/vol2/1000/DevEco/hap
# 密码问用户要，不要猜、不要写进任何文件或对话
"$JAVA" -jar "$TOOL" sign-app -mode localSign -keyAlias xiaobai -keyPwd '<PWD>' \
  -appCertFile "$SIGN/xiaobai-debug.cer" -profileFile "$SIGN/com_hermes_legado.p7b" \
  -inFile "$HAP/entry-default-unsigned.hap" -signAlg SHA256withECDSA \
  -keystoreFile "$SIGN/xiaobai.p12" -keystorePwd '<PWD>' \
  -outFile "$HAP/entry-default-signed.hap" -compatibleVersion 26 -signCode 1 -profileSigned 1
```

**证书链必须用 `xiaobai-debug.cer`**。用 `devleaf.cer` 会报 `11013004 Profile cert must a cert chain`。

### 0.3 装包

```bash
HDC=/vol2/1000/DevEco/toolchains/v26/command-line-tools/sdk/default/openharmony/toolchains/hdc
$HDC list targets                      # 必须看到设备
$HDC tconn <设备IP:端口>                # 上一轮记录是 192.168.1.62:41389，可能已变
$HDC install -r /vol2/1000/DevEco/hap/entry-default-signed.hap
# 确认装的是新包（updateTime 应是今天）：
$HDC shell bm dump -n com.wyf.legado | grep updateTime      # 注意是 com.wyf.legado
```

---

## 1. 装包前必做：确认基线

```bash
# 本机 Windows：工作目录即工程根 D:\HarmonyOS\Workspace\legado-harmony
git log --oneline -1        # 与 HANDOFF-INDEX.md 顶部的「当前基线」块一致即可
git status --short          # build-profile.json5 含本地签名口令，允许保持未提交
node test/run-all.js        # 退出码非 0 = 有失败，看汇总行
```

**判据：以 `node test/run-all.js` 的汇总行为准，不要硬编码 commit / 数字。**

2026-12-02 15:00 实测基线（HEAD `7a4f2f1`）：

```
文件数: 87  断言: 6394 通过 / 3 失败
```

**3 个失败文件逐个说明（已确认与本轮改动无关，接手人不要重复排查）**：

| 失败文件 | 失败数 | 原因 | 处理建议 |
|---|---|---|---|
| `book_source_viewmodel_test.js` | 1 | 「名称按拼音序」用例期望 `丁 丙 乙 甲` 排成 `d,a,c,b`，本机 Node 的 ICU 按码位排序成 `a,d,b,c`。**Windows/Node ICU 环境差异，不是应用 bug** | 换 Linux/带中文 ICU 的 Node 即可复现通过；不建议改断言 |
| `bookshelf_viewmodel_test.js` | 1 | 「作者升序」同上，同一类 locale 差异（另有 2 行 `ReadRecordRepository.fromProvider: STUB` 是测试桩的预期日志，不是错误） | 同上 |
| `booksource_layout_test.js` | 7 | **三个不同原因混在一起，已逐个定位**：①5 条是**行尾格式**问题 —— 本机工作区 `.ets` 是 CRLF，而测试用 `"Text('+')\n                .fontSize(...)"` 这种**含 `\n` 的多行字符串**去 `indexOf`，`\r\n` 永远匹配不上（`找到加权重按钮 / Stack 包裹 / 宽度 / alignContent / 字号` 5 条因此连带失败），**代码本身没问题**；②1 条「权重数字水平居中」是**真的缺** `.textAlign(TextAlign.Center)`（`BookSourcePage.ets:1379` 那个 `Text(\`${row.weight}\`)`）；③1 条「裸 HIcon 直接接 `.width()`」命中的是**拖拽把手**（`:1273`，该 HIcon 已同时给了 `.height()`），属规则过严 | 见 §22.3：①测试读取时统一 `.replace(/\r\n/g,'\n')`；②补一行 `textAlign`；③规则加「同时缺 height 才算违规」 |

> 前两项属环境差异；第三项拆开看是「5 条 CRLF 噪声 + 1 条真实缺居中 + 1 条规则过严」。
> **没有任何一条是功能回归**，但第三项必须修掉 —— 5 条噪声会掩盖以后真正的布局回归。

> 注意：早期版本曾写「85 个文件 / 6937 / 0 失败」并断言退出码必须为 0，
> 那是另一台 Linux 机器的旧快照，已不适用。旧文档的「64 个文件」「77 个文件」
> 同样是过期数字，不要再据此判断。

```bash
# 只想看失败项：
node test/run-all.js --quiet
# 只跑某个文件：
node test/run-all.js --only=booksource
```

> ## ⚠ 不要再用 `for f in *_test.js` 的 shell 循环统计基线
>
> 这套测试的汇总行**格式并不统一**，实测至少三种：
>
> ```
> 123 通过 / 0 失败          ← 多数文件
> 通过 86 / 失败 0           ← 另一批
> 264 条通过 / 0 条失败       ← translate_core
> ```
>
> 只匹配第一种的循环会把另外 7 个文件当成「没输出」，
> 如果判据再写成 `[ "$F" = "0" ] || [ -z "$R" ]`（解析不到也算通过，即 **fail-open**），
> 基线数字就会虚高，真有失败也看不出来 —— 本项目此前就踩过这个坑，
> 一度把基线报成「85 文件全绿」，实际统计脚本既漏了 7 个文件、又可能漏报失败。
>
> `test/run-all.js` 的判据是 **fail-closed**：
> 三种格式都解析、解析不出来的文件记 `UNPARSED`、超时/崩溃记 `FAIL`，
> **任何非 PASS 都让退出码非 0**。「没看懂输出」永远不算通过。
>
> 新增测试文件时沿用上述任一格式即可；若引入第四种格式，记得同步 `run-all.js` 的
> `parseCounts()`，否则会被判成 UNPARSED（这是刻意的报警，不是 bug）。
```

**已知 flaky**：`bookinfo_viewmodel_test.js` 偶发失败（单独跑 217 断言行全过，连跑 3 轮全量也全过）。
遇到它失败，重跑确认；**不要**为了让它稳定去改松断言。

---

## 2. 待验证清单（按风险从高到低）

> **范围说明**：本清单原本覆盖 2026-12-01 的 13 个 commit。此后又累积到
> `cdd6d6f..2c8d4d4` 共 **55 个 commit**，新增部分集中在 §2.1。
> 下面 V-1 ~ V-13 仍然有效（一次都没上过机）。

下面每一项都写了「操作 → 预期」。**全部用完再统一回报，不要验一项就打断**。

### V-1 书源缓存持久化（`5a24b65`）★ 最高优先

这是本轮唯一一个"用户能直接感知的 bug 修复"，但也最容易被误判成"没修好"。

- **操作**：进入某个需要登录的书源（或任一书源）→ 在书源里设置一个变量 → **杀掉 App 进程**（不是退出，是多任务划掉）→ 重新打开 App → 回到该书源
- **预期**：登录态 / 变量值仍在
- **修复前行为**：全部丢失（`setSourceCache` 从未被调用，缓存恒为纯内存）
- **注意**：注入是**异步**的。App 冷启动后若在 `PersistentSourceCache.create()` 完成前就读取缓存，会读到空值。如果用户操作极快发现丢失，先排除这个时序，而不是直接判定没修好。
- **次要验证**：连续重启 2-3 次，确认不会偶发丢

### V-2 深链冷启动（`b7d2779`）★

- **操作**：从外部（如浏览器里的 `addToBookshelf` 链接）唤起 App，**且 App 此时不在前台**（冷启动）
- **预期**：App 打开后直接落到书籍详情页
- **修复前**：冷启动路径必丢参数（`onCreate` 没调 `stashBookUrl`，只处理了 `onNewIntent`）
- **再验一次**：App **已在前台**时再唤起一次 → 预期同样跳转（这条走 `@Watch` 路径，与冷启动是两条不同代码路径，都要验）

### V-3 替换规则批量导入 + 预览面板（`cdd6d6f`）★

- **操作**：菜单「导入 JSON」→ 选一个导出过的 JSON
- **预期**：
  1. 弹出预览面板，顶部显示「共 N 条：新增 x / 更新 y / 已存在 z」
  2. 每行：勾选框 + 规则名 + 分组 + 状态标签（新增蓝 / 更新青 / 已存在灰）
  3. 新增与更新**默认勾选**，已存在**默认不勾**
  4. 点「全不选」→ 全部取消；点「全选」→ 全部勾上
  5. 单条勾选能切换（这条最容易坏：`Checkbox.onChange` 与自行取反双触发会导致"点了没反应"）
  6. 点「导入」→ Toast 报「新增 x 条，覆盖 y 条」，列表立刻刷新
- **再验**：面板高度是否够（`IMPORT_SHEET_HEIGHT = 520`），条目多时能否滚动
- **反向验证**：选一个**非法 JSON**（比如随便一个 .json）→ 应 Toast 报「不是合法的 JSON」，不弹面板、不写库

### V-4 替换规则分组 Tab / 重命名 / 删组（`60c513d` + `1881e27`）★

- **操作 1**：先给几条规则填不同分组（编辑时填「分组（可空）」）→ 回列表
- **预期 1**：搜索框下方出现横向 Chip 条：「全部」+ 各分组
- **操作 2**：点某个分组 Chip
- **预期 2**：列表只剩该分组的规则；**其它分组的 Chip 仍在**（这是关键：如果其它 Chip 消失，说明聚合来源写错成"筛选后结果"了）
- **操作 3**：Chip 条末尾「管理」→ 弹分组管理面板
- **预期 3**：列出全部分组，每行有「重命名」「删除」
- **操作 4**：重命名 → 输入新名 → 确定
- **预期 4**：Toast 报「已重命名分组「A」→「B」（影响 N 条）」，**规则本体、排序、启用状态都不能变**
- **操作 5**：删除某个分组
- **预期 5**：Toast 报「已删除分组「A」」，该分组从规则上摘掉，**规则本身不能消失**
- **边界必验**：一条规则同时属于两个分组（如 `"通用,净化"`）时，删掉「通用」应只剩「净化」，不能整条规则的 group 变空

### V-5 备份可选范围（`2ca9627`）

- **操作**：备份卡片 → 取消勾选「书架」→ 点「立即备份」
- **预期**：
  1. 卡片上出现橙色「本次将跳过：书架」
  2. 备份成功
  3. **实际打开生成的 JSON 文件，`books` 必须是空数组** `[]`，而 `bookSources` 有内容
- **边界 1**：四类全关 → 点备份，应提示「备份范围全关了，至少保留一类数据」，**不能**生成空文件
- **边界 2**：勾选框能正常切换（同 V-3 的双触发坑）
- **再验**：WebDAV 上传也走同一份范围设置

### V-6 替换规则反选 / 置顶 / 置底（`c60a974`）

- **操作**：多选模式 → 全选 → 点「反选」
- **预期**：全部取消勾选
- **操作**：先勾 2 条 → 反选
- **预期**：剩下没勾的被勾上，原来勾的取消
- **关键边界**：在「只看启用」或搜索过滤状态下反选 → **只反转可见项**，不可见的不受影响（否则紧接着批量删除会误删）
- **操作**：「置顶」/「置底」
- **预期**：选中项移到最前/最后，组内相对顺序保持不变，**退出重进后顺序保持**（要真落库）

### V-7 搜索范围按分组限定（`9c08c76`）

- **操作**：搜索页 → 搜索条下方「范围」行 → 点开 → 选某个书源分组 → 搜索
- **预期**：只在该分组的书源里搜
- **边界**：一本书都没加过分组时，「范围」整行**不出现**（不能显示一个只有「全部」的空行）

### V-8 朗读页定时 + 上下章（`7bd7c28`）

- **操作**：播放 → 观察控制栏下方是否出现「上一章 / 定时 / 下一章」
- **操作**：「下一章」→ 预期切到下一章并继续朗读
- **边界 1**：在第一章点「上一章」→ 提示「已经是第一章」，不崩
- **边界 2**：在最后一章点「下一章」→ 提示「已经是最后一章」，不崩
- **操作**：「定时」→ 选 15 分钟 → 按钮文字应变成倒计时并**每秒跳**
- **关键**：**锁屏 / 切后台**后倒计时是否继续走、到点是否真的暂停（HarmonyOS 后台定时器行为未验证，这是本项最大的未知）
- **操作**：选「本章后停」→ 让它读完一章 → 预期自动暂停且**不继续下一章**
- **退出验证**：退出朗读页后再等一会，确认定时器没在后台继续跑（`aboutToDisappear` 里 cancel 了，但没上机验过）

### V-9 已在书架按钮（`0da7a6e`）

- **操作**：打开一本**已在书架**的书 → 点顶部主按钮
- **预期**：直接进入阅读（修复前是点了完全无反应）

### V-10 AI 默认模型从档案选（`3370224`）

- **操作**：AI 设置页 → 「默认模型」附近应有「从模型档案选择（N）」按钮 → 点开
- **预期**：弹出档案列表（显示 displayName + modelId），当前项打勾
- **关键**：选中后**只填进输入框，不自动保存** —— 必须再点「保存」才生效（刻意设计，防误点静默改默认模型）
- **边界**：一个模型档案都没有时，按钮应不出现或禁用

### V-11 WebDAV 设备名 / 密码可见（`c666cf3`）

- **操作**：WebDAV 卡片 → 密码框旁「显示/隐藏」
- **预期**：能切换明文（坚果云那类长应用密码看不见没法核对）
- **操作**：填设备名 → 上传 → 到远端看文件名
- **预期**：文件名形如 `legado_backup_<时间戳>_<设备名>.json`，**设备名在末尾**
- **关键**：远端列表里这份备份的**时间必须正常显示**，不能是「未知时间」（设备名若插在时间戳中间会让解析失败）
- **边界**：设备名填中文 / 含斜杠 / 超长 → 应被清洗（`[^A-Za-z0-9_\u4e00-\u9fa5]` → `_`，截 24 字符）

### V-12 关于页仓库入口（`b7d2779`）

- **操作**：关于页 → 点「本工程仓库 · legado-harmony」
- **预期**：跳 `https://github.com/Wyf841015/legado-harmony`
- **注意**：原来的「项目主页 · legado」链接**是故意保留的**，不要当 bug 改掉 —— `gedoor/legado` 就是上游正确仓库

### V-13 死代码扫描工具（`f9908e5`）

- **操作**：`node tools/dead-code-scan.js`
- **预期**：输出约 140 项。不涉及 UI，跑通即可。

### 2.1 2026-12-02 新增（4 个提交）

### V-14 液态玻璃补齐 —— 书架顶栏 / 底部面板 / 下拉菜单（`b036207`）★

- **为什么高**：`systemMaterial` 是否真的产生模糊，取决于设备「沉浸光感」档位与算力等级，
  **编译通过不代表有玻璃效果**；而且材质生效时系统会把 `backgroundColor` 还原成透明，
  可能出现「原来有底色、现在没有、但也没模糊」的中间态，只有在真机上才看得见。
- **操作**：① 打开书架（默认首屏）看顶栏；② 书源管理页点「分组」下拉看弹出菜单；
  ③ 任意页面拉起一个半模态面板（BottomSheet）
- **预期**：三处都应是半透明模糊，能透出下层内容；**关掉设置里的材质总开关后应退回纯色**且不崩
- **修复前行为**：`BOOKSHELF_TOP_BAR` / `POPUP_MENU` / `BOTTOM_SHEET` 三个场景在全项目里引用数为 **0**，
  书架连普通模糊都没有（纯色板）
- **边界**：低算力设备 `allowOnLowPower` 默认为 false，材质整体不启用 —— 这是设计，不是 bug；
  深浅色切换后要再看一遍（深色烟熏 `darkGlassEnabled`）

#### V-14 追加（2026-12-06 复核：上面那批「补齐」其实一直没生效）

- **真根因（不是 API 用错，是位置不合法）**：官方 FAQ 写明，普通组件（Row/Column）的
  `systemMaterial` 只在 **Navigation/NavDestination 标题栏**、或 **`barPosition=BarPosition.End`
  的 Tabs 底部页签栏** 里生效；写在页面内容区会被系统忽略，日志打
  `Material inactive: out of scope. Use component in navigation title bar or Tabbar.`
  本工程是 **0 个 NavDestination / 76 个 @Entry / 113 处 router.pushUrl** 的路由式架构，
  于是 57 处自绘顶栏、底部导航、阅读器浮条**全部**落在范围外 —— 材质一次都没画出来过。
- **当时那个「真机是一块实色板 → 把底色透明度调到 0.97」的修补是误判**：问题不在透明度，
  调透明度永远修不好。
- **底部导航更离谱**：`MainTabsPage` 的 `Tabs` 本来就是 `BarPosition.End`（唯一合法位置），
  却 `.barHeight(0)` + `.tabBar('')` 把系统页签条藏掉，改用 Stack 里自绘的 `BottomNav`，
  等于主动把合法位置换成非法位置。
- **本次改动（`git log` 里 "沉浸光感" 那一笔）**：
  ① `entry/module.json5` 加 `metadata ohos.arkui.UIMaterial.state = enable`（应用级开关；
  enable 档下材质优先级高于组件自己的底色/边框/阴影）；
  ② 4 个本来就在范围内的 Navigation 标题栏补上材质：设置页 / 书源管理 / 朗读 / TTS 引擎（书架原本就有）；
  ③ `ToastHelper` 通过 `ShowToastOptions.systemMaterial` 挂材质（Toast 属弹窗类接口，全页面生效）；
  ④ `BottomNav` 摘掉永不生效的 `systemMaterial`，改用通用属性 `backgroundBlurStyle`（任何位置都生效），
  底色透明度 0.72 → 0.62；阅读器两条浮条同理摘掉（它们 0.97 近不透明，本来也不需要材质）；
  ⑤ `AppDialog` 把 `systemMaterial` 挪到 `shadow` 之后（官方要求排在其他样式属性之后）；
  ⑥ `MaterialPrefs.load()` 从「只在自定义主题页里 load」提前到 `EntryAbility.onWindowStageCreate`；
  ⑦ 设置页文案改用 `ImmersiveMaterialConfig.diagnose()`，直接点名卡在哪一层
  （总开关 / 部位 / 设备不支持 / 应用级 DISABLE / 低算力被关），并回读 `getMaterialInfo().state`
  与 `getGlobalMaterialLevel()`。
- **真机验收步骤**（每步都要看，缺一步就无法归因）：
  1. `hdc shell hilog -r` 清日志 → 冷启动应用 → `hdc shell hilog | grep -i material`，
     应能看到 `material prefs loaded: enabled=… state=ENABLE level=…`（`EntryAbility` 打的）。
     若 `state=` 不是 `ENABLE`，说明 module.json5 的 metadata 没被合进 HAP（看
     `entry/build/default/intermediates/merge_profile/default/module.json`）。
  2. 打开书架 → 顶栏应为玻璃（Navigation 标题栏，在范围内）；书源管理页点「分组」下拉 →
     菜单应为玻璃；任意页面拉起底部面板（BottomSheet）→ 面板应为玻璃；弹一个 Toast → 应为玻璃。
  3. 设置 → 自定义主题 → 「启用沉浸材质」下面那行文字应显示
     `材质生效中（设备：高算力，应用级：ENABLE，档位：0）`；关掉总开关后应变成
     `材质总开关已关闭…`，且上面几处退回纯色、**不崩**。
  4. 底部导航（首页/书架/发现/订阅/我的）应为**背景模糊**（能看到内容被糊掉），
     而不是原来那种「内容清晰地透出来」。
- **仍然不在范围内、别再试图用材质修的**：57 处自绘顶栏（`APP_TOP_BAR`）、阅读器底部菜单/朗读条、
  详情页头部（`BOOK_DETAIL_HEADER`）；自绘 Stack 遮罩式确认框（不是 `@CustomDialog`，也不算弹窗类）。
  这些要玻璃只能用 `backgroundBlurStyle`（通用属性），且**必须叠在可滚动内容之上**才看得出模糊。
- **回归测试**：`node test/immersive_material_scope_test.js`（15 条断言，锁住上面 ①②③④⑤⑥⑦ 的写法）。

### V-15 WebDAV 设置保存（`997d1f7`）★

- **为什么高**：这是「写入 preferences 后重启还原」的持久化链路，单测里用假 AppPrefs 跑通了往返，
  但**真机上 preferences 是否真落盘、密码框是否把密码读回来**，只有装机能验。
- **操作**：备份与恢复页 → WebDAV → 填地址 / 账号 / 密码 / 远端目录 / 设备名 → 点「保存设置」
- **预期**：① 立刻弹「WebDAV 设置已保存」；② 退出页面再进，五项全部回填（密码显示为圆点）；
  ③ **杀进程重进，五项仍在**
- **修复前行为**：完全没有保存入口，退出即清空；页面说明还写着「凭据只保存在本进程内」
- **边界**：① 只填地址不填账号点「测试连接」→ 应提示「请填写账号」且**不写库**；
  ② 密码框首尾故意打空格保存 → 空格应被保留（密码不做 trim，账号做 trim）；
  ③ 点「测试连接」连不通时**不应**把错值写进 preferences（只在 `wdChecked` 为真时才自动存）；
  ④ 顺带确认 RemoteBookPage（远程书籍）里的 WebDAV 地址/账号现在能自动带出来
  （两页共用 `webdavBaseUrl`/`webdavUsername` 键）

### V-16 书源管理页排版（`8a713fa`）★

- **为什么高**：纯布局改动，单测只能静态断言「有没有写 Stack / 有没有给 height」，
  **能不能真的居中、文字到底还截不截**必须看屏幕。
- **操作**：书源管理页，观察每条记录右侧的 【X】 `940` 【+】三个控件，以及分组名较长的那几条
- **预期**：① X 和 + 的字形在各自灰色圆角方框里**水平垂直都居中**；
  ② 三个控件的垂直中线对齐（数字不再比按钮高半行）；
  ③ X 与 + 字形大小一致；
  ④ 分组名很长时，右侧「文本 · 权重 940 · 1 ms」**仍然完整可见**
- **修复前行为**：① X 贴在框的左上（`HIcon` 是裸 `SymbolGlyph`/`Path`，外部宽高不会让字形居中）；
  ② 权重数字没设 height，与按钮基线错开；③ − 用 `iconSize 18`、+ 用 `fontSize 15`；
  ④ 分组 chip 可占 70% 宽，把右侧信息挤成省略号
- **边界**：进入多选模式（长按行）后，左侧勾选框也应是居中的方框；
  权重调到 100 / -100 时数字不应被裁

### V-17 书源管理页筛选区两排（`2c8d4d4`）★

- **为什么高**：拆成两排后多出了垂直空间，**两排之间的间距、以及和第二排下面列表的呼吸感**只能看屏幕；
  另外分段控件从 1/3 宽变成整行宽，指示器滑动动画的表现也要确认。
- **操作**：书源管理页顶部（搜索框下方）
- **预期**：① 第一排只有「全部 / 已启用 / **已禁用**」三个选项且**全部文字完整**；
  ② 第二排是「分组」「权重从高到低」两个下拉，各占一半，文字完整**没有省略号**；
  ③ 点分段控件时白色指示器平滑滑到对应项
- **修复前行为**：三件挤一排各占 1/3，分段控件那份宽度里再分三份 → 每项约 35vp，
  「已启用」显示成「已…」，「全部书源」显示成「全部书源…」，「权重从高到低」显示成「权重从高…」
- **边界**：切到「已禁用」筛选后再看第一排文字是否仍完整；排序切到最长的「权重从低到高」（6 字）看是否仍完整

---

## 3. 历史遗留：上一轮 P1 的验收项（仍未验）

这批是**上一轮就欠的**，与本次 13 个 commit 无关，但同样一次没上过机：

| 项 | 操作要点 |
|---|---|
| P1-9 AI | 服务商编辑 → 测试连接 → 拉模型并保存 → 档案改温度/推理档位 → 对话走新参数 |
| P2-10 规则页 | 多选 → 批量禁用/删除 → ↑↓ 排序重进保持；高亮规则高级样式回填 |
| P2-11 一键导入 | theme 链接 → 自定义主题出现并换肤；readConfig zip → 排版变化；addToBookshelf → 打开书籍详情；`importonline` 无 host 链接 → 按 Content-Type 自动分流 |
| P2-12 AI 对话 | 复制、重新生成（保留旧分支）、停止生成、思考过程折叠；关于页保存日志 |

---

## 4. 未完成项（真机验完后接着做）

### 4.1 不需要真机就能做（3 件）——已全部完成，见 §12.1 / §12.2

| 项 | 状态 |
|---|---|
| 导入「副本」模式 | ✅ 已做（`ReplaceRuleMergeMode.DUPLICATE`，§12.1） |
| 在线导入 | ✅ 已做（`HttpClient.get()` + 复用本地预览链，§12.1） |
| 推广到其余页 | ✅ 已做字典 / TXT 目录 / 高亮标签 / 订阅源导出（书源页原本就有，§12.2） |

`tools/dead-code-scan.js` 扫出的缺口「书源并发率不生效」也已修完（§12.3，commit `b94df1e`）：
`parseConcurrentRate()` + `DomainLimiter.setRateFor()` 已把「limit/intervalMs」接到
搜索 / 发现 / 详情 / 正文预取四条链路；`16/16` 单测通过、`assembleHap` 成功。
**剩下的是真机并发压测**（§12.4）。

### 4.2 必须真机才能做（代码已落地，见 §13；手感/联网效果待真机）

| 项 | 状态 |
|---|---|
| P2-8 书源在线体检 | ✅ 代码已做（`OnlineSourceChecker`，6 项探测 + 配置落盘 + 进度/取消，§13.1），**联网效果待真机** |
| 拖拽排序 | ✅ 代码已做（拖拽把手 + `moveSourceTo` 整批重编号，§13.2），**把手手感待真机** |
| `concurrentRate` 并发压测 | 代码已落地（§12.3），真实书源 limit/interval 是否生效仍需真机确认 |

### 4.3 P3 大件（代码已全部落地，见 §14；真机手感/联网效果待验）

| 项 | 状态 |
|---|---|
| AI 流式输出 + 工具调用确认 + 阅读上下文 | ✅ 代码已做（前端分段显示 + function calling 两轮确认链 + system 上下文注入，§14.6/§14.7） |
| 阅读器菜单扩展 | ✅ 代码已做（底栏「更多」→ AI 对话/书源调试/阅读概览，§14.3） |
| 阅读记录三视图 | ✅ 代码已做（按书/按天/按会话，§14.2） |
| ~~系统级深链~~ | ✅ 已做（见 §8.4，commit `a7391cb`：`module.json5` 已声明 `legado`/`yuedu` scheme） |
| 书源/订阅源编辑页 Tab 化 + 调试/变量/登录菜单 | ✅ 代码已做（分段 + 更多菜单，§14.5） |
| 段评气泡包管理（ZIP 导入导出）、云 TTS 音色池与导入导出 | ✅ 代码已做（§14.4 / §14.1） |

---

## 5. 已知坑（本轮新踩的，务必先看）

1. **`@Entry` 组件的 `build()` 只能有一个根节点**。`BottomSheet` 之类浮层必须放在根容器**内部**，放外面直接编译失败（`SearchPage.ets` 踩过）。

2. **`HIcon` 的尺寸参数是 `iconSize`，不是 `size`**。写成 `size` 报 `'size' does not exist`。

3. **`Checkbox` 的 `onChange` 与外层 `Row` 的 `onClick` 不能同时挂**。两者都会触发，点一次等于取反两次 → 表现为「点了没反应」。而且要用 `onChange` 回传的新值，不要自己 `!` 取反。

4. **ViewModel 没加 `@Observed` 时，改它的嵌套字段不会刷新 UI**。`BackupViewModel` 就是这种情况 —— 所以备份范围那四个勾选放在页面的 `@State` 上，备份前再一次性同步进 vm。

5. **`ReplaceRuleRow` 上没有 `groupList()`**（那是实体 `ReplaceRule` 的方法），且分隔符常量 `REPLACE_RULE_LIST_SPLIT` 没 export。已在 `viewmodel/RuleBatch.ets` 里补了 `splitGroupList()`，口径与 `BookSource.GROUP_SPLIT_REGEX` 一致（`, ， ; ；`）。

6. **测试汇总必须用 `U.finish()`**，不要手写 `U.passed` / `U.failed` —— `ai_test_util` 导出的计数器叫 `counter`，取错名字会得到 `undefined`，导致「失败数 > 0」永远为假，**测试失败也显示通过**。

7. **`git add -A` 在本仓库是危险的**（曾经误提交 271MB 的 `tools/gradle-dist` 和 14 个别人的文件）。只 `git add <具体文件>`。

8. **提交信息用 `git commit -F .commitmsg`**，命令里带 `&` 会被拒绝。写完 `rm -f .commitmsg`。

9. **`.compiler/run.sh` 对 UI 文件大量误报**，只信 hvigor 的 `assembleHap`。

10. **规则排序字段不统一**：`ReplaceRule=sortOrder`、`TxtTocRule=serialNumber`、`DictRule=sortNumber`、`HighlightTagRule=order`。写批量逻辑时不要统一命名。

11. **高亮样式字段归属**：SVG 下划线/九宫格/背景图/夜间色属于 `HighlightRule`，不属于 `TagGroupRule`。

12. **上游 Kotlin 读取方式**：`.reference/legado-with-MD3` 是稀疏检出，磁盘上没有源码文件，必须 `git -C .reference/legado-with-MD3 show HEAD:<path>`。

---

## 6. 汇报格式（用户偏好）

用户要的是**如实**，不是报喜：

- 每项写「实机结果：通过 / 不通过 / 未验」
- 不通过要写清**现象**（点了之后实际发生了什么），不要只写"失败"
- 区分「**代码证据**」和「**真机实测证据**」—— 编译通过不等于功能正确
- 结尾列「未验证 / 未实现」清单
- 用户会追问细节，所以别用"应该没问题"这类话

**收尾规则（用户明确要求）**：真机调试测完，必须关闭真机上的应用进程：

```bash
$HDC shell aa force-stop com.hermes.legado
```

---

## 7. 当前基线快照

| 项 | 值 |
|---|---|
| HEAD | `cdd6d6f` |
| 远端 | `https://github.com/Wyf841015/legado-harmony`（master，已同步到 `cdd6d6f`） |
| 本轮范围 | `14751ea..cdd6d6f`，13 个 commit，22 文件，+2161/−20 |
| 本地测试 | 64 个测试文件全部通过（`bookinfo_viewmodel_test.js` 偶发 flaky） |
| 编译 | 每轮均 `ERROR 数: 0` |
| 未签名 HAP | `/vol2/1000/DevEco/hap/entry-default-unsigned.hap` 19.3MB（12-01 00:01） |
| 已签名 HAP | `/vol2/1000/DevEco/hap/entry-default-signed.hap` 17.9MB（**11-30 05:42，旧包，不含本轮改动，装之前必须重签**） |
| 真机 | 离线（`hdc list targets` = `[Empty]`） |

---

## 8. 真机实测记录（2026-12-01 07:10–07:50）

**环境**：Windows 开发机（不是本文 §0 记的 Linux）；设备 `4DT0224C18033421` / HBN-AL00 / API 26。
**被测包**：`06a5791` 构建 + 签名的 HAP；验收中发现问题后修了 3 处，修复版即 `b526b22`。

### 8.1 逐项结果

| 项 | 实机结果 | 说明（现象为实测，不是推断） |
|---|---|---|
| V-1 书源缓存持久化 | **未验** | 设备上无需要登录的书源，也不便设置源变量；没有构造数据就下结论等于编。 |
| V-2 深链冷启动 | **冷启动通过 / 前台路径未确证** | 参数通道是 `want.parameters.bookUrl`（不是 URI scheme）。`aa start --ps bookUrl https://example.com/book/1` 冷启动后**直接落到书籍详情页**，因假 URL 显示「详情加载失败 404」——链路通。前台再发一次 `book/2`，未观察到第二条「待打开书籍」日志、界面也没切换到新页，故前台 @Watch 路径未确证。 |
| V-3 批量导入 + 预览面板 | **通过** | 「共 2 条：新增 1 / 更新 1 / 已存在 0」正确；RuleA「更新」、RuleC「新增」；两条默认勾选；全不选→全选往返正常；单条勾选可切换（没有双触发）；取消勾选 RuleA 后导入，列表只新增 RuleC、RuleA 未被覆盖；非法 JSON 不弹面板、不写库。**Toast 文案未逐字捕捉**（toast 存活期内没截到）。 |
| V-4 分组 Tab / 重命名 / 删组 | **通过（修复后）** | 首测发现两处缺陷，已修（见 8.2）：①点「管理」面板完全不出现；②按 g2 筛选后列表只剩 RuleB，但 Chip 高亮仍停在「全部」。修复后：Chip 高亮正确、列表正确、其它分组 Chip 保留；重命名 g2→g2x 生效；**双分组边界**：RuleB(`g1,g2x`) 删 g1 后只剩 `g2x`、RuleA 规则仍在（分组被摘掉，规则没消失）。 |
| V-5 备份可选范围 | **部分通过** | 取消勾选「书架」→ 卡片出现橙色「本次将跳过：书架」；点「立即备份」生成 `legado_backup_1796081900336.json`；四类全关 → 提示「本次将跳过：书源 / 书架 / 分组 / 替换规则」且**未生成新备份**（没有新的「最近备份」）。**JSON 内 `books: []` 未直接读取**：备份落在应用沙箱，`/data/app/el2/100/base/...` 无权限，恢复区的路径输入框在此页无法聚焦（外部 Scroll 拦截点击），因此只能靠提示与产物存在性间接判断。 |
| V-6 反选 / 置顶 / 置底 | **通过** | 全选 → 已选 2；反选 → 已选 0；勾 1 条后反选 → 勾选转到另一条（已选 1，Checkbox 状态随之翻转）；置顶后 RuleA 到首位、置底后到最后；退出重进顺序保持（真落库）。 |
| V-7 搜索范围按分组 | **未验** | 设备上书源没有分组数据，「范围」行按设计不出现（这一点符合预期，但正例未验）。 |
| V-8 朗读定时 / 上下章 | **未验** | 需要可用 TTS 引擎与已缓存章节，本轮未构造。 |
| V-9 已在书架按钮 | **通过** | 书架长按 → 书籍详情 → 顶部「开始阅读」直接进入阅读器（第 7/25 章）。 |
| V-10 默认模型从档案选 | **边界通过 / 正例未验** | 设备上 0 个服务商、0 个模型档案，页面显示「还没有模型档案，去『AI 模型档案』页拉取后可在这里选」，**不出现选择按钮**（边界符合预期）。正例需要有 API Key 才能拉模型。 |
| V-11 WebDAV 设备名 / 密码可见 | **未验** | 没有 WebDAV 服务器可连。 |
| V-12 关于页仓库入口 | **通过** | 关于页显示「本工程仓库 Wyf841015/legado-harmony」「上游分支 HapeLee/legado-with-MD3」；点「本工程仓库 · legado-harmony」弹出系统「阅读 想要打开 Aira」确认框，说明 URL 派发链路通；勾选打开后浏览器停在书签页，**未直接看到地址栏里的 URL**（URL 常量由代码保证）。「项目主页 · legado」按设计保留。 |
| V-13 死代码扫描 | **通过** | `node tools/dead-code-scan.js` 正常输出清单与说明。 |

### 8.2 验收中发现并修复的三处缺陷（`b526b22`）

1. **BottomSheet 条件挂载打不开**（影响面最大）
   页面普遍写 `if (show) { BottomSheet({ show: true }) }`。组件首次构建时 `show` 已是 `true`，
   `@Watch('onShowChanged')` 只监听变化，不会触发；`sheetVisible` 停在初值 `false`，
   `bindSheet` 永不弹出。真机现象：替换规则页点「管理」毫无反应。
   修法：`BottomSheet.aboutToAppear()` 里 `this.sheetVisible = this.show`。
2. **分组 Chip 高亮不跟随筛选**
   `@Builder groupTabItem(label, group, active)` 的 `active` 是按值传参，不参与刷新；
   筛选已生效但高亮停在上一个 Chip。修法：参数只留 label/group，`active` 在 builder 内读
   `this.vm.activeGroup`。
3. **四个规则页列表内容不刷新**
   `ForEach` 的 key 只有 `id + 选中态`，`load()` 后行内容变了而 key 不变，ArkUI 复用旧节点。
   真机现象：分组改名后 Chip 已变 `g2x`，但 RuleB 的分组徽标仍显示 `g1,g2`，重启 App 才正确
   （说明数据是好的，纯 UI 缓存）。修法：key 纳入显示字段
   （`name/group/pattern/replacement/enabled` 等），四个页统一。

### 8.3 本轮未验证 / 未实现（如实清单）

- 未验：V-1、V-7、V-8、V-11；V-2 前台路径；V-3 toast 文案；V-5 的 JSON 内容直读；V-10 正例。
- 设备上数据被清过（替换规则为空、书源无分组、无 AI 服务商），凡依赖既有数据的项都只能验边界。
- 深链仍只有 `want.parameters.bookUrl` 通道，`module.json5` 没有 `legado://` scheme，系统级 scheme 唤起依旧不支持。

### 8.4 补充：深链缺口修复 + V-7 实测（2026-12-01 07:48–07:56）

**修掉 §8.3 的深链缺口**（commit `a7391cb`）：

- `module.json5` 给 EntryAbility 加了 `browsable` + `viewData` skill，`uris` 声明 `legado` / `yuedu`。
- `EntryAbility.stashImportUri()`：`onCreate` 与 `onNewIntent` 都调用，只收这两个 scheme，
  写入 `AppStorage.pendingImportUri`（防止任意 http 链接被误路由进导入流程）。
- `BookshelfPage`：`@StorageLink + @Watch` 消费，转交 `OnlineImportPage`（分流逻辑复用该页）。

真机结果：

| 场景 | 结果 |
|---|---|
| 冷启动 `legado://import/replaceRule?src=...` | **通过**：直接落到「导入替换规则」页，页面显示的规则地址与传入一致；假 URL 返回 404 属预期 |
| 冷启动 `yuedu://import/addToBookshelf?src=...` | **通过**：直达书籍详情页（走 OnlineImportPage → BookSourcePage(openBookUrl)），假 URL 显示「详情加载失败 404」 |
| 应用已在前台时再次 `aa start -U` | **未复现**：系统日志只有 `startSceneFromOther`（当作切回前台），应用侧没有 onNewIntent 记录，界面未跳转。真机上「前台收新深链」这条路径仍未验证 |

**V-7 搜索范围按分组**：**通过**

- 搜索页确实出现「范围」行（设备上有分组，符合"有分组才出现"的预期）。
- 选「分组：【0.自制】」后，行文案变为 `分组：【0.自制】`。
- 输入关键词发起搜索，进度显示 **`1/1 源`**，失败书源为 `🔞🎨丽图·污漫画`（该分组成员）——
  全库 3754 个书源里只跑了 1 个，**范围过滤确实生效**，不是只改了文案。
- **未验**：选「全部书源」时是否恢复全量（会向 3700+ 源发请求，没敢在真机触发）；
  「一个分组都没有时整行不显示」也未构造数据验证。

---

## 9. 系统朗读引擎（鸿蒙 CoreSpeechKit）— 2026-12-01

### 9.1 做了什么

| 文件 | 作用 |
|---|---|
| `readaloud/WavEncoder.ets` | 纯逻辑：PCM → 44 字节 WAV 头 + 分片拼接（Node 可测） |
| `readaloud/SystemTtsEngine.ets` | `@hms.ai.textToSpeech` 实现 `TtsEngine`：合成 → 收 PCM → 封 WAV |
| `playback/TtsEngineStore.ets` | `kind=SYSTEM` 接入（工厂注入）、`person` 字段、`createSystem()`、`ensureSystemEngine()` |
| `entryability/EntryAbility.ets` | 启动时注入 `systemEngineFactory`（Store 本身不 import 平台 kit，保持可测） |
| `pages/TtsEnginePage.ets` | 顶部「系统朗读（鸿蒙）」卡片：试听 / 音色下拉 / 已下载状态 |
| `pages/ReadAloudPage.ets` | 打开时 `ensureSystemEngine()`，保证装上就有引擎可用 |
| `playback/ReadAloudWiring.ets` | 切引擎时把 `config.person` 同步给系统引擎单例 |

### 9.2 关键实现口径（踩过的坑）

1. **`playType` 必须是 0**：`1` = 合成并播报、**不回调音频**；`0` = 只合成并返回音频流。
   初始写成 1，真机表现为 `onComplete` 有、`onData` 一个都没有 → 「系统 TTS 没有返回音频数据」。
2. **`audioType: 'pcm'`**：系统只回 PCM，必须自己封 WAV；AVPlayer 认容器头，裸 PCM 播不出来。
3. **单实例 + 串行**：同一设备所有应用合计最多 3 个引擎实例，并发 speak 会串音。
   本实现只建 1 个实例，用 promise 链串行化请求。
4. **分片按 `response.sequence` 排序**再拼接（到达顺序不保证等于播放顺序）。
5. **语速**走 `extraParams.speed`（0.5–2.0）；若某机型返回 401，会自动去参数重试一次保证能出声。
6. **后台播放**：`isBackStage: true`（与 `module.json5` 的 `audioPlayback` 配套）。

### 9.3 真机实测（4DT0224C18033421 / HBN-AL00 / API 26）

| 项 | 结果 |
|---|---|
| 系统音色查询 | **通过**：`listVoices` 返回「中文 聆小珊女声」，卡片显示正确 |
| 试听（合成链路） | **通过**：「合成返回 49036 字节音频，耗时 87ms」 |
| 真实朗读播放 | **通过**：选系统引擎后连续朗读，段号 6 → 8 推进，无报错 |
| 系统侧日志 | **通过**：`playType=0, person=13, online=1, synthesis complete, run_duration=432`（app_name=com.hermes.legado） |
| 后台播放 | **未验**：需要锁屏/切后台长时间观察，本轮没做 |

### 9.4 顺带修掉的真机缺陷

**阅读器点屏幕中央唤不出菜单**：正文层同时绑了 `onClick` 与 `TapGesture`，一次点按触发两次
`handleContentTap`，菜单开了立刻被关。加 120ms 去重后正常。这个 bug 直接导致朗读入口进不去
（朗读按钮在菜单里），属于上一轮验收漏掉的项。

### 9.5 还没做（明确的下一步）

- **离线音色下载**：`textToSpeech.downloadVoice` 可下载男声（21）/ 英文 Laura（8），
  当前音色列表只显示「需下载」标签，下载按钮与进度回调未接。
- **音色随引擎下拉展示**：朗读页的引擎下拉只显示引擎名，系统引擎的 `person` 不在下拉里。
- **朗读文本含 HTML**：真机看到段落文本是 `<div id="chaptercontent" ...>...`，
  `SpeechSplitter` 不做 HTML 清洗（会影响朗读质量与断句）。清洗要同步改原文偏移，
  否则阅读器高亮会错位 —— 需要单独一轮。
- **AVSession 媒体控制**：锁屏/耳机按键控制朗读（`@kit.AVSessionKit`）未接。

## 10. 离线音色下载 + AVSession 播控（2026-12-01 08:15–08:30）

### 10.1 离线音色下载

- `SystemTtsEngine.downloadVoice(person, language, style, onProgress, onDone, onFail)`：
  封装 `textToSpeech.downloadVoice` + `DownloadResponse` 的 progress/complete/error；
  已下载（1002300010）按成功处理，避免「重复下载」报错吓用户。
- `TtsEnginePage` 音色行：未安装音色显示「下载」按钮，行内显示进度，完成后延迟 800ms
  重新查询状态（模型落盘到可查询之间有延迟）。

**实测（4DT0224C18033421）**：点男声 21 的下载 → 系统弹出「是否下载凌飞哲语音包」→ 确认 →
完成后状态由 `GA` 变 `INSTALLED`，音色行从「下载」变「使用中」；试听返回 48654 字节 / 491ms
（首次含模型加载，比内置女声 87ms 慢，属正常）。

### 10.2 AVSession 媒体播控

- 新增 `playback/MediaSessionBridge.ets`：创建并激活 `audio` 会话、写元数据（书名 + 章节名）、
  同步播放态/倍速/进度、注册 `play / pause / stop / playNext / playPrevious`，
  销毁时按引用注销并 deactivate + destroy。
- `ReadAloudPage`：朗读启动后建会话；状态变化同步播控态；章节变化更新卡片标题；
  页面销毁 / 返回键 / 停止时**先撤会话再释放播放器**（避免播控命令打到已释放的播放器）。
  会话建立失败只降级（`console.warn`），不阻断朗读。

**实测**：媒体键 `KEYCODE_MEDIA_PLAY_PAUSE`（=10）发送后，朗读「播放中 → 已暂停」，
再发一次恢复「播放中」——`onPause` / `onPlay` 双向生效。锁屏卡片未单独截图验证（见 10.4）。

### 10.3 这轮修掉的两个真缺陷

1. **切音色不生效**：`speakOnce` 用 `person !== this.person` 判断是否重建实例，而 `setPerson()`
   已经把 `this.person` 改成新值，条件永远为假 → 一直用旧音色合成。
   真机证据：切到男声后试听，系统日志仍是 `person=13`。改为记录 `enginePerson`
   （实例**实际创建时**用的音色）再比对，释放后置 0。
2. **第二次 `listVoices` 返回空**：`requestId` 写死 `query1`，系统要求同实例内唯一。
   表现为下载完成后刷新列表变成「没查到系统音色」。改为自增 `list${seq}`。

另外按真机实际值修正状态判断：系统返回的是 **`INSTALLED` / `GA`**（文档写的是 '0'/'1'），
`isReady()` 按 `INSTALLED`（兼容 '1'）白名单判断，否则 21/8 会被误判为「已下载」，
点选后合成直接报 `HyVoiceSynthesizer error: Invalid relative path`。

### 10.4 仍未验 / 未做

- **锁屏卡片外观**：本轮用媒体键证明了播控链路，但没截到锁屏/控制中心的媒体卡片
  （自动化下拉手势会把应用切到后台）。
- ~~**后台持续播放**：切后台/锁屏后长时间不断播，需要单独做一次长时观察。~~ → 已于 §11 验证通过。
- **英文音色 8（Laura）**：UI 已能下载，但未实际下载验证。

---

## 11. 页内朗读改造 + 锁屏后台长播（2026-12-01 09:10–09:25）

### 11.1 阅读页内朗读（不跳独立页）
- `ReaderPage.openReadAloud()` 不再 `router.pushUrl('pages/ReadAloudPage')`，改为本页创建
  `ReadAloudSession`；新增 `aloudPlaying / aloudPanelOpen / aloudText / aloudError` 与 FAB 位置状态。
- 可拖动浮动朗读按钮（FAB），点击展开控制条 `⏮ / ❙❙|▶ / ⏭ / ⚙`；⚙ 跳 `TtsEnginePage` 朗读设置。
- `paragraphView()` 对 `isAloudParagraph()` 命中的段落加下划线，`onPositionCb` 跟读自动翻页
  （翻页后 `yOffset:0` 修半截错位）。
- 两处 ArkUI 坑：`@Builder` 值参不刷新 → 控制条传 `kind`、内部读 `this.aloudPlaying`；
  拖拽结束补发 click → `onActionEnd/onActionCancel` 记 `fabDragEndAt`，300ms 内忽略 `onClick`。
- `AppSlider` 拖动时若布局被播放态刷新改变会中断 → 固定当前段卡片高度；加拖动诊断日志。

### 11.2 锁屏后台长播（长时任务保活）
- 现象：只声明 `module.json5` 的 `backgroundModes:["audioPlayback"]` **不够**，熄屏约 30s 后
  系统按 `FROZEN_BY_SILENT_PLAYBACK` 冻结，朗读停住。
- 方案：`MediaSessionBridge.start()` 在 AVSession 激活**之后**申请
  `backgroundTaskManager.startBackgroundRunning(context, AUDIO_PLAYBACK, wantAgent)`；
  `destroy()` 里先 `stopBackgroundRunning` 再 deactivate。失败只降级记 `lastError()`。
- 编译坑：`WantAgent` 是 `@ohos.wantAgent` **模块顶层导出**类型，不是 `wantAgent` 命名空间成员，
  写 `wantAgent.WantAgent` 报 10505001 → 直接用 `getWantAgent()` 的推断类型，去掉强转。
  另 `ReadAloudPage` 曾残留一个孤立 `@Builder`（顶栏 builder 方法体被误删），导致重复修饰报错 → 删除。

### 11.3 真机验证（Pura 70 Pro / OH 7.0.0.111 / API26）
- 朗读启动：阅读页 tap 中部唤起菜单 → tap 右下「朗读」→ 显示「正在朗读」+ 暂停❙❙，全在页内。
- **长时任务申请成功**：`StartBackgroundRunningSubmit ... background task mode: 2`（AUDIO_PLAYBACK）、
  `continuousTaskId: 116`、`StartBackgroundRunningExecuteCB ... notification 21`。
- **锁屏长播通过**（核心）：熄屏后等 40s+（超原 30s 阈值）——
  - 无 `FROZEN_BY_SILENT_PLAYBACK` 真正执行；只有 `DOZE_BY_SILENT_PLAYBACK` 且带
    `ERR_HAS_CONTINUOUS_TASK`（因持长时任务跳过 doze），freeze unit `S_0` 表示未冻结。
  - TTS 熄屏后约 1.5min 仍 `onData` + `synthesis complete`（`requestId: legado14`, `person:13`）。
  - 应用进程 `S<`（正常睡眠非冻结）；亮屏后仍「正在朗读」+❙❙，无缝继续。
- **释放**：离开朗读页 → `remove continuous task success, taskId: 116`，不留后台通知。
- 包：签名包 18273814 bytes / 09:20:42，装机 updateTime 1796088049382（09:20:49）。
- commit：`2e5ca76`（代码），本文件为对应文档。

### 11.4 修复：跨页划线不及时 / 跟读翻页错位（09:27–09:40，commit `615825c`）
- 现象：朗读时段落跨页，划线慢半拍、有时不出现，翻页跟不上。
- 根因：
  1. `followAloudPosition` 用 `spoken` 文本反查段落 + `charPosOfParagraph`（段首位置）算页号。
     分页器按高度**切开段落**，段首还在上一页时算出的页号==当前页 → 直接 return 不翻页。
  2. `isAloudParagraph` 用 `paragraph.indexOf(spoken)` 文本包含判断；切分后的单页片段不含
     完整朗读句（句子可能跨段含 `\n`），匹配失败 → 划线不出现。
- 修复：
  - 翻页改用 `position.start`（SpeechSplitter 章内偏移，与分页每段 `length+1` 坐标系一致）
    直接喂 `pageIndexAtCharPos`；删掉 `aloudParagraphIndex`/`charPosOfParagraph`/`isAloudParagraph`。
  - 新增 `pageSegRanges`：`repaginate` 后以 `paragraphs.join('\n')` 为标尺、游标顺序 `indexOf`，
    生成每页每片段的章内 `[start,end)`；`isAloudRange()` 与朗读区间求交判断划线，不受切分影响。
  - `@State aloudStart/aloudEnd` 驱动划线刷新，开播/停止清区间。
  - ArkUI 坑：ForEach itemGenerator 内不能写 `const` → 区间取值封装成 `segRangeAt()` 内联调用。
- **实测（真机）**：诊断日志 `[ALOUD-POS]`/`[ALOUD-FOLLOW]` 显示
  `start=303 targetPage=1 curPage=0`（旧逻辑此处不翻）→ `start=363 curPage=1` 确认翻页；
  `start=848 targetPage=3 curPage=2` → `start=898 curPage=3`。三张截图确认跨段/跨页/跨章
  下划线均正确显示，翻页后命中片段数 `hits>=1`（仅翻页间隙 1 帧 `hits=0`，async 时序无感）。
  长时任务释放正常、无崩溃。诊断日志保留（info 级）。

### 11.5 去 HTML 标签 + 音量滑块补回（09:50–09:56，commit `b7afbce`）
- **朗读念出 `<br><br>`（BRBR）**：根因是 `ReaderChapterSource.loadChapter()` 用
  `loadRawContent()` 拿原始 HTML 直接喂 `SpeechSplitter`（其契约要求"已去 HTML"），
  而阅读页走 `produceParagraphs()` 清洗过，所以页面看不到标签、TTS 却念出来。
  修法：新增 `ReadBookViewModel.processedContentOfChapter()`（只读、不改进度），
  复用同一条 produceParagraphs 链；既去标签，又保证章内偏移与页面段落坐标系一致
  （否则 §11.4 的划线会错位）。缓存 key 含 `textSignature`，文本变了旧音频自动失效。
- **页内控制条音量丢失**：页内朗读改造时只搬了语速滑块、漏了音量。补回 `aloudVolume`
  状态 + `onAloudVolumeChange()`（0~1 立即生效，`session.setVolume`），开播时恢复上次值；
  控制条高度 150→210vp。
- **实测（真机）**：`[ALOUD-POS]` 日志文本均为纯中文（如「宋排长和邱排长两人联手…」），
  HTML 标签残留计数 **0**；控制条出现「语速 1.0x / 音量 100%」，点音量轨道中部
  → 50% 响应正常；进程已按收尾规则 `aa force-stop`。

### 11.6 V-8 回补：页内控制条定时关闭 + 上下章（10:00–10:04，commit `77dd069`）
- 背景：V-8 的定时/上下章实现只在旧独立朗读页 `ReadAloudPage`，页内朗读改造后用户不可达
  （不是"没验"，是功能被隔离）。本次移植回 ReaderPage 控制条。
- 实现：控制条加「上一章 / 定时 / 下一章」行；定时面板 15/30/60 分 + 本章后停 + 取消；
  `listener.onChapterEndCb` 在本章后停模式下播完即 pause（控制器进下一章前回调）；
  分钟模式 `setInterval` 倒计时跳秒、到点只暂停不退出；`switchAloudChapter` 复用
  `session.start(engine,target,0,...)` 定位新章，成功后 `loadChapter + afterChapterLoaded`
  让阅读区/下划线跟随；`stopReadAloud`/开播/离页统一清定时器；控制条高度按面板展开动态。
- **实测**：定时面板正常展开；15 分倒计时 `14:55→14:50` 跳秒；取消生效；下一章 18→19
  章（68.0%→72.0%）且继续朗读；切章后长时任务正常释放（taskId 133）。

---

## 12. 导入导出推广 + 书源并发率（2026-12-01 10:10–10:40）

### 12.1 替换规则：副本模式 + 在线导入（commit `8266162`）
- **同名处理**：`ReplaceRuleIO` 新增 `ReplaceRuleMergeMode`（`OVERWRITE/SKIP/DUPLICATE`）、
  `ReplaceRuleImportItem.targetName`、`makeCopyRuleName()`（`base(副本)`、`base(副本2)`…）；
  `buildImportPreview()` 增 mode 参数。VM 侧 `setImportMode()` / `pendingImportRules` /
  `withName()`（逐字段复制，ArkTS 禁 `Object.assign`），`applyImport()` 支持副本/跳过。
  预览面板加「同名处理」Chip，状态标签支持「副本」色。
- **在线导入**：导入预览面板加 URL 输入弹层，`HttpClient.get()` 拉取后复用
  `vm.previewImportText()`，校验 `http(s)://` 前缀、非空响应。
- **验证**：`replace_rule_io_test.js` 新增副本/跳过/命名冲突组，**57/57 通过**。

### 12.2 推广导入导出到字典 / TXT 目录 / 高亮标签 / 订阅源（commit `d5a79ce`）
- 新建 `SmallRuleIO.ets`：三类小规则的 `toJson/parseJson` 纯函数；接受裸数组或
  `{rules:[...]}`，坏项跳过并记 `skipped`，不沿用导出机主键 id。
- 三个规则页 topBar 加「导入」「导出」，走 `DocumentViewPicker`，逐条落库后刷新 VM。
- 订阅源管理页加「导出」，复用 `vm.exportJson(true)`，默认文件名
  `rss_sources_<timestamp>.json`。
- **验证**：`small_rule_io_test.js` **23/23 通过**。

### 12.3 书源 `concurrentRate` 调度修复（commit `b94df1e`）
- **根因**：`BaseSource.getConcurrentRate/updateConcurrentRate` 只维护 Map，生产请求
  链路没有任何地方按它调度——书源里设的并发率形同虚设（死码扫描发现的真缺口）。
- **修法**：
  - `HttpClient`：新增 `parseConcurrentRate("limit/intervalMs")`（非法返回 null 用默认），
    `HttpRequest.concurrentRate` + `setConcurrentRate()`，`request()` 里对 bucketKey 应用
    `limiter.setRateFor()`。
  - `Semaphore.LimitBucket` 增 `customLimit/customInterval`；`DomainLimiter.setRateFor()`
    按 key resize 信号量；`setBucketLimit()` 跳过自定义桶；`waitMinInterval()` 优先用该
    key 自定义间隔。
  - `AnalyzeUrl`：params 增 `concurrentRate`，`concurrentFromSourceJson()` 从 sourceJson
    自动提取 `concurrentRate` + `bookSourceUrl`（作限流 key），免去每个调用点改签名；
    `toRequest()` 下发 `req.setConcurrentRate()`。
  - 接入点：搜索（SearchViewModel）、发现（ExploreBooksViewModel）、详情
    （BookInfoViewModel）、正文预取（ReadBookViewModel，用短超时 + 按书源限流）。
- **验证**：`concurrent_rate_test.js` **16/16 通过**（用 `Module._load` 拦截 `@kit.*`，
  因为 `loadEts()` 对非相对 spec 直接 `require()`）；`assembleHap` BUILD SUCCESSFUL。

### 12.4 仍需真机验证（本批）
1. 替换规则导入预览：副本/跳过/覆盖三态、URL 拉取预览、落库结果。
2. 字典/TXT 目录/高亮标签导入导出、订阅源导出。
3. 书源 `concurrentRate` 在真实搜索/正文预取链路的限流效果（并发压测）。
4. （沿用 §11.5/§11.6 未验项：英文音色 8 Laura 下载、锁屏媒体卡片外观截图。）

---

## 13. 书源在线体检 + 拖拽排序（2026-12-01 10:40–11:20，commit `1b74495`）

### 13.1 在线体检：6 项真发请求探测（P2-8）
- **新增** `service/OnlineSourceChecker.ets`，与 `backup/BookSourceChecker.ets`（离线静态字段校验）
  分工明确：前者判「现在还能不能搜到书/抓到正文」，后者判「规则填得对不对」。
- **配置**：`timeoutSeconds`（默认 15）、`threadCount`（默认 4）、`quickMode`（默认开）、
  `keyword`（默认「斗破」）、`limit`（默认 20）+ 6 个开关
  （`domain` 默认关，`search/discovery/info/category/content` 默认开）；
  `load()/save()` 走 `PrefsSettingsStore`，配置落盘下次沿用。
- **6 项判定**：域名可达 / searchUrl→bookList 命中 / exploreUrl 各分类命中 /
  搜索首条→详情书名 / 发现分类规则 bookUrl+name / 目录首章→content 字数。
  每项独立 try/catch，结果 `pass/fail`，失败原因截断到 80 字。
- **复用生产链**：`AnalyzeUrl.parse()+send()` → `AnalyzeRule` 求值（与 `SourceSelfCheck`
  同一口径），`@js:` 规则、相对地址补全、书源 `concurrentRate` 全部生效；
  搜索/详情中间结果缓存在 `ChainContext`，info/content 不重复请求。
- **调度**：`quickMode` 时 domain/search/discovery/category 并发；关闭则严格串行；
  info/content 有依赖链始终串行；`threadCount` 用 `Semaphore` 限制同时跑的书源数；
  `cancel()` 在当前源跑完、下一个源开始前生效。
- **UI**：书源管理页顶栏「更多」→「在线体检」，浮层内可调参数、切 6 项开关、
  实时进度（`done/total`）、逐源结果行（`✓/✗` 标记 + 首个失败原因）、取消。
- **验证**：`assembleHap` BUILD SUCCESSFUL；`online_check_test.js` **45/45 通过**
  （配置/汇总/domain HTTP 判定/缺规则失败分支/取消/批量并发）。

### 13.2 拖拽排序
- **把手**：仅 `SourceSortMode.CUSTOM_ORDER` 且非多选态时出现「≡」，长按把手触发
  `onDragStart`，行本体 `onDrop` 接收；与行本体 400ms 长按进多选互不干扰。
- **落库**：VM 新增 `moveSourceTo(fromUrl,toUrl)`，复用 `renumberByVisibleOrder()`
  把可见顺序整批写 `customOrder`（一次事务），任意位置移动而非只能相邻交换。
- **顺带修复既有 bug**：`moveOrder()/moveEdge()` 成功后没有 `syncRows()`，
  VM 换了 `rows` 但 `LazyForEach` 只认 `rowSource` → 列表不刷新。已补上。
- **验证**：`book_source_viewmodel_test.js` 新增 [7b] 组 **12 条断言**
  （末行拖首行/中间互换/customOrder 落库/落库次数/自拖与不存在源）；
  全量 421 通过 / 1 失败（既有拼音排序环境差异，与本次无关）。

### 13.3 待真机验证（本批）
1. 「更多 → 在线体检」浮层：6 项开关/参数输入是否即时生效、进度跳数、取消是否及时停。
2. 真实书源跑 6 项：搜索/发现/详情/分类/正文是否各自给出正确 `✓/✗`，失败原因是否能定位。
3. 手动顺序模式下拖把手：落点是否准确、松手后列表是否刷新、重启后顺序是否保留。
4. 拖拽把手与长按进多选是否互不误触。
5. （设备当前未连接：`hdc list targets` 为空；接入后按 §0 流程签名装包再验。）

---

## 14. P3 大件批量落地（2026-12-01 11:20–12:10）

本轮把 §4.3 的 6 项 P3 大件全部落地为代码（真机手感/联网效果仍按 §4.3 表备注待验）。
统一判据：`assembleHap` BUILD SUCCESSFUL；各批次单测见下。

### 14.1 云 TTS 引擎与音色池导入导出（commit `5dad04c`）
- 新增 `viewmodel/CloudTtsIo.ets`：纯函数，导出 `legado-cloud-tts` v1 格式；
  **密钥 apiKey/secretKey 一律不写进导出文件**，导入时同 id 覆盖保留本机原有密钥。
- `CloudTtsEnginesPage` 顶栏加「导入」「导出」，走 `DocumentViewPicker`；
  读取用 `fs.statSync + readSync + new Uint8Array(buf.slice(0,readLen))` 再解码。
- 验证：`cloud_tts_io_test.js` **30/30 通过**（密钥不外泄/坏项跳过/裸数组/往返）。

### 14.2 阅读记录三视图（commit `409e593`）
- `ReadRecordViewModel` 三常量 `VIEW_BOOK/DAY/SESSION` + `setViewMode()` +
  `rebuildDayRowsOf()/rebuildSessionRowsOf()/rebuildDayRows()/rebuildSessionRows()`，
  基于 `readRecord`（按书）/ `readRecordDetail`（按天）/ `readRecordSession`（按会话）三张表。
- `ReadRecordPage` 顶栏三视图切换条；按天视图点击不跳书，按书/按会话可跳阅读页；
  多选 checkbox 只在按书视图出现。
- 验证：`read_record_viewmodel_test.js` **43/43 通过**（行模型/按天聚合/按会话聚合/切换/空数据）。

### 14.3 阅读器底栏「更多」菜单 + AI 阅读上下文（commit `4d2d107`）
- `ReaderPage` 底栏加 `TOOL_MORE`，`bindMenu` 三项：AI 对话（带当前章节）/
  书源调试 / 阅读概览。
- AI 上下文：跳转时把 `bookUrl/bookName/bookAuthor/chapterIndex/chapterTitle` 带给
  `AiChatPage`，VM 的 `setReadingContext()` 注入为 `system` 消息（不落库），
  `withReadingContext()` 前置到历史；无上下文时行为完全不变。
- 验证：`ai_reading_context_test.js` **20/20 通过**（默认无上下文/注入/作者章节缺省/仅 url）。

### 14.4 段评气泡包 ZIP 导入导出（commit `d162643`）
- `service/BubblePackageManager.ets`：包名只允许 `[A-Za-z0-9_-]`，拒绝路径穿越；
  每包必须有合法 `style.json`；先解到 staging，全部校验通过再替换正式目录。
  `zlib.compressFile/decompressFile` 打包解包，删除走 `FileUtils.deletePath(path,true)`。
- `SettingsBubblePage` 加「导入/导出气泡包 ZIP」按钮。
- 验证：`bubble_package_test.js` **16/16 通过**（包名安全 + 清单校验）。

### 14.5 书源/订阅源编辑页分段 + 调试/登录/变量菜单（commit `03ed5a5`）
- `BookSourceEditPage` 由单页平铺改为基础/规则/高级分段，顶栏「更多」含
  调试此源 / 登录 / 变量；变量写入 `SourceVariableStore.of(sourceUrl).set()`。
- `RssSourceEditPage` 分基本/发现/条目/正文，顶栏更多含调试/登录。
- 路由把 `sourceUrl/sourceKey` 传给调试/登录页（目标页是否已消费参数见 §14.8 待办）。

### 14.6 AI 回复前端分段显示（commit `1548823`）
- 底层 `provider.chat()` 仍是一次返回完整 body，**不伪装真流式**：VM 把落库后的
  助手气泡文本逐帧展开（`streamReply()` ~40 帧 / 30ms），停止生成时
  `finishStream()` 清定时器并补全为完整文本，不落半截、不丢内容。
- 验证：`ai_stream_display_test.js` **19/19 通过**（分段递增/只改目标气泡/补全/空文本/幂等）。

### 14.7 AI 工具调用确认全链路（commit `0522e28`）
对齐上游 `AiToolRepository` 的 function calling + `confirmationRequiredTools`（8 个写入类需确认）：
- **`ai/AiToolCalling.ets`**（新）：工具模型/名常量/确认判定/`tool_calls` 解析
  （标准/扁平/字符串/脏数据）/ tools 序列化/实参摘要。零网络依赖。
- **`ai/AiProvider.ets`**：`ChatRequest.tools` + `ChatResponse.toolCalls`；
  `jsonMessages` 支持 `role:'tool'`（带 `tool_call_id`）与 assistant `tool_calls` 回灌；
  非流式与 SSE 分片（按 index 归并 name/arguments 片段）都解析 `tool_calls`；
  有工具调用时 text 为空不再误报「空内容」。
- **`ai/AiToolExecutor.ets`**（新）：把 **7 个本工程已接 DAO 的工具**分派到真实实现——
  `search_books`/`get_book_detail`（BookDao）、`get_reading_stats`（ReadRecordDao）、
  `search_bookmarks`（BookmarkDao）、`list_book_chapters`（BookChapterDao）、
  `get_chapter_content`（ChapterCache，不联网）、`save_ai_artifact`（写入 ai_artifacts 表）。
  **诚实标注**：上游另外 15 个工具（章节窗口/人物图谱/记忆等）需额外 DAO，
  不加入 `availableTools()` → 模型看不到，就不会点到执行不了的工具。
- **`AiChatViewModel`**：两轮编排——第一轮模型返回 tool_calls 后，只读工具立即执行，
  写入工具放 `pendingTools` 挂起（`awaitingToolConfirm`）；用户「允许」→
  `confirmTools()` 执行写入， 「拒绝」→ `rejectTools()` 回灌拒绝信息；
  第二轮把 assistant tool_calls + 每条 tool 结果按 OpenAI 协议回灌模型生成最终回复。
  停止生成/切会话时 `cancelPendingTools()` 丢弃挂起，**未确认绝不写库**。
- **`AiChatPage`**：消息列表加确认卡片（工具名 + 实参摘要 + 拒绝/允许），
  挂起时发送按钮提示先处理确认，避免两轮请求交错。
- 验证：`prompt_builder_test` 350 + `ai_provider_test` 246 + `chat_session_test` 139 +
  `ai_tool_calling_test` **66/66** + `ai_tool_flow_test` **33/33**（全部 0 失败）；
  `assembleHap` BUILD SUCCESSFUL。

### 14.8 待真机验证 / 后续待办（本批）
1. 云 TTS 导入导出选择器：密钥保留策略在真机文件权限下是否如预期。
2. 阅读记录三视图切换、按天点击行为、多选 checkbox 显隐。
3. 阅读器「更多」三项跳转；AI 对话页顶部阅读上下文提示是否正确显示。
4. 气泡包 ZIP 导入：路径穿越包/缺 style.json 包是否被正确拒绝；合法包是否生效。
5. 编辑页分段与更多菜单（调试/登录/变量）跳转；**确认 `SourceDebugPage`/`SourceLoginPage`
   是否真正消费 `sourceUrl/sourceKey` 路由参数**（§14.5 遗留，未消费则补）。
6. AI 工具调用真机端：配一个支持 function calling 的模型，实测只读工具查书架、
   写入工具确认卡片、拒绝路径；`hdc list targets` 当前为空，接入后按 §0 签名装包。
7. 全量单测曾有的 3 个既有失败（拼音排序 ×2、缺 DejaVuSerif-Bold.ttf ×1）与本批无关。

---

## 15. §14.8 真机验收记录（2026-12-01 14:20–14:55）

**环境**：Windows 开发机；设备 `4DT0224C18033421` / HBN-AL00 / HarmonyOS 7.0.0.111 / API 26。
**被测包**：本轮 4 个提交（`1548823`/`0522e28`/`621fa1b` + 现场修复 `e52baac`）构建后签名装包，
`hdc install -r` 成功，updateTime `1796107448186`（14:44）。
**签名口径（Windows 实测，覆盖 §0 的 Linux 路径）**：
- JDK `D:/HarmonyOS/jdk-17.0.2/bin/java.exe`，工具 `D:/HarmonyOS/DevEcoStudio/sdk/default/openharmony/toolchains/lib/hap-sign-tool.jar`
- `sign-app -mode localSign -keyAlias xiaobai -appCertFile signing/xiaobai-debug.cer
  -profileFile signing/com_hermes_legado.p7b -keystoreFile signing/rebuilt.p12
  -signAlg SHA256withECDSA -compatibleVersion 26 -signCode 1 -profileSigned 1`
- 坑：Git Bash 下 `hdc install` 传 `/d:/...` 会被拼成 `C:/.../D:/...`，**必须用相对路径**装包。

### 15.1 逐项结果

| §14.8 项 | 实机结果 | 依据 |
|---|---|---|
| 1 云 TTS 导入导出 | **入口/权限通过；密钥策略靠单测** | 语音设置→云引擎→「导入/导出」按钮在；点导出拉起系统保存选择器（默认 Download），文件权限正常。设备 0 个云引擎，密钥不外泄由 `cloud_tts_io_test.js` 30/30 覆盖。 |
| 2 阅读记录三视图 | **通过** | 按书 2 条/按天 3 条/按会话 47 条，切换条高亮正确；按天行显示「N 本书·N 字」；多选进「完成」态后按天视图**无** checkbox（只有按书有）；按书点击跳阅读页（第19章）；按天点击出 toast「按天视图不直接跳书…」且不跳。 |
| 3 更多菜单 + AI 上下文 | **通过** | 阅读器底栏「更多」三项全在；「AI 对话（带当前章节）」→新对话页顶显示「阅读上下文：《抗日之中国军魂》· 第19章 技惊四座」；「书源调试」→规则调试页（书源/订阅源 Tab + 3754 源）；「阅读概览」→统计页（累计时长/本数/今日/排行）。 |
| 4 气泡包 ZIP | **入口/权限通过；安全靠单测** | 设置搜索「气泡」→段评气泡包页，顶部「导入/导出气泡包 ZIP」在；点导出拉起系统保存选择器。路径穿越/缺 style.json 拒绝由 `bubble_package_test.js` 16/16 覆盖。 |
| 5 编辑页分段 + 菜单 + 参数消费 | **分段/菜单通过；参数消费修复后构建通过** | 新建书源页「基础/规则/高级」三段 Tab 切换正常，字段分组正确；顶栏「更多」含调试此书源/登录/变量三项；规则调试页 `type='book'` 参数生效。 §14.5 遗留确认：**原代码两页只读 `type`、不消费 `sourceUrl`/`sourceKey`** → 已补（commit `e52baac`，Debug 按 URL 预选、Login 把目标源置顶），assembleHap 成功。 |
| 6 AI 工具调用 | **真机环境不具备，未实测** | 设备 AI 对话页显示「尚未配置 AI 服务商」，无 API key 无法跑 function calling。协议层 66 + 编排 33 单测全过；待配支持工具调用的模型后按 §14.8-6 补测。 |

### 15.2 本轮发现并修复
- **§14.5 遗留（真机静态确认）**：`SourceDebugPage`/`SourceLoginPage` 未消费编辑页传来的
  `sourceUrl`/`sourceKey`，调试/登录要用户重选源。已补并重新构建签名装包（commit `e52baac`）。

### 15.3 遗留待办（真机）
- AI 工具调用需在设备上配一个支持 function calling 的模型（服务商 + API key），实测只读工具查书架、
  写入工具确认卡片、拒绝路径、未确认不写库。
- 云 TTS 密钥保留需造一个带 apiKey 的引擎，导出后核对文件里无密钥、导入覆盖后密钥仍在（单测已覆盖，真机补验）。
- 气泡包导入拒绝路径需造恶意 ZIP（路径穿越包 / 缺 style.json）推到设备实测（单测已覆盖，真机补验）。
- 阅读概览「最近 0 天 + 最近没有阅读记录」但排行有数据——统计口径小瑕疵，非本批改动，另行跟进。

---

## 16. 阅读页栏位收缩 + 朗读条贴底栏：真机验收（2026-12-02 10:40–10:55）

**被测包**：`3a5d29a` + 现场修复（FAB 点击语义）构建签名，`hdc install -r` 成功，
设备 `4DT0224C18033421` / HBN-AL00 / HarmonyOS 7.0.0.111，updateTime `1796179880077`。

### 16.1 签名装包口径（覆盖 §0 的 Linux 路径）

**关键**：§0 / §4.1 记录的 `signing/com_hermes_legado.p7b` 绑定旧包名 `com.hermes.legado`，
当前应用是 `com.wyf.legado`，用它签名装机必失败。设备日志证据：

```
CheckBundleName failed provisionBundleName:com.hermes.legado, bundleName:com.wyf.legado
error: 9568329 MSG_ERR_INSTALL_FAILED_BUNDLE_SIGNATURE_VERIFICATION_FAILURE
```

**正确做法**（用户 12-02 提供）：DevEco 自动签名材料在
`C:\Users\hananyinong\.ohos\config\default_legado-harmony_<hash>={.p7b,.cer,.p12}`，
其 profile 绑定 `com.wyf.legado` + 当前设备 UDID `C58EFEE5...D554`，匹配。`build-profile.json5`
里的 `signingConfigs` 已含这套材料（口令为 hvigor 加密串，不能手工传给 hap-sign-tool）。

装包步骤：
1. 临时在 `build-profile.json5` 的 `products[0]` 加 `"signingConfig": "default"`
   （只定义 signingConfigs 不会被 product 引用，hvigor 会报 `No signingConfig found`）
2. `DEVECO_SDK_HOME='D:\HarmonyOS\DevEcoStudio\sdk' <DevEcoStudio>/tools/hvigor/bin/hvigorw.bat assembleHap --mode module -p product=default`
3. `hdc install -r entry/build/default/outputs/default/entry-default-signed.hap`（**必须相对路径**）
4. 构建后把临时加的 `signingConfig` 引用删掉，保留用户原有的 signingConfigs 配置

手工 `hap-sign-tool sign-app` 用 `signing/` 下的旧材料会装机失败，不要再走那条路。

### 16.2 逐项结果

| 验收项 | 实机结果 | 证据 |
|---|---|---|
| 朗读条贴底栏 + 菜单让位 | **通过** | 菜单展开时控制条在 y≈1407–2300、FAB 在 y≈2226；菜单收起后控制条整体下移到 y≈1609–2300，整条让出底栏面板。截图 `reader-aloud-on.png` / `reader-menu.png`。 |
| 连翻收缩 | **通过，多次复现** | 朗读中连续翻 2 页后，展开面板（语速/音量/上一章/定时/下一章）收成一条「正在朗读 · 1.0x」，`animateTo` 500ms。截图 `reader-shrunk-after-flip.png`。宽屏跳过由纯逻辑单测覆盖。 |
| 拖拽保留偏移 | **通过** | FAB 从 (1116,2280) 拖到 (600,1400) 后落到 (1109,1632)：纵向跟手、clamp 生效，控件没被夹回旧的中部锚点 `height*0.62`，仍在可视区。截图 `reader-after-drag.png`。 |
| 收缩态点 FAB 展开 | **修复后构建通过；真机被朗读生命周期干扰未稳定复现** | 见 §16.3。 |

### 16.3 现场发现并修复的 bug

**收缩态点 FAB 会把控制条整个关掉**（真机复现，非测试误报）：
收缩时只设 `aloudBarCollapsed = true`，`aloudPanelOpen` 仍为 true；原 FAB 的
`this.aloudPanelOpen = !this.aloudPanelOpen` 取反后变成 false，控制条按
`if (this.aloudPanelOpen) { this.aloudControlBar() }` 条件整块消失，与注释「点 FAB 展开」相反。

修复（`ReaderPage.ets` FAB onClick）：改为无条件 `aloudPanelOpen = true; aloudBarCollapsed = false; shrinkDecision.reset()`，
不再取反。补静态断言 4 条（`reader_aloud_bar_test.js` §8），修复后 73/73 通过。

真机复验的干扰因素：被测书章节短、语速曾被调到 2.0x，朗读在测试操作期间自然读到章末，
`aloudActive` 变 false 导致 FAB/控制条消失，与「点 FAB 关掉」现象混淆。日志侧确认过
FAB 点击落到正文翻页层（`[TURN] tap zone=2`）与朗读章末停止是两条独立路径。
**建议后续用长章节 + 1.0x 语速补一轮稳定复验**，判定标准：收缩态点 FAB 后语速/音量/定时三项重新出现。

### 16.4 测试与构建

- `reader_bar_layout_test.js` 47/47、`reader_aloud_bar_test.js` 73/73
- 全量 86 文件 / 6245 通过 / 4 失败 —— 回到拉取后的既有基线（拼音序 ×2、Linux 字体路径 ×1、书源页排版 ×1），本轮零新增回归
- `assembleHap` BUILD SUCCESSFUL（带自动签名）

### 16.5 证据截图

11 张真机截图存于仓库外：`D:\HarmonyOS\Workspace\verify-evidence\legado-harmony-20261202\`
（reader-initial / reader-menu / reader-aloud-on / reader-shrunk-after-flip / reader-after-drag 等）。

---

## 17. 朗读控制条图标与 FAB 收起/展开（2026-12-02 第二轮真机）

### 17.1 用户报告

1. 浮动按钮点不动了：不能再收起/展开朗读控制条。
2. 图标显示错误：下一首图标过小且没有居中，要求全面审查。

### 17.2 根因与修复

**问题 1：FAB 退化成"只能展开"**
§16 的修复把 FAB onClick 改成了无条件 `panelOpen = true; collapsed = false`，
解决了误关，却丢掉了用户要的收起能力。改为三态分支：

| 当前态 | 点 FAB 后 |
|---|---|
| 关闭态 `panelOpen=false` | 打开并展开 |
| 收缩态 `collapsed=true`（panelOpen 仍为 true） | 展开（**不能**取反 panelOpen） |
| 展开态 | 收成一条（不是关闭，FAB 还在才可再展开） |

三态都 `shrinkDecision.reset()`，避免刚展开就被连翻收走。

**问题 2：Path 兜底图标尺寸/位置错**
`HarmonyIcon.ets` 的 Path 分支把 24×24 的 commands 画在只有 `iconSize`(16~20vp)
宽高的组件里，`skip_next` 缩成几个 vp 的小点、`expand_less` 变成横杠，
`drag_handle` 三条横线只剩一条。原注释称这四个 Material 名"在 HarmonyOS 7
符号资源里不保证存在"——查 `DevEcoStudio/sdk/.../id_defined.json`（4042 个符号）
确认 HarmonyOS **原生命名**确实有，改走 SymbolGlyph：

| HIcon name | 映射的 sys.symbol |
|---|---|
| `skip_previous` | `backward_end_fill` |
| `skip_next` | `forward_end_fill` |
| `expand_more` | `chevron_down` |
| `expand_less` | `chevron_up` |
| `drag_handle` | `line_3_horizontal` |

ICON_PATHS 里的路径保留作兜底，但不再被这五个名字使用。

### 17.3 真机逐项结果（设备 4DT0224C18033421）

| 项 | 结果 |
|---|---|
| 图标外观 | **通过**——上一首/下一首是清晰的三角+竖线且居中，拖拽把手三条横线、收起箭头为 `⌃`、关闭叉号均正常。截图 `icon-before.png`（修复前：小点/横杠）→ `icon-after.png`（修复后） |
| 展开态点 FAB | **通过**——控制条从「已暂停 + 语速/音量」收成「已暂停」一条 |
| 收缩态点 FAB | **通过**——再点一次恢复完整控制条（语速/音量重现） |
| 关闭态点 FAB | **不适用**——`stopReadAloud()` 会同时隐藏 FAB，UI 上不存在"关闭态还能点 FAB"，重开须走底栏「朗读」 |

**重要认知纠正**：§16 真机验收中"点 FAB 后控制条消失"的判定是**坐标误判**。
细条态标题栏有两个 32vp 按钮：收起 `(988,2280)`、关闭 `(1116,2280)`，
FAB 实际在 `(1111,2513)`。当时点的 `(1116,2280)` 是**关闭按钮**，不是 FAB。
§16 对"取反 panelOpen 会误关"的代码分析成立（真 FAB 确实会触发），
但那次真机现象并非由它造成。本次先用暂停态消除朗读生命周期干扰，再按
动态 dump 定位真 FAB，才拿到稳定结论。

### 17.4 测试与构建

- `reader_aloud_bar_test.js` **87/87**：新增 SDK 符号清单核对（五个映射目标必须在
  `id_defined.json` 中存在）、FAB 三态分支断言（禁止取反 panelOpen、禁止直接关闭）
- `reader_bar_layout_test.js` 47/47；全量 86 文件 / 6259 通过 / 4 失败
  —— 仍是拉取时的既有基线，零新增回归
- 带自动签名 `assembleHap` BUILD SUCCESSFUL；装机 updateTime `1796180681508`

### 17.5 证据截图

`D:\HarmonyOS\Workspace\verify-evidence\legado-harmony-20261202\`：
`icon-before.png`、`icon-after.png`、`fab-toggle-after.png`、`fab-reopen.png`。

---

## 18. 全项目 HarmonyOS Symbol 图标统一 + 控制条按钮风格（2026-12-02 第三轮）

### 18.1 用户报告

1. 朗读控制条的下一段、暂停等按钮有深色圆底，与其他按钮风格不一致。
2. 系统检查是否所有图标使用 HarmonyOS Symbol，没有的全部转换。

### 18.2 控制条按钮风格

`aloudBarButton` 去掉 `.borderRadius()` + `.backgroundColor(dividerColor, 0.9)`，
与标题栏收起/关闭按钮、更多菜单行保持一致（裸图标）。Stack 保留 44vp 尺寸作点击热区。

### 18.3 全项目图标盘点与转换

盘点 233 个 ets 文件，发现三类非 Symbol 图标来源：
- HIcon 的 Path 兜底：唯一缺口 `mail` → 补 `envelope` 映射
- 直接 Unicode 字形塞进 `Text`（含 `\uXXXX` 转义写法，约 50 处）：全部改为 `HIcon`
- 文案内嵌符号：星级改 HIcon ForEach；输入动画三点改 `ellipsis_circle`；
  `MenuItem.content` 只接受 string 的选中勾保留（系统组件限制，非独立图标）

新增 44 个 Symbol 映射，全部在 `DevEcoStudio/sdk/.../id_defined.json`（4042 符号）
中逐一核实存在。典型映射：`\u2699→gearshape`、`\u25B6→play_fill`、`\u25C7→bookmark`、
`↑/↓→arrow_up/arrow_down`、`\u203A→chevron_right`、`✕/\u2715→xmark`。

**修正记录**：首轮批量替换用正则截断 `fontColor(this.colors.primary)` 的嵌套括号，
生成 `color: this.colors.primary( }))` 语法错误，已全量回滚后用括号配对解析重做。
另清掉 11 处 HIcon 上遗留的 Text 专有属性 `.textAlign()`（自定义组件不支持）。

### 18.4 验证

- 新增 `test/harmony_symbol_icons_test.js` **99/99**：
  SYMBOL_MAP 所有目标在 SDK 清单存在、ICON_PATHS 全覆盖、页面无 Text 直渲字形、控制条无圆底
- 全量 87 文件 / 6358 通过 / 4 失败 —— 仍是既有基线，零新增回归
- 带签名 `assembleHap` BUILD SUCCESSFUL（daemon 内存报错后用 `--no-daemon` 确认）
- HAP 已装机并完成真机验证：见 §19（控制条图标无圆底、空态/箭头图标显示正常）

---

## 19. §18 图标 Symbol 化 + 控制条去圆底 —— 真机补验（2026-12-02 12:07–12:13）

**设备**：`4DT0224C18033421` / HBN-AL00 / HarmonyOS 7.0.0.111 / API 26，USB 在线。
**被测包**：`b57d2e5` 构建签名 HAP，11:37 产物；`hdc install -r` 成功，
`bm dump updateTime = 1796184577033`（已排除旧包陷阱）。

| 验收点 | 实机结果 | 证据 / 现象 |
|---|---|---|
| 朗读控制条图标无圆底 | **通过** | 书架点书进阅读页 → 中部点按唤菜单 → 点「朗读」。控制条第二排「上一首 / 暂停 / 下一首 / 设置」四个图标均为裸 Symbol，清晰居中，无深色圆底；标题栏拖拽把手为三条横线、收起为 `⌃`、关闭为 `✕`，均正常。截图 `aloud-18.jpeg`。 |
| 列表箭头图标 | **通过** | 「我的」页书源管理 / 替换净化 / TXT 目录规则 / 字典规则 / 标签规则 / AI 对话 / AI 服务商 / AI 设置等条目右侧 `›` 箭头清晰且垂直居中；左侧各组图标（文档、列表、字典、书签、星光、齿轮）均正常，无小点/横杠/缺失。截图 `my18.jpeg`。 |
| 空态图标 | **通过** | AI 对话页空态显示魔法棒 + 星光图标，文案「还没有对话 / 点右下角「+」开始一段新对话」；顶部返回、搜索、加号图标正常，无变形。截图 `aichat18.jpeg`。 |
| 底部导航图标 | **通过** | 书架 / 我的页底部导航「首页 / 书架 / 发现 / 订阅 / 我的」五个图标均清晰，选中态icon填色正常。截图 `current.jpeg`、`my18.jpeg`。 |

**结论**：§18 的 UI 改动真实生效，未发现图标变小、错位、缺字或圆底残留。
本轮未改代码、无新增单测；真机收尾已 `aa force-stop com.wyf.legado`。

**证据目录**：`D:\HarmonyOS\Workspace\verify-evidence\legado-harmony-20261202\`
（`aloud-18.jpeg`、`my18.jpeg`、`aichat18.jpeg`、`current.jpeg`，配套控件树 `aloud-layout.json` / `my18.json` / `aichat18.json`）。

---

## 20. UI 居中 / 溢出修复（2026-12-02 12:23，用户现场反馈）

> 纪律：每完成一项更新本节，再做下一项；每项都编译 + 装机 + 真机截图验证。

### 20.1 朗读控制条「上一章 / 定时 / 下一章」居中 ✅
- 根因：`ReaderPage.ets` 朗读控制条章节导航行的三个 `Text` 只有 `layoutWeight(1)`，
  没有 `textAlign(TextAlign.Center)`，文字按默认左对齐，胶囊背景内明显偏左；
  休眠面板的「取消」按钮同样漏了 `textAlign`。
- 修复：给三个章节导航 `Text` 和「取消」补 `.textAlign(TextAlign.Center)`，
  与上方「15 分 / 30 分 / 60 分 / 本章后停」保持一致。
- 验证：`assembleHap` BUILD SUCCESSFUL → `hdc install -r` → 真机截图
  `center-fix1.jpeg`：三个灰底胶囊文字均水平居中；「上一章」置灰是首章禁用态，属预期。
- 代码：`entry/src/main/ets/pages/ReaderPage.ets` 约 3274–3345 行。

### 20.2 首页「立即备份 / 恢复」居中 ✅
- 根因：`HomePage.ets` backupCard 动作行两个 `Text` 用 `layoutWeight(1)` 平分宽度，
  但没写 `textAlign`，文字默认左对齐，蓝底胶囊内明显偏左。
- 修复：两个 `Text` 补 `.textAlign(TextAlign.Center)`；确认页「取消 / 恢复」原本已居中，无需改。
- 验证：BUILD SUCCESSFUL → 装机 → 真机截图 `center-fix2.jpeg`：两个按钮文字均水平居中。
- 代码：`entry/src/main/ets/pages/HomePage.ets` 约 752–777 行。

### 20.3 全局排查其他未居中文字 ✅
- 扫描口径：遍历全部 233 个 `.ets`，找出「`Text` + `onClick` + 背景/圆角」且无
  `textAlign(TextAlign.Center)` 的候选，共 204 个；再收窄到「`layoutWeight(1)` 或固定宽 +
  高 + 圆角 + 背景 + 点击」的胶囊按钮候选 20 个。
- 逐个复核结论：真正存在同类问题的是 `BookInfoPage.ets` 的 4 个整宽按钮
  （加入书架/已在书架、开始阅读、缓存整本、缓存未读），均已补 `textAlign(TextAlign.Center)`。
  其余候选是有意左对齐的列表标题/下拉选择器/说明文字，或用左右等宽 `padding` 自然居中的小胶囊
  （如语音设置「云引擎」、漫画「重试」），保持原样，避免误伤布局。
- 验证：BUILD SUCCESSFUL → 装机 → 书架长按「书籍详情」进入详情页，真机截图
  `center-fix3.jpeg`：4 个按钮文字均居中。
- 代码：`entry/src/main/ets/pages/BookInfoPage.ets` 约 790–867 行。

### 20.4 今日阅读目标环内文字溢出 ✅
- 根因：`RING_SIZE = 132`、环 strokeWidth 12，内可用宽约 108vp；
  但环内主文案用了 `HMOS_FONT_DISPLAY_S = 38`，`24 / 30` 宽度超出圆环，视觉上压到外圈。
- 修复：主文案改 `HMOS_FONT_TITLE_S = 20`，补 `textAlign(TextAlign.Center)` + `maxLines(1)`；
  内层 `Column` 固定宽 `RING_SIZE - 24` 并居中，保证三位目标值也不溢出。
- 验证：BUILD SUCCESSFUL → 装机 → 真机截图 `center-fix4.jpeg`：
  `24 / 30` 完全在圆环内且水平居中，「分钟」仍在下方居中。
- 代码：`entry/src/main/ets/pages/HomePage.ets` 约 684–700 行。

### 20.5 发现页顶部「搜索后」按钮居中并改用符号 ✅
- 根因：`DiscoveryPage.ets` 顶部三个 36vp 圆底按钮中，搜索和刷新都用 `Stack` 包了 `HIcon`，
  中间的分组切换按钮是裸 `HIcon` 直接设 36vp：只撑外框，图标仍按左上角排，
  真机上明显偏上偏左（旧版是文字「切换」，符号化后偏位仍在）。
- 修复：中间按钮也用 `Stack` 包裹；图标换成 `sys.symbol.swap`（更直观的交换符号），
  iconSize 18 → 20，与另外两个按钮一致；`HarmonyIcon.ets` 补 `swap` 映射。
- 验证：`harmony_symbol_icons_test.js` 100/100（新符号在 SDK 4042 清单内）→
  BUILD SUCCESSFUL → 装机 → 真机截图 `discovery-after.jpeg`：三个圆底图标均居中、大小协调。
- 代码：`entry/src/main/ets/pages/DiscoveryPage.ets` 约 219–233 行，
  `entry/src/main/ets/ui/HarmonyIcon.ets` 约 169 行。

### 20.6 本轮收尾
- 5 项 UI 修复均已编译 + 装机 + 真机截图验证；未改业务逻辑。
- 设备当前停在发现页，已装机为含 20.1–20.5 的最新包。
- 未做：V-14 液态玻璃材质开关对比（中途被本轮 UI 修复打断，见 §2）。
  `build-profile.json5` 的签名配置仍为本地未提交改动，保持原样。

---

## 21. 审查建议落地（2026-12-02 14:36–15:10，非破坏性）

> 来源：`HANDOFF-VERIFY` 之前的全面代码审查；按优先级动手，真机 14:36 后再次 `[Empty]`，本轮仅静态 + 编译验证。

### 21.1 emoji / Unicode 图标全改 HarmonyOS Symbol ✅
- 精确扫描全部 `.ets` 的 emoji 码点：真正 UI 图标仅 7 处；日志/结果字符串里的 `✓✗`、
  正则里的 `☆★`、注释里的 `⚠️` 是业务文本，保留。
- 改动：`ui/SearchBar.ets`（🕘→HIcon clock）、`pages/ReaderPage.ets`（💬→HIcon message）、
  `pages/TocPage.ets`（✓→HIcon checkmark）、`pages/SearchPage.ets`（精确✓→Row+HIcon）、
  `pages/RssPage.ets`（菜单✓→HIcon）、`ui/DropDownMenu.ets`（▾▴✓→HIcon，系统菜单项改自定义 builder）。
- **踩坑**：技能速查表称 `MenuItemOptions` 有 `selected` 字段，API 26 实际没有 → `10505001`；
  以编译器为准改用 `MenuItem(){ Row(){...} }`。这是「文档与 SDK 冲突时以编译器为准」的实例。
- 验证：`harmony_symbol_icons_test.js` 100/100；assembleHap BUILD SUCCESSFUL。

### 21.2 P1 其余项 ✅
- 文档基线：`HANDOFF-INDEX.md` 顶部加「2026-12-02 14:30 基线更新」块（HEAD `be45422`、
  87 文件 / 4 失败、本机 Windows 路径、构建命令），覆盖 §1 过时表格而不删历史；
  `HANDOFF-VERIFY.md` §1 改为「动态口径，不硬编码 commit/数字」。
- 跨文件私有类型重名：`EditParams` → `BookInfoEditParams`/`RssSourceEditParams`；
  `OptionSplit` → `SourceOptionSplit`/`AnalyzeOptionSplit`。`ShelfBookSummary`/`TxtTocRule`
  两处同名是源码注释明确记录的有意设计，未改。
- `AiChatViewModel.dispose()` + `AiChatPage.aboutToDisappear()`：退页时无条件清分段显示定时器，
  不碰业务状态。
- `test/font_anti_crawler_test.js`：字体路径支持 `LEGADO_TEST_FONT` 环境变量 + Windows 回退，
  缺字体时 SKIP 依赖真字体断言；该文件从 EXIT1 → 35 通过 / 0 失败。

### 21.3 P2/P3 其余项 ✅
- `ReaderPage` 5 处 ForEach key 拼入内容（内容变但长度不变时可刷新）。
- 删除 14 处未使用 import；清掉 `BookshelfPage` 一个孤立 `@Builder`（消除编译 WARN）。
- 6 处小触控区补 `responseRegion`（返回按钮、主题应用/删除、色块）。
- `module.json5` 更新 `audioPlayback` 注释（朗读已实装，非"一期未实现"）。

### 21.4 验证结论
- 全量单测：87 文件 / **6394 通过 / 3 失败**（字体测试已修，从 4 失败降到 3）；
  3 项失败的逐个归因见 §1 的表格（2 项 locale 环境差异 + 1 项 `booksource_layout_test` 断言过时）。
- `assembleHap` BUILD SUCCESSFUL（含签名，产物 `entry/build/default/outputs/default/entry-default-signed.hap`，14:56）。
- **真机未验证**：14:36 装机前 `hdc list targets` 变 `[Empty]`，本轮改动尚未上机。
- 提交：`7a4f2f1`，33 个文件 +555/−459，已推送 `origin/master`。

---

## 22. 接手起点（2026-12-02 15:00 交接）

> **给下一位接手人**：这一节是唯一需要按顺序执行的部分，其余章节是历史证据，查证时再翻。

### 22.0 交接时的机器状态

| 项 | 值 |
|---|---|
| 工程根 | `D:\HarmonyOS\Workspace\legado-harmony`（Windows） |
| 分支 / HEAD | `master` / `7a4f2f1`（与 `origin/master` 一致） |
| 工作区 | 只有 `build-profile.json5` 一处修改 —— **允许保持未提交**，里面是本地签名口令 |
| 测试基线 | 87 文件 / 6394 通过 / 3 失败（归因见 §1） |
| 最新 HAP | `entry/build/default/outputs/default/entry-default-signed.hap`，14:56 构建，**含 §21 全部改动但未装机** |
| 设备 | `hdc list targets` = `[Empty]`，最后在线 14:36，设备序列号 `4DT0224C18033421` |
| 签名 | 已在本机解决：`build-profile.json5` 指向 `~/.ohos/config/default_legado-harmony_*.p7b/.p12`，`assembleHap` 直接出**已签名**包。§0.2 的「p7b 包名不匹配」是另一台 Linux 机器的历史阻塞，本机不存在 |

### 22.1 S1（阻塞解除后第一件）：把 §21 的包装上，验 emoji 图标

设备插上后：

```bash
HDC="D:/HarmonyOS/command-line-tools/sdk/default/openharmony/toolchains/hdc.exe"
"$HDC" list targets
"$HDC" install -r entry/build/default/outputs/default/entry-default-signed.hap
"$HDC" shell bm dump -n com.wyf.legado | findstr updateTime   # 应是今天 14:56 之后的新值
"$HDC" shell aa start -b com.wyf.legado -a EntryAbility
```

要逐处看的 7 个图标（§21.1），**判据统一是：是 Symbol 字形、居中、不是 emoji、不是小方块/问号**：

| # | 页面路径 | 看什么 |
|---|---|---|
| 1 | 搜索页 → 搜索框下方历史关键词 | 每条前面是时钟 Symbol（原 🕘） |
| 2 | 阅读页 → 段落右侧段评气泡 | 气泡符号 + 数字（原 💬） |
| 3 | 目录页 → 多选模式 | 选中是白勾 Symbol，未选中是空框（原 ✓） |
| 4 | 搜索页 → 搜索条下「精确」chip | 开启后 chip 内是「精确 + 勾 Symbol」（原「精确 ✓」） |
| 5 | 订阅页 → 顶部分组下拉 | 当前分组前有勾 Symbol（原 ✓ 前缀） |
| 6 | 书源管理页 → 分组下拉（系统菜单） | 选项行带勾，且**点击仍能切换分组**（系统菜单项已改为自定义 builder，是本轮风险最高的一处） |
| 7 | 任意下拉控件（书源页筛选区） | 折叠/展开是 chevron Symbol（原 ▾/▴） |

> 第 6 项要重点测「点击回调还在不在」：`MenuItem(){ Row(){...} }` 的写法如果没挂 `onChange`，
> 菜单能弹但点了没反应 —— 这是本轮唯一可能引入的功能回归点。

**通过后**：在 §21.4 追加一行 `✅ 装机验证通过（时间/截图名）`，再进 S2。


### 22.1 验收结果（2026-12-02 15:34 实机）

**被测包**：15:13 构建 + 签名，`bm dump updateTime = 1796195707617`（15:15:07），已排除旧包陷阱。
设备 `4DT0224C18033421` / HBN-AL00 / API 26。收尾已 `aa force-stop com.wyf.legado`。
证据截图/控件树：`D://HarmonyOS//Workspace//verify-evidence//legado-harmony-20261202//`（`s1_*.jpeg` 等）。

| # | 页面路径 | 实机结果 | 证据 |
|---|---|---|---|
| 1 | 搜索页搜索框 → 历史下拉 | ✅ **通过** | 点搜索框弹出历史「剑来」，前面是矢量时钟 Symbol（`sys.symbol.clock`），非 emoji；控件树 9 个 SymbolGlyph |
| 2 | 阅读页段落右侧段评气泡 | ⚠️ **缺前置，未验** | 当前书源未配 `ruleReview`，`cachedReviewCount()` 恒为 0，气泡不渲染（设计依赖非 bug）。源码已接 `HIcon message`（非 emoji），仅代码证据 |
| 3 | 书籍详情 → 目录 → 长按章节进多选 | ✅ **通过** | 第 1 章蓝底白勾 Symbol，其余空框；底部「反选/选到末尾/全选未缓存/下载选中 1」正常；控件树 12 个 SymbolGlyph |
| 4 | 搜索页「精确」chip | ⚠️ **缺前置，未验** | 源码 `filterBar()` 仅在 `vm.results.length > 0` 显示；本次限定【0.自制】组搜索 1/1 源失败（书源服务器不可达），无结果故不渲染。需可返回结果的源 |
| 5 | 订阅页 → 右上「⋯」→ 分组 | ✅ **通过** | 菜单「管理/订阅源管理/刷新 + 分组：全部 (1)/书源 (1)」，「全部 (1)」带蓝色勾 Symbol；控件树 18 个 SymbolGlyph |
| 6 | 书源管理页 → 分组下拉（风险最高项） | ✅ **通过** | 菜单正常弹出，当前项勾为 SymbolGlyph；点「【0.自制】（1）」后**标题/按钮/列表同步切换**（只剩 1 条书源）——`MenuItem(){Row(){}}` 自定义 builder 的点击回调完好，无功能回归 |
| 7 | 书源页筛选区 chevron | ❌ **文档描述与实现不符** | 该下拉 `hasGroups()=true` 走 `Button + bindMenu` 分支，触发器**本就没有箭头**（既非旧 ▾/▴，也非 chevron Symbol）；`chevron_up/down` 在 `DropDownMenu.triggerView()` 另一分支（无 groups 时用）。此项前提不成立，不算回归 |

**结论**：7 项中 4 项真机通过（1/3/5/6），2 项缺前置数据（2/4），1 项文档描述不成立（7）。
§21.1 emoji→Symbol 改动**未发现功能回归**；风险最高的第 6 项点击回调实测完好。
**未做**：S2 液态玻璃（需继续上机，见 §22.2）、V-1~V-15 其余项。

### 22.2 S2：补做被打断的 V-14（液态玻璃）

上一轮已经走到「书源管理页 → 分组下拉已展开」就被打断，**素材已存**：

- 已截：`v16-on.jpeg`（书源页开启态）、`v14-dropdown-on.jpeg`（下拉菜单开启态）、`v14-sheet-on.jpeg`（更多面板开启态）
- 已导出控件树：`booksource18.json`、`moremenu.json`
- 证据目录：`D:\HarmonyOS\Workspace\verify-evidence\legado-harmony-20261202\`

**还差三步**（V-14 的操作定义见 §2.1）：

1. 关掉材质总开关：我的 → 设置 → 滚动到「自定义主题」→ 进页找「界面材质」总开关 → 关闭
2. 重拍同三处：书源页顶栏/下拉菜单/半模态面板，**与开启态各存一张对比图**
3. 判据：开启态三处半透明能透出下层内容；关闭态退回纯色且**不崩**；深浅色各看一遍

> 找不到「自定义主题」时的实际路径（已实测）：我的 → 设置 → 列表往下滚，
> 「自定义主题」在设置列表偏下位置（约 y=1190，1080 宽屏）。


### 22.2 验收结果（2026-12-02 15:58 实机）

**被测包**：同 §22.1（15:13 构建）。设备 `4DT0224C18033421`。收尾已 `aa force-stop`。

**先纠正一个前提**：交接时「启用沉浸材质」本来就是 **ON**，但「低算力设备也启用」是 **OFF**。
设备被判为低算力 → 材质整体不启用，所以旧素材 `v16-on.jpeg` / `v14-dropdown-on.jpeg` 看起来是纯色，
**不是材质没接上**。本次先临时打开「低算力设备也启用」拿到真正的开启态，再关总开关取关闭态。

| 步骤 | 结果 | 证据 |
|---|---|---|
| 开「低算力设备也启用」 | ✅ 开关切到蓝色，主题页三开关状态正确 | `lowpower_on.jpeg` |
| 开启态：书源页顶栏 / 下拉菜单 / 半模态面板 | ✅ 三处可达、不崩；下拉菜单背景半透明白 | `v14-on-topbar.jpeg`、`v14-on-dropdown.jpeg`、`v14-on-sheet.jpeg` |
| 关「启用沉浸材质」总开关 | ✅ 开关切灰、三处仍可达不崩 | `v14-off-toggle.jpeg`、`v14-off-topbar.jpeg`、`v14-off-dropdown.jpeg` |
| 开/关两态视觉差异 | ⚠️ **截图上无可见差异**（顶栏图仅差 131 B、下拉图仅差 19 B，差异来自状态栏时间/电量） | 两组图哈希不同但尺寸一致；静态截图抓不到系统级模糊，或该设备材质未真正合成 |

**结论**：开关本身工作正常、切态不崩；但**无法用截图证实「玻璃效果」真实存在**——
系统级 `systemMaterial` 的模糊可能不被 `snapshot_display` 捕获，也可能该设备未真正合成。
按「不编造验证结论」原则记为 **部分通过**（功能开关通过，视觉效果未证实），不写「材质正常」。

**设置已恢复原状**：`启用沉浸材质=ON`、`低算力设备也启用=OFF`（`restored.jpeg` 实证）。
**深浅色各看一遍**：未做（只验了亮色）。

### 22.3 S3：修 `booksource_layout_test.js` 的 7 条失败 ✅ 已完成 2026-12-02 15:13

> **先说结论：这 7 条里没有一条是布局回归。** 5 条是行尾格式，1 条是真实缺失的小对齐，1 条是规则过严。

**根因 A（5 条）：CRLF 与 `\n` 不匹配。**
本机工作区 `.ets` 全部是 CRLF（`git` 在 Windows 上的检出行为），而测试第 102 行的定位串是

```js
const plusIdx = page.indexOf("Text('+')\n                .fontSize(WEIGHT_ICON_SIZE)");
```

`\r\n` 永远匹配不到 `\n`，于是 `plusIdx = -1`，后续「Stack 包裹 / 宽度 / alignContent / 字号」4 条
读的是空串，全部连带失败。

**修法**：测试第 36 行的读取函数统一归一化，一处改动解决 5 条：

```js
const read = (rel) => fs.readFileSync(path.join(ETS, rel), 'utf8').replace(/\r\n/g, '\n');
```

（`page` 由 `read()` 得到，会自动受益。同目录其它读源码的测试若以后加多行断言，也用这个写法。）

**根因 B（1 条）：「权重数字」真的缺水平居中。**
`BookSourcePage.ets` 约 1379 行：

```ts
Text(`${row.weight}`)
  .fontSize(WEIGHT_FONT_SIZE)
  .fontColor(this.weightColor(row.weight))
  .width(WEIGHT_TEXT_WIDTH)      // 34vp 固定宽
  .height(WEIGHT_BTN_SIZE)
  .maxLines(1)                   // ← 没有 .textAlign(TextAlign.Center)
```

`Text` 在固定宽度里默认靠左，`-100` / `12` 这类 1–4 字符在 34vp 的槽里会偏左。
这和你之前反馈的「删除按钮文字没有居中」是同一类问题，**补一行 `.textAlign(TextAlign.Center)` 即可**，
不影响逻辑。

**根因 C（1 条）：反面清单规则过严。**
测试第 211 行的规则是「`HIcon({...})` 独占一行 + 下一行是 `.width(`」即判违规，
但拖拽把手（`BookSourcePage.ets:1273`）是

```ts
HIcon({ name: 'line_3_horizontal', iconSize: 18, ... })
  .width(24)
  .height(ROW_MIN_HEIGHT - 16)   // 已经给了高度，字形不会跑偏
```

**修法**：规则补一个条件 —— 只有当**下一行是 `.width(` 且再下一行不是 `.height(`** 时才算违规。

**改完预期**：`node test/booksource_layout_test.js` → `62 通过 / 0 失败`；
全量 `node test/run-all.js` → **87 文件 / 6401 通过 / 2 失败**（只剩两条 locale 差异）。

> 别再把这些当成「既有基线、不用管」。5 条噪声会掩盖真正的布局回归 —— 上一轮就是被它骗过一次。

**✅ S3 已完成（2026-12-02 15:13 接手本轮）**

三个根因全部实测确认，按「一次改一处并验证」逐个修复：

| 根因 | 修复 | 逐步验证 |
|---|---|---|
| A：CRLF 与 `\n` 不匹配（5 条） | `test/booksource_layout_test.js` 的 `read()` 加 `.replace(/\r\n/g, '\n')` | 55 → 60 通过，5 条连带失败消失 |
| B：权重数字真缺水平居中（1 条） | `BookSourcePage.ets` 权重 `Text` 补 `.textAlign(TextAlign.Center)` | 60 → 61 通过 |
| C：反面清单规则过严（1 条） | 规则加「下一行 `.width(` 且再下一行不是 `.height(`」条件 | 61 → 62 通过 |

**实测**：`node test/booksource_layout_test.js` → **62 通过 / 0 失败**；
`node test/run-all.js` → **87 文件 / 6456 通过 / 2 失败**（只剩两条 locale 差异）；
`assembleHap` **BUILD SUCCESSFUL**（15:13，带签名，产物 19,325,264 B）。
新包含本轮修复但设备仍 `[Empty]`，**未装机** —— 权重数字居中需设备在线后截图复核。

### 22.4 仍然没有真机证据的验收项

按 §2 的顺序，除已验过的（§15/§16/§17/§19/§20/§21）之外，**下列 V 项仍是「写完没上机」**：

| 项 | 内容 | 优先级 |
|---|---|---|
| V-1 | 书源缓存持久化（杀进程后登录态仍在） | ★ 最高，用户可感知 |
| V-2 | 深链冷启动 + 前台唤起两条路径 | ★ |
| V-3 | 替换规则批量导入预览面板 | ★ |
| V-4 | 替换规则分组 Tab / 重命名 / 删组（含多分组边界） | ★ |
| V-5 | 备份可选范围（关书架后 JSON 里 `books` 必须为空数组） | 中 |
| V-6 | 替换规则反选 / 置顶 / 置底（过滤态只反转可见项） | 中 |
| V-7 | 搜索范围按分组限定 | 中 |
| V-8 | 朗读定时 + 上下章（**锁屏后倒计时是否继续走**，这是最大未知） | ★ |
| V-9 | 已在书架按钮直接进阅读 | 中 |
| V-10 | AI 默认模型从档案选（选中只填不保存） | 中 |
| V-11 | WebDAV 设备名 / 密码可见 / 远端时间显示 | 中 |
| V-12 | 关于页仓库入口（两条链接都在，别把上游链接当 bug 删） | 低 |
| V-13 | ✅ **已验 2026-12-02 15:16**：`node tools/dead-code-scan.js` 正常输出 158 项（含「仅测试引用」标注），无需真机 | 低（已完成） |
| V-15 | WebDAV 设置保存（杀进程后五项仍在） | ★ |

> V-14 见 S2。§15.3、§10.4 里还列了几个需要**造数据**才能验的点（AI 工具调用需配 API key、
> 云 TTS 密钥、恶意 ZIP 导入、锁屏媒体卡片外观、英文音色 8 下载），交接时都没做，不阻塞主线。


### 22.6 V-7 / V-9 / V-16 / V-17 补回写（2026-12-02 16:05）

这四项在 §22.1（S1 验 7 处图标）的操作中已顺带覆盖，当时没按 V 项口径记录，现补回：

| 项 | 结果 | 证据与依据 |
|---|---|---|
| **V-7** 搜索范围按分组限定 | ✅ **通过** | 搜索页「范围」行点开 → 选【0.自制】→ 显示「分组：【0.自制】」；随后搜索「剑来」只在该组 1 个源里执行（1/1 源，书源服务器不可达只是数据环境问题）。`s1_switched` 之后的 `scope_set.jpeg`、`search_result.jpeg`。边界「无分组时不显示整行」未验（设备已有分组数据） |
| **V-9** 已在书架按钮直接进阅读 | ✅ **通过** | 书架点《盗墓：化龙传说》封面直接进阅读页正文（第 8 章），按钮为主按钮语义。`bookinfo.jpeg`（实为阅读页）。此前修复的「阅读设置缺书籍参数」也在本轮复查过（§18.3） |
| **V-16** 书源管理页排版 | ✅ **通过（含本轮 S3 修复点）** | `v16_check.jpeg`：X/+ 字形在灰框内水平垂直居中；权重数字 940/938/937 与两侧按钮垂直中线对齐 —— **本轮 S3 补的 `.textAlign(TextAlign.Center)` 真机确认生效**。三控件中线一致。常量 `WEIGHT_TEXT_WIDTH=34` / `WEIGHT_FONT_SIZE=12`，4 字符 `-100` 约 28vp 可容纳，不裁切。多选态勾选框居中在 §22.1 第 3 项已验 |
| **V-17** 书源管理页筛选区两排 | ✅ **通过** | `v16_check.jpeg`：第一排「全部/已启用/已禁用」文字完整无省略；第二排「全部书源（2583）」「权重从高到低」各占一半、文字完整。指示器平滑动画为动态效果，静态截图无法证实，记为未验 |

**未验子项**：V-7「无分组时范围整行隐藏」、V-16 权重改为 100/-100 的实机裁切（用宽度常量推算不裁）、V-17 指示器滑动动画。三项均需造数据或动态录屏，不阻塞主线。


### 22.7 V-15 / V-11 输入受阻记录（2026-12-02 16:20）

**结论：未验，原因是工具限制，不是功能 bug。** 不写「通过」。

- **现象**：`uitest uiInput inputText <text>`（无坐标）静默失败；带坐标的 `inputText <x> <y> <text>`
  其 x/y **不决定焦点**，文本全部进了当时聚焦的账号框，还混进了 Emoji 键盘选中的符号
  （实际值变成 `testuser  secret123  🙃mybackup🌷Mate6testuser0-Test`）。
  `keyEvent 67`（删除键）对该 TextInput 也不生效，无法清空。
- **已验到的部分**：空地址点「测试连接」→ 红字提示「**请填写服务器地址**」。
  文档 §2 预期写的是「请填写账号」，**实际校验顺序是先地址后账号**，文档预期有误，实现合理。
- **WebDAV 卡片结构完整**（`webdav_card.jpeg`）：地址/账号/密码/远端目录/设备名五个输入框 +
  「显示」密码切换 + 测试连接/保存设置/上传备份三按钮，页面说明写明「下次进入自动填好」。
- **未污染数据**：全程**未点「保存设置」**，已 `aa force-stop`，临时输入不落 preferences。
- **要验 V-15 持久化 / V-11 密码可见，需要一个可靠的文本注入手段**（真机手动输入，
  或换用能正确落焦点的输入工具）。下一位接手若有真机在手，优先补这两项。


### 22.8 V-5 备份可选范围（2026-12-02 16:31 实机，完整通过）

| 检查点 | 结果 | 证据 |
|---|---|---|
| 取消勾选「书架」 | ✅ 变空心 + 橙色提示「本次将跳过：书架」 | `v5_uncheck.jpeg` |
| 备份成功 | ✅ 生成 `legado_backup_1796199966374.json` | `v5_backed.jpeg` |
| **JSON 里 books 为空** | ✅ **应用内「恢复→解析」显示：书源 2583 个 / 书籍 0 本 / 分组 0 个 / 替换规则 20 条** | `v5_parsed.jpeg`。沙箱私有目录 hdc 无权限直读，用应用自己的解析器验证更可靠 |
| 勾选框切换无双触发 | ✅ 四次点击各切一次，状态与提示同步 | `v5_alloff.jpeg` |
| 四类全关边界 | ✅ Toast「备份范围全关了，至少保留一类数据」，**未生成新备份文件**（最近备份名不变） | `v5_toast.jpeg` |

设置已恢复原状（四类全勾，`v5_restored.jpeg`）。收尾 `aa force-stop`。
**WebDAV 上传也走同一份范围设置**这条未验（无 WebDAV 服务器）。

### 22.5 交接纪律（前几轮已吃过亏，务必遵守）

1. **每完成一项就回写本文**，再开下一项。不要攒到最后一起写——上一轮就是因为攒着写，中途被打断后
   状态丢失，接手人要重新推断。
2. **真机一掉线就停真机测试**，改静态验证 + 编译验证，并在日志里写明「未装机」。
   本项目设备反复 `[Empty]`，硬等只会空转。
3. **`build-profile.json5` 永远不提交**（含本地签名口令），`git add -A` 时务必排除。
4. **改完先编译再跑单测**：`assembleHap` 报错信息比单测直观。
   命令：`DEVECO_SDK_HOME='D:\HarmonyOS\DevEcoStudio\sdk' /d/HarmonyOS/DevEcoStudio/tools/hvigor/bin/hvigorw.bat assembleHap --mode module -p product=default --no-daemon`
5. **文档与 SDK 冲突时以编译器为准**：§21.1 的 `MenuItemOptions.selected` 就是这么踩的，
   技能速查表说有、API 26 实际没有（报 `10505001`）。

---

## 23. 图标不显示 / 不居中第二轮修复（2026-12-03 10:50，用户反馈）

> 用户报告：首页顶部设置图标、今日阅读目标的编辑图标不显示或不居中。排查发现是**两类系统性问题**，比 reported 的两处更多。

### 23.1 根因

**A. 图标完全不显示 —— HIcon 名字既没进 SYMBOL_MAP、也没有 ICON_PATHS 兜底。**
`HarmonyIcon.build()` 里未映射的名字走 `Path({ commands: iconPath(name) })`，而 `iconPath()` 对未知名返回**空串**，Path 不绘制任何东西、也不报错 —— 所以图标静默消失。全项目扫出 4 个这样的名字：

| 名字 | 使用点 | 现象 |
|---|---|---|
| `gearshape` | `HomePage.ets` 顶栏齿轮、`RuleSubPage.ets` 空态 | 首页顶部「设置」图标**整个不显示** |
| `open_in_new` | `RssReadPage.ets:379`（阅读页打开网页按钮） | 不显示 |
| `right` | `AboutPage.ets:271/295`（「查看」「导出」后箭头） | 不显示 |
| `time` | `RssArticleListPage.ets:307` | 不显示 |

**B. 图标不居中 —— 裸 `HIcon` 直接接 `.width()/.height()`。**
HIcon 根组件是裸 SymbolGlyph，给它宽高只会撑开布局框、字形留在框内左上角。
`HomePage.ets` 有 4 处中招：顶栏齿轮（421）、阅读目标铅笔（663）、
首页组件面板的上/下移按钮（340/352）。发现页 topBar 用 `Stack(){ HIcon }` 定框是对的，
这两处当初漏改了。

### 23.2 修复（已编译通过）

1. `HarmonyIcon.ets` 补 4 个映射（均在 SDK `id_defined.json` 核实存在）：
   `gearshape → sys.symbol.gearshape`、`time → sys.symbol.clock`（别名）、
   `right → sys.symbol.chevron_right`、`open_in_new → sys.symbol.arrow_up_right`。
2. `HomePage.ets` 4 处改 `Stack(){ HIcon }` 定框：齿轮、铅笔、上移、下移。
3. `HomePage.ets` WebDAV 卡 cloud 图标删掉裸 `.width(28)`（无背景框的行内图标不需要固定宽）。

验证：`harmony_symbol_icons_test.js` 104/104（新映射全部过 SDK 清单校验）；
复扫全项目「未映射且无 Path」= 0；`assembleHap` BUILD SUCCESSFUL。
**设备仍 `[Empty]`，未装机** —— 装机后重点看：首页顶栏齿轮是否出现且居中、
阅读目标铅笔居中、首页组件面板上下移按钮居中、RSS 阅读页「网页打开」按钮、关于页箭头。

### 23.3 遗留（非本轮必须）

- ~~全项目仍有约 56 处「裸 HIcon 直接接 `.width(`」（多数是圆形按钮场景，理论都不居中）。
  本轮只修了用户报的首页相关 4 处。**系统性收口建议**：给 `HIcon` 加一个
  `circleButton?: boolean` 参数内部用 Stack 包，或写一个 `HIconButton` 组件，然后分批替换 ——
  一次性改 56 处风险大，不建议。~~ → **已在 §24 收口**（改 HIcon 内部定框，51 处调用点零改动）。
- `booksource_layout_test` 的反面清单规则（裸 HIcon 接 width）可以顺势按 §22.3 的方案放宽。
  → **已在 §24.4 处理**（§0 前提断言改为「HIcon 自己定框」）。

## 24. 裸 HIcon 接宽高系统性收口（2026-12-03 11:05，用户要求「修所有裸 HIcon 接宽高写法」）

> §23.3 记的「约 56 处裸 HIcon 接 `.width(`」在本轮一次修完。**没有逐个改 51 个调用点**，
> 而是把定框下沉进 `HIcon` 自身 —— 调用点零改动，也不存在分批替换中途样式不一致的问题。

### 24.1 根因再确认

`HIcon.build()` 原根节点是裸 `SymbolGlyph` / `Path`：

- `SymbolGlyph` 是**行内文本类**组件。调用方再给 `.width(40).height(40)`（返回按钮的 MD3 触控区）
  或 `.width(24).height(24)` + 圆形底（勾选、封面色块）时，字体框被拉大，字形仍按基线
  **排在框内左上角** —— 26 个页面的返回图标、首页齿轮、阅读目标铅笔全部贴左上。
- `Path` 兜底分支自带 `.width(iconSize)`，调用方的 `.width(40)` 会直接覆盖成 40，
  24×24 路径坐标被**拉伸变形**（比贴左上更难看）。

### 24.2 修法：HIcon 内部定框（一处改，51 处生效）

```ts
build() {
  Stack() {
    if (hasSymbol(this.name)) { SymbolGlyph(...).fontSize(this.iconSize)... }
    else { Path({ commands: iconPath(this.name) }).width(this.iconSize).height(this.iconSize)... }
  }
  .width(this.iconSize)
  .height(this.iconSize)
}
```

- 调用方的 `.width()/.height()` 现在只作用于这层 Stack（放大点击区 / 给圆底），**字形永远居中**。
- Stack 宽度固定 `iconSize`，不像 `.width('100%')` 那样撑满父 `Row` 挤掉标题文字（§23.1 曾因此
  刻意不加 100% 容器，本方案同时满足两个约束）。
- `Path` 分支不再受外部尺寸影响，不会拉伸。
- 外层可访问性不变：`SymbolGlyph`/`Path` 仍标 `accessibilityLevel('no')`，
  调用方的 `accessibilityDescription` 落在 Stack 上，读屏行为与之前一致。

### 24.3 覆盖范围（脚本扫描：51 处 / 40 个文件）

| 形态 | 处数 | 代表位置 | 修复前表现 |
|---|---|---|---|
| `back` + `CIRCLE_BTN_SIZE`/`MD3_TOUCH_TARGET_MIN` 触控区 | 26 | 几乎每个二级页顶栏 | 40×40 框内图标贴左上 |
| 圆形底（图标 + `backgroundColor` + `borderRadius`） | 3 | `BookshelfPage:1214` 勾选、`ui/ColorPicker:248` 已选徽标、`VoiceSettingsPage:434` 音乐 | 圆底内图标偏左上 |
| 触控区 + `responseRegion` | 5 | `ui/BottomSheet:368`、`BookInfoPage:650/735`、`TtsEnginePage:1014`、`ReadAloudPage:1694`、`ReaderPage:5127` | 同上 |
| 定宽图标（只给 width 或宽高不等） | 3 | `HomePage:619`(28)、`ReaderPage:4175`(26)、`BookSourcePage:1273`(24×40 拖拽把手) | 图标左对齐 / 把手被压扁 |
| 朗读控制条 `CONTROL_BUTTON_SIZE` | 3 | `ReadAloudPage:1409/1433` | 图标贴左上 |

统计口径见 `test/hicon_frame_test.js` 输出（会打印当前处数，便于后续增量发现新写法）。

### 24.4 验证

- **新增** `test/hicon_frame_test.js` **7 通过 / 0 失败**，锁四件事：
  ① `HIcon.build()` 根节点必须是 `Stack()`；② 该 Stack 必须显式 `.width/.height(this.iconSize)`；
  ③ `SymbolGlyph` 与 `Path` 都必须位于 Stack 内；④ 除 `HarmonyIcon.ets` 外全项目禁止直接 new
  `SymbolGlyph`（否则绕过定框）。另附「调用方指定宽高处数」统计（当前 51）。
- `test/booksource_layout_test.js` **63 通过 / 0 失败**：§0 前提断言从「调用方必须 Stack 包裹」
  改为「HIcon 自己定框」；同时剥掉 `//` 注释行再断言，修掉 `build()` 注释里出现
  `.width('100%')` 导致的假失败（原 60/2）。
- 全量 `node test/run-all.js`：**105 文件 / 6899 通过 / 3 失败**，3 条全部是既有本机环境差异
  （`book_source_viewmodel_test`、`bookshelf_viewmodel_test` 的中文 ICU 排序；
  `js_file_api_test` 的 Windows 路径）—— 与 HIcon 改动无关，详见 §1 基线表。
- `assembleHap` **BUILD SUCCESSFUL**（11:08，`entry-default-signed.hap` 19,883,315 B）。
- 设备 `[Empty]`，**本轮未装机**。

### 24.5 装机后必须确认的 4 点（静态验证覆盖不到的）

1. `SymbolGlyph` 在 Stack 正中后，字体基线是否仍视觉偏下 1–2vp（若偏，加 `.offset({ y: -1 })` 微调）。
2. 26 个返回按钮：40vp 触控区里 24vp 图标是否居中获得预期观感（密度是否变松）。
3. `BookSourcePage:1273` 拖拽把手：`draggable(true)` 现在挂在 24×40 的 Stack 上，整行拖拽热区是否仍覆盖。
4. 三处圆底（勾选 / 色块 / 音乐）：圆角与背景现在画在 Stack 上，图标与圆是否同心。

### 24.6 本机编译环境备忘（踩过两次坑）

- **必须用 DevEco 自带 hvigor**：`/d/HarmonyOS/DevEcoStudio/tools/hvigor/bin/hvigorw.bat`，
  并 `export DEVECO_SDK_HOME=D:/HarmonyOS/DevEcoStudio/sdk`、把 `tools/node` 加进 PATH。
  用 `command-line-tools/bin/hvigorw.bat` 会报 `00306042 API level 10+ 版本号必须是字符串`（工具链版本旧）。
- `CompileArkTS` 清理旧中间产物时，若一次删除 ≥50 个 `.ts` 会触发本机 safe-delete 拦截
  （日志里表现为 `Error: [safe-delete][SAFE_DELETE_BULK_CONFIRM_REQUIRED] ... COMPILE RESULT:FAIL`，
  这不是代码错误）。处理：先 `rm -rf entry/build/default/cache` 再编译。
- `build-profile.json5` 会被 DevEco 自动写入本机 `signingConfigs`（含本机绝对路径与密文密码），
  属本地环境产物，**不要提交**。

## 25. 书源搜索资源释放修复（2026-12-07 09:33–09:45）

> 用户报「书源搜索会导致 app 闪退」，随后追问「搜索时是否及时释放了资源」。
> 本节记录排查结论与修复。**闪退根因尚未拿到堆栈证据**，但四个资源缺口是确定的，已全部修掉。

### 25.1 先说结论：不是「不存在资源耗尽」

旧实现有 5 处做对了：`Semaphore.withPermit` 的 `finally release()`、`DomainLimiter`
桶上限 2000 + `pruneIdleBuckets()`、DB `ResultSet` 的 `try/finally rs.close()`、
`runId` 作废旧轮、页面 `aboutToDisappear` 调 `cancel() + setListener(null)`。

但有 4 个缺口，且 12-07 08:52 的 `c6591d0` 把并发从 6 提到 12 后全部被放大：

| # | 缺口 | 旧代码位置 | 后果 |
|---|---|---|---|
| 1 | `cancel()` 只置标志，不碰在飞 HTTP | `SearchViewModel.cancel()` | 退出页面后最多 12 个请求等 `connect 15s / read 60s` 自然超时；HttpClient 虽有 `RequestCancellation.destroy()` 却没人传 |
| 2 | 一次给 4000 个源各建一个 Promise + 闭包 | `search()` 的 `tasks[]` + `Promise.all` | 取消后这些 Promise 仍挂在 VM 上逐个空转，页面销毁也 GC 不掉 |
| 3 | `Semaphore.drainWaiters()` 有但没调 | `Semaphore.ets:143` | 取消后几千个等待者仍被逐个唤醒 |
| 4 | 结果数组无上限 + 每批 `filteredResults()` 重建排序 | `mergeBooks()` / `1398-1450` | 结果越多，每批同步 CPU/内存越重 |

### 25.2 修法（四个缺口一起收）

1. **N 个 worker 取队列**（替代 4000 Promise）：新增 `SearchWorkQueue`，`search()` 只建
   `min(concurrency, runnable.length)` 个 `searchWorker`；取消/新一轮接管时 worker 直接退出循环，
   剩余队列原地丢弃。常驻 Promise 从 4000 降到 N（默认 6）。`peakConcurrency` 改按 worker 数统计
   （单测仍断言 6）。`SearchViewModel` 不再 import/自建 Semaphore。
2. **取消令牌贯穿到真实 HTTP**：
   `AnalyzeUrlParams.cancellation?` → `AnalyzeUrl.cancellation` → `toRequest()` 挂到 `HttpRequest`
   → `HttpClient.perform()` 的 `bind()/destroy()`。`SearchFetcher.fetch()` 加**可选**第二参数
   `cancellation?: RequestCancellation`（发现页/详情页复用同一 fetcher，必须可选以免破坏调用方）。
   VM 维护 `activeTokens[]`：`cancel()` 逐个 `cancel()`，`runOneSource` 的 `finally` 摘除令牌，
   `resetRunState()` 兜底销毁遗留令牌。
3. **搜索专用短超时**：`SEARCH_CONNECT_TIMEOUT=10000`、`SEARCH_READ_TIMEOUT=20000`（普通请求 15s/60s），
   只在 `AnalyzeUrlFetcher` 里设置，不影响详情/目录链路。
4. **结果上限 5000**：`mergeBooks()` 到上限后不再新增展示行（已入列的照常合并来源，进度/统计不变），
   只打一次 warn。
5. **取消终态**：`cancel()` 把 `PENDING` 源统一标 `SKIPPED / 已取消` 并补 `finishedSources`，
   `RUNNING` 源仍由 `runOneSource` 自己结算（避免重复计数）。

### 25.3 验证

- `assembleHap` **BUILD SUCCESSFUL**（12-07 09:41，签名包已产出）。第一次编译报
  `10605999 Type 'RequestCancellation | null' is not assignable to 'RequestCancellation | undefined'`
  （`AnalyzeUrlParams.cancellation` 是可选属性，不接受 null），去掉三元的 null 分支后通过。
- `test/search_viewmodel_test.js` **241 通过 / 0 失败**（含 [5] 取消语义、[2] 并发峰值=6、
  [13] 几千源密集结算）。测试桩补了 `RequestCancellation` 的最小实现。
- **新增** `test/search_resource_cleanup_test.js` **24/0**，静态锁住上述五点，防止改回旧写法。
- 真机：装 09:41 新包（`updateTime=1796607720556`），书架 → 搜索 → 书源搜索 → 输入「斗破」→
  搜索 → 取消/退出，app 全程存活，无闪退。**修复前也用同路径跑到 934/4099 源未闪退**
  —— 再次强调：没有崩溃堆栈，不能说这次修复就是用户那次闪退的根因，只能说资源缺口已补齐。
- 全量 `node test/run-all.js`：**126 文件 / 7131 通过 / 11 失败**。11 项逐条归因，**零新增回归**：
  - 4 项 `UNPARSED`（`douban_detail` / `douban_meta` / `multi_source_parser` / `qq_recommend_parser`）
    是并发跑时输出被交错干扰，**单跑全部通过**（10/10、17/17、23/23、18/18）。
  - 2 项中文 ICU 排序（`book_source_viewmodel` / `bookshelf_viewmodel`）+ 1 项 Windows 路径
    （`js_file_api_test`）是长期既有环境差异。
  - 4 项（`harmony_symbol_icons` 的 `搜索 ›`、`reader_aloud_bar`、`data_change_bus`、
    `webdav_backup_naming`）用 `git stash` 临时移除本轮三个改动后对照 HEAD，**修复前就失败**。

### 25.4 已知边界 / 遗留

- `webView:true` 的书源走 `WebViewFetcher`，那条路径不吃 `RequestCancellation`（数量很少）。
- `run-all.js` 的全量红项比单跑多，部分测试 `UNPARSED` 是并发跑时输出被交错干扰
  （例：`douban_meta_test.js` 单跑 17/17）。已知既有失败另有中文 ICU 排序 2 条、Windows 路径 1 条。
- 本轮未改 `RecommendPage.ets` / `ReaderPage.ets`；`harmony_symbol_icons_test`
  （`搜索 ›` 未 Symbol 化）与 `reader_aloud_bar_test` 的失败用 `git stash` 对照 HEAD 确认**修复前就有**，
  不属本轮回归。

## 26. 本地导入封面兜底 + 网络书未读角标根因（2026-12-07 09:54–10:00）

### 26.1 用户要求

「补全部封面，如果本地失败从豆瓣获取，TXT 直接从豆瓣获取」；同时问「网络书籍为什么没有未读章节数」。

### 26.2 封面兜底（已实现）

根因：全项目只有 `EpubParser` 会产出 `coverPath`（从 OPF manifest 找 cover-image，
复制到 `<workDir>/epub-cover/`）；TXT / MOBI / PDF / UMD 分支从不设置，
导入后 `book.coverUrl = ''`，书架只能显示书名首字色块。

修法：
1. `core/bookmeta/DoubanBookMeta.ets` 新增公共 `coverWithDouban(title, localCover)`：
   本地路径非空直接返回；否则按书名 `fetchBookMeta()` 取 `meta.cover`；网络异常静默降级为空串。
2. 三处导入链路接入：
   - `ImportLocalPage.save()`（单本）改为 async，入库前 `await coverWithDouban()`；
   - `ImportLocalPage.batchImport()`（批量，最多 20 本）逐本兜底，走了豆瓣的留 250ms 请求间隔；
   - `RemoteBookPage.importFile()`（WebDAV 书库导入）同样兜底。
3. 封面查询失败不影响入库（仍按原逻辑落库 + 跳详情页）。

### 26.3 网络书未读角标根因（解释，未改代码）

角标 = `max(totalChapterNum - durChapterIndex - 1, 0)`（`BookshelfViewModel.ets:1269`）。
网络书从搜索页直接「加入书架」时：
`SearchViewModel.addToShelf()` → `BookRepository.addSearchBook(book, [], groupId)` →
`convertSearchBook()` **不设置 `totalChapterNum`**（Book 默认 0），且 chapters 传空数组，
所以角标算出来恒为 0、不显示。

`BookRepository.saveToc()` 会把 `totalChapterNum` 更新为实际目录长度（:824），
所以网络书**进详情页加载过目录之后**角标就会出现；只有「搜索直接加书架、从不进详情」的书一直没有。
若要让这类书也立刻有角标，只能在加入书架时后台拉目录（多一次网络请求，且依赖书源规则可用），
属于产品取舍，本轮未改。

### 26.4 验证

- `assembleHap` **BUILD SUCCESSFUL**（12-07 09:58，签名包已产出）。
- `test/douban_meta_test.js` **19/19**（新增两条：`coverWithDouban('书名', '/sandbox/cover.jpg')`
  直接返回本地路径、空标题返回空串），原有 17 条解析断言不受影响。
- 新包已装机（`hdc install -r` 成功），但**未做真机导入端到端验证**：测试 TXT 只能推到
  `/data/local/tmp/`（`/sdcard/Documents` 与 `/sdcard/Download` 不可写），
  DocumentViewPicker 里选不到；书架更多菜单的 `bindMenu` 也未能在 dump 中取到「添加本地」项。
  接手人如有真机文件可补验：选 TXT → 解析 → 保存 → 详情页/书架看封面是否来自豆瓣。

## 27. 新书后台补目录 + 详情刷新补封面（2026-12-07 10:04–10:20）

> 用户要求两条：
> ① 「只对新加的书异步补目录，失败别阻塞加书架」；
> ② 「书籍详情刷新时，如果封面为空或是自动生成的，则从网络获取」。
> 两条都已实现并编译/单测验证；**设备本轮离线（`hdc list targets` = `[Empty]`），未装机**。

### 27.1 需求①：网络书未读角标 + 新书后台补目录

**根因（两处叠加）**：

1. `BookRepository.convertSearchBook()` 不带 `totalChapterNum`（Book 默认 0）。
   角标公式是 `max(totalChapterNum - durChapterIndex - 1, 0)`（`BookshelfViewModel.ets:1269`），
   所以**即使详情页把 12 章一起传进 `addSearchBook(book, chapters, groupId)` 落了章节表，
   书的 `totalChapterNum` 仍是 0，角标照样不显示**。
   （§26.3 只说了「搜索页直接加书架 chapters 为空」，漏了这一层：带目录入库也不写总章数。）
2. 搜索页直接加书架时 `chapters = []`，连章节表都没有，需要联网补一次目录。

**修法**：

- `BookRepository.addSearchBook()`：
  - `chapters.length > 0` 时同步 `book.totalChapterNum = chapters.length`（一行修掉第 1 层）；
  - `chapters.length === 0` 时 `prefetchShelfTocInBackground(book.bookUrl)`：
    **不 await、吞掉所有异常**，加书架的返回值与耗时完全不受影响。
- 新增 `service/ShelfTocPrefetchRegistry.ets`（**零依赖**）：只放 `ShelfTocPrefetcher` 接口 +
  全局槽位 + `prefetchShelfTocInBackground()`。为什么要这一层：`BookRepository` 不能按书源规则发
  网络请求，而会拉目录的 `BookInfoViewModel` 又反向 import 了 `SearchViewModel / BookRepository`，
  直接 import 会成环。依赖方向保持
  「EntryAbility → 服务 → BookInfoViewModel → Repository → 注册中心」，与
  `BrowserLauncher / AsyncOpRegistry / TtsEngineStore` 的注册方式一致。
- 新增 `service/ShelfTocPrefetcher.ets`：`DefaultShelfTocPrefetcher` 复用
  `BookInfoViewModel.openBook()`（读库 → 读本地目录 → 拉详情 → 拉目录），
  结束后**重新读一行完整实体**再 `saveToc`（避免 `bookDao.update` 把详情未落库的字段清空）。
  三条守卫保证「只对新加 + 不重复」：本地书跳过、`totalChapterNum > 0` 跳过、`origin` 为空跳过。
  补完目录后把 `lastCheckCount` 归零：`saveToc` 会按「全量章数 - 0」记账，而书架
  `cell.isNew = lastCheckCount > 0`，不归零的话刚上架的书会误打「有更新」NEW 标记。
- `EntryAbility.onCreate()` 注册一次 `setShelfTocPrefetcher(new DefaultShelfTocPrefetcher())`。
  单测/离线环境未注册 → 直接 return，不产生网络请求。

### 27.2 需求②：详情刷新补封面

**旧实现的两个问题**：

- `loadDoubanMeta()` 只在 `coverUrl.trim().length === 0` 时回填。书源/豆瓣常直接返回一张
  站点默认灰图（不是空串），条件不成立 → 刷新后仍显示灰图。
- 回填只改 `this.coverUrl`（详情页展示），**没有落库**：详情页换了封面，回到书架仍是首字色块。

**修法**（`BookInfoViewModel`）：

- 新增 `static isPlaceholderCover(coverUrl)`：空串 / 纯空白 → 占位；命中
  `book-default-lpic.gif`、`nocover`、`noimage`、`nopic`、`default_cover`、`placeholder`、
  `blank.gif`、`grey.gif` 等特征 → 占位。只列具体组合，**不用裸 `default`**（会误伤
  `defaultcdn.com` 这类正常域名）。统一小写比对。
- 新增 `refreshCoverFromNetwork()`：仅当「用户没设自定义封面 + 当前封面为空/占位」时联网；
  优先复用本页已查到的 `doubanMeta`，没有才 `fetchBookMeta(title)`；失败静默返回 false。
- 新增私有 `applyNetworkCover(url)`：空串/占位直接忽略 → 更新展示 → **书架里的书
  `updateBook()` 落库**（`DataChangeBus` 会通知书架刷新）→ `downloadCover(true)` 强制重下缓存。
- `loadDoubanMeta()` 改用 `applyNetworkCover()`，条件放宽到 `isPlaceholderCover`，
  首次进页面也能把灰图换成真封面并落库。
- `applyDraft()` 两处封面赋值加 `!isPlaceholderCover(draft.coverUrl)`：
  **书源详情给占位图时不覆盖**，否则刷新一次就把豆瓣兜底的真封面冲掉。
- `BookInfoPage`：
  - `afterLoaded(withDouban: boolean = true)`：刷新时传 `false`，避免一次刷新发两次豆瓣请求；
  - `reload()` → `afterLoaded(false)` + `vm.refreshCoverFromNetwork()`（失败静默，不阻塞刷新）。

### 27.3 验证

- `assembleHap` **BUILD SUCCESSFUL**（12-07 10:17，`entry-default-signed.hap` 17,346,873 B）。
- `test/bookinfo_viewmodel_test.js` **294 通过 / 0 失败**（新增 12 条）：
  - 带目录入库 `writes.books[0].totalChapterNum === 12`（角标根因）；
  - 无目录入库 → 注册的假 prefetcher 被调用一次、收到正确 bookUrl；
    假 prefetcher 主动 `throw` 后 `addSearchBook` 仍正常返回、落库不受影响；
  - 未注册 prefetcher 时加书架照常成功；
  - `isPlaceholderCover` 7 条边界（空/空白/豆瓣灰图/nocover/大小写/正常豆瓣封面/裸 default 域名）。
- 全量 `node test/run-all.js`：**126 文件 / 7144 通过 / 11 失败**。
  11 项与 §25 基线**逐条相同**（4 项 `UNPARSED` 单跑全过：`douban_meta` 19/19、
  `douban_detail` 10/10、`multi_source_parser` 23/23、`qq_recommend_parser` 18/18；
  2 项中文 ICU 排序；1 项 Windows 路径；4 项用 `git stash` 对照 HEAD 确认既有失败）。
  **零新增回归**。
- 设备 `[Empty]`，**本轮未装机**。

### 27.4 装机后要确认的点

1. 搜索页/详情页给一本**没有目录**的网络书加书架 → 书架角标应在数秒内出现（后台补目录完成），
   且加书架动画/跳转不被阻塞。
2. 关掉网络再加书架 → 角标保持不显示，但加书架本身成功（失败不阻塞）。
3. 详情页顶栏「刷新」：找一本封面为空（首字色块）或书源返回默认灰图的书，刷新后应显示豆瓣封面；
   返回书架封面同步更新（落库）。
4. 用户手动设过自定义封面的书，刷新**不能**被网络封面覆盖。
5. 刷新时日志不应出现两次豆瓣搜索请求（`afterLoaded(false)` 已跳过 `loadDoubanMeta`）。

---

## 28. 真机装机验证：封面全链路补齐（豆瓣防盗链 + 封面目录隔离）

**结论先说：§27 遗留的「封面兜底真机未验」已验完，并挖出两个真 bug 修掉了。**

### 28.1 现象（真机 4DT0224C18033421）

书架 6 本里有 2 本封面是**空白框**（《白话易经》《遇见你》），1 本是首字色块
（《大奉打更人》）。进《白话易经》详情：封面空白，但豆瓣资料齐全
（评分 9.7 / ISBN 9789576770968 / 出版社），说明豆瓣接口通、问题在封面这一跳。

### 28.2 根因（两层，都是实测挖出来的，不是猜的）

**① 豆瓣图床防盗链 → 418 + 0 字节**
用临时诊断日志确认：`loadDoubanMeta` 拿到了
`https://img9.doubanio.com/view/subject/m/public/s3140984.jpg` 并已写进 `coverUrl`，
但界面仍空白。PC 侧对照测试：

| 请求 | 结果 |
|---|---|
| 无 Referer | **418**，`size=0` |
| `Referer: https://book.douban.com/` | 200，54158 B |

`fetchBytes` 只带 UA/Accept，所以豆瓣图**永远下载失败**；`downloadCover` 拿到空字节
静默 return，日志里连「缓存失败」都不打（`fetchBytes` 返回 `Uint8Array(0)` 就走空串分支）。

**② 本地书封面目录全项目共用**
`LocalBookLoader.loadEpubToc` 传 `workDir=<filesDir>/epub-extract` →
`defaultOptions` 推出 `coverDir=<filesDir>/epub-extract/epub-cover`。
**所有本地书共用同一个 `cover.jpg`**：后导入的覆盖前一本，目录重建时整批失效。
证据：日志 `GetAsset failed: .../epub-cover/cover.jpg` +
`封面缓存失败: Invalid URL format or missing URL`（拿本地路径当 URL 去下载）。

**③ 判定漏了这一类**
`refreshCoverFromNetwork` 只用 `isPlaceholderCover`（纯看 URL 特征）判占位，
失效的本地路径看起来完全正常 → 直接 `return false`，永远不补。

### 28.3 修复

| 文件 | 改动 |
|---|---|
| `viewmodel/BookInfoViewModel.ets` | 新增 `static coverReferer(url)`：豆瓣域名返回 `https://book.douban.com/`，其余空串；`fetchBytes` 把非空 Referer 写进请求头 |
| 同上 | 新增 `private async coverNeedsNetwork()`：空/占位 → true；http(s) 且是豆瓣图床 → true（URL 正常但直连必 418，必须换本地副本）；其余非 http 路径按 `FileUtils.exist` 判文件是否真在 |
| 同上 | `applyNetworkCover` 改为**先落盘再落库**：`downloadCover(true)` 成功则 `book.coverUrl = 'file://'+cached`，失败才回退远程 URL（书架 `Image` 无法带 Referer，必须靠本地文件） |
| 同上 | `downloadCover` 开头加本地路径直通（`file://` 或裸沙箱路径且文件存在 → 直接返回，不再走网络，消掉「Invalid URL format」噪音） |
| 同上 | `loadDoubanMeta` 的封面回填加 `coverNeedsNetwork()` 守卫，避免每次进详情都白下一张图 |
| `book/LocalBookLoader.ets` | `loadEpubToc` 显式传 `options.coverDir = <filesDir>/book-cover/<md5(书路径)>`，封面按书隔离；新增常量 `EPUB_COVER_ROOT` |

### 28.4 验证（真机）

- 构建 `assembleHap` **BUILD SUCCESSFUL**（10:41，20,666,149 B），装机 `install bundle successfully`。
- 逐本实测：**《白话易经》《遇见你》《大奉打更人》三本封面全部补齐**；
  杀掉进程重启后书架 6 本封面**全部为真实封面图**（落库生效，非内存态）。
- 《白话易经》详情页点「刷新」→ 封面保持、无 JS 异常、日志无「封面缓存失败」。
- 受影响测试（按新规矩不跑全量）：
  - `node test/bookinfo_viewmodel_test.js` → **302 / 0**（新增 8 条：4 条 `coverReferer` 域名判定
    + 4 条静态锁：必须写 Referer 头 / 落库必须存本地副本 / 豆瓣 http 也要重下 / 禁残留 `TEMPCOVER`）
  - `node test/local_book_loader_test.js` → **50 / 0**

### 28.5 遗留 / 注意

- 豆瓣封面落库变成 `file://` 本地路径。若用户清应用缓存，路径失效 → 下次刷新
  `coverNeedsNetwork` 会判「文件不在」并重新补，可自愈。
- 豆瓣按书名匹配可能张冠李戴：《遇见你》匹配到《遇见你之前》（同一部书的豆瓣条目名），
  属可接受误差；后续若要精确可加作者/ISBN 二次校验。
- 本节改动**尚未提交**。

---

## 29. 返回书架自动显示新封面（三个真机 bug）

**需求**：详情页拿到新封面后，返回书架要立刻看到，不能靠重启。

### 29.1 复现方法（可重复执行）

设备上有 `sqlite3`，沙箱可读写，所以能构造确定性场景：

```bash
hdc shell aa force-stop com.wyf.legado
hdc shell "sqlite3 '/data/app/el2/100/database/com.wyf.legado/entry/rdb/legado.db' \
  \"update books set coverUrl='' where name='大奉打更人';\""
hdc shell aa start -a EntryAbility -b com.wyf.legado
# 长按该格 → 书籍详情（自动补豆瓣封面）→ 点左上返回 → 看书架
```

清空 `coverUrl` 后书架显示首字色块，补完封面返回应变成真实封面。

### 29.2 三个 bug（都是靠临时日志 + 库查询定死的，不是猜）

**① 「首次广播」标记把用户真实返回吞掉了**
书架是 `@Component`，拿不到 `onPageShow`，靠 `dcb:tabRevisible` 广播刷新。
原实现用 `firstTabRevisible` 跳过「启动时那次广播」，但该标记**只在收到信号时才清**——
而启动广播常常早于书架注册监听而丢失，标记就永远停在 `true`。
日志铁证：返回书架时 `tabRevisible isActive=true first=true` → 直接 return，reload 根本没跑。
**修**：`aboutToAppear` 里直接置 `false`（本页启动时自己会 reload，不需要那条广播）。

**② LazyForEach 的 key 不含封面**
key 原来是 `${bookUrl}#${isSelected}`。封面换了 key 没换 → 框架复用旧组件，
即使 `dataSource.setCells()` 已 `onDataReloaded`、DB 里也确实是新的 `file://` 路径，格子仍画旧图。
**修**：新增 `private cellKey(cell)`，把实际展示封面（走 `coverOf`，兼容「优先自定义封面」开关）、
未读角标、进度文字、书名都编进 key；网格与列表两处 LazyForEach 同步替换。

**③ 详情页自激循环，顶栏永远「刷新中」**
详情页也订阅 `dcb:books`，而它自己补封面会 `updateBook` → 广播 → `reload()` → `loadDetail()`
→ 再补封面 → 再广播。且 `applyNetworkCover` 内存里留的是豆瓣 **http** 地址，
`coverNeedsNetwork()` 每次都判「豆瓣图要本地副本」→ 重新下载 → 又广播。
**修**：
- `applyNetworkCover` 末尾 `this.coverUrl = stored`（内存展示值与落库值同源）；
- 新增 `lastSelfCoverWriteAt`，`BookInfoPage.onBooksChanged` 在 3s 窗口内忽略自身写入。

### 29.3 改动文件

| 文件 | 改动 |
|---|---|
| `pages/BookshelfPage.ets` | `aboutToAppear` 清 `firstTabRevisible`；新增 `cellKey(cell)`；两处 LazyForEach 改用 `cellKey` |
| `pages/BookInfoPage.ets` | `onBooksChanged` 忽略自身写库（`SELF_WRITE_IGNORE_MS = 3000`） |
| `viewmodel/BookInfoViewModel.ets` | `applyNetworkCover` 设 `coverUrl = stored` + 记 `lastSelfCoverWriteAt`；新增字段 |

### 29.4 验证（真机 4DT0224C18033421）

- `assembleHap` BUILD SUCCESSFUL（10:54，20,665,479 B），装机成功。
- 复现场景跑通：清空封面 → 书架首字色块 → 进详情自动补封面 → **返回书架直接显示真实封面**，
  无需重启；日志确认 `tabRevisible first=false` → `reload begin/done`。
- 详情页顶栏不再卡「刷新中」（修复前实测截图一直显示刷新中）。
- 受影响测试（不跑全量）：
  - `node test/bookshelf_viewmodel_test.js` → **232 通过 / 1 失败**，
    失败项是既有的「作者升序」中文 ICU 排序基线问题（与 §25 基线同源），
    新增 7 条静态锁全过（首次标记必须清 / 必须用 cellKey / key 必须含封面 / 禁旧写法 /
    详情页必须忽略自写 / 内存展示值与落库同源 / 禁残留临时日志）。
  - `node test/bookinfo_viewmodel_test.js` → **302 / 0**。

### 29.5 注意

- `cellKey` 里加了封面后，封面变化会让该格组件**销毁重建**（不是原地更新），
  封面图会重新加载一次。这是刻意取舍：不重建就会继续显示旧图。
- 若以后给书架加「局部更新单格」的需求，走 `notifyItemChanged(index)` 而不是改 key。

---

## 30. PDF 渲染不清晰：定位与修复（真机实测校准）

**结论先说：清晰度损失在「渲染这一跳」，显示端的解码尺寸与插值都是对的。**
根因是**主路径用了没有尺寸参数的 API**，且唯一能指定分辨率的通道被降级成了兜底。

### 30.1 实测数据（设备 4DT0224C18033421，屏 1260×2844）

| 文件 | 旧渲染结果 | 新渲染结果 |
|---|---|---|
| 普通说明书（16 页） | 1240×1858 | **1839×2600**（长边命中 2600 目标） |
| CorelDRAW 拼版稿（1 页，5.5:1） | 4096×744 | 4096×745（已到纹理上限，无法再高） |

旧值说明：无参 `getPagePixelMap()` 出图约 2 px/pt（≈144 DPI），屏宽 1260 px 时
100% 缩放刚好够、**一放大就糊**。

### 30.2 三个根因（都不是猜的）

**① 主路径不能指定分辨率**
`renderByPagePixelMap()` 用 `page.getPagePixelMap()`，SDK 定义里这个接口
**没有任何尺寸入参**（`@hms.officeservice.pdfservice.d.ts:2520-2527`），输出由系统决定。

**② 能指定尺寸的通道被降级**
`getAreaPixelMapWithOptions(matrix, bw, bh, options)` 才是分辨率开关。原先它只在 ① 失败时跑，
因为 `matrix` 区域填的是 `[0, 0, getWidth(), getHeight()]`，而页面可见范围是 **CropBox**，
带偏移时就会渲不全（旧注释记的真机症状「横向纵向都没渲全、原图被截断」）。
SDK 明明提供 `getBox(BoxType.BOX_CROP)`，但**全项目从未调用**（grep 零结果）。

**③ 显示端把宽页拉伸到远超栅格**
`wideWidth()` 按「高度撑满」算宽度：拼版稿 ratio 5.5，用 948 vp 视口高算出约 15600 px 宽，
而栅格只有 4096 px → **3.8 倍硬拉**，满屏糊。

### 30.3 一个被实测推翻的假设

原先以为 bitmap 参数（points）会被系统按设备密度放大成像素，所以猜 `pxPerPoint = 2`。
真机日志实测：**`bitmap 4096pt → 4096px，倍率 1.000`** —— 就是 1:1。
代码改成自适应：首轮按实测回填 `pxPerPoint`，与先验偏差 >15% 时**按实测值重渲这一页**，
所以先验猜错也不会让第一页分辨率不达标。

### 30.4 改动

| 文件 | 改动 |
|---|---|
| `book/PdfRenderService.ets` | 区域渲染升为主路径，矩阵区域取 `getBox(BOX_CROP)`（失败回退整页）；`targetLongSidePx` 默认 2600，bitmap 长边按目标反算且**不低于页面原始尺寸**；新增倍率自校准 + 宽高比自检（容差 5%，允许 90° 旋转）；校准结果每次进程打一行日志 |
| `pages/MangaReaderPage.ets` | `wideWidth()` 增加 `px2vp(图片像素宽)` 封顶，不再拉伸超过栅格；新增 `wideHeight()` 同比例、`objectFit` Fill→Contain；记录每页原始像素宽；补普通页 `onError`；清理重复的 `onError` |
| `book/LocalBookLoader.ets` | 新增 `rebuildPdfPages()`：按源文件重建到**同一批路径**（`pdf-render/<md5>/pageN.png`），不改库 |
| `pages/MangaReaderPage.ets` | 缺图自愈：PDF 页图丢失时重建一次（清缓存/旧版本遗留不再永久空白） |
| `test/pdf_system_render_test.js` | 断言改锁新契约：区域优先 / CropBox / 目标像素 / 自校准 / 截断自检 / 自愈，共 **41 通过** |
| `test/manga_wide_page_test.js` | 断言改锁：px2vp 封顶 / 同比例高度 / Contain，共 **29 通过** |
| `test/local_book_loader_test.js` | 桩表补 `@ohos.file.fs` / `@kit.PDFKit` / `@kit.ImageKit`（原先连模块都加载不了），**50 通过** |

### 30.5 验证（真机）

- 构建 `assembleHap` BUILD SUCCESSFUL，装机成功。
- 拼版稿：清缓存后打开 → 自愈重建 → 直读 PNG IHDR 得 4096×745；截图确认面板文字
  （TEACHING SPEAKERS / 说明书 / 封1 / 01 / 故障检查索引）清晰，不再有 3.8 倍拉伸。
- 普通页：用测试数据造了一本 16 页说明书的书（仅动本地库）打开 → 自愈渲染 → PNG 为
  **1839×2600**，日志 `[PdfRender] bitmap 1300pt → 1300px，倍率 1.000` 后自动重渲到 2600。
  验证完已删除该测试书与章节。
- 受影响测试：`pdf_system_render` 41/0、`manga_wide_page` 29/0、`local_book_loader` 50/0、
  `pdf_lzw_image` 11/0；`pdf_image_chapter` 10/2 —— 两项失败是既有问题（`PdfParser` 未改动，
  断言还在找旧的 `return '.jpg'` 写法），非本轮引入。

### 30.6 遗留（需要决策）

- **拼版稿（5.5:1）现在 1:1 显示**：清晰了，但只占屏幕约 1/3 高度、横向只看到 ~1/3 幅面，
  上下留白多。真正好读要再做一步，两个方向：
  - **按面板切分**：用 4096 栅格检测白色装订缝，切成 20 个子页，并按每个面板的矩形
    从 PDF **矢量重渲**（每个面板都能到 2600 px）——效果最好，工作量最大；
  - **宽页旋转 90° 阅读**：竖屏下长边变成纵向，一屏铺满、竖向滚动，实现成本低很多。
- **放大阅读仍会糊**：栅格是静态的，超过 1× 缩放就是上采样。要彻底解决需要
  「放大时按可见区域重渲染」（`getAreaPixelMapWithOptions` 支持，属于新功能）。
- 工作区里还有**非本轮**改动（`MangaMetaChain.ets`、`ReadRecordDao`、`HomeViewModel`、
  `SearchPage`、`BookInfoViewModel`），本轮未触碰、未提交。
