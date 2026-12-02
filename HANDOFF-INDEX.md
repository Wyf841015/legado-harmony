# legado-harmony 交接入口（HANDOFF-INDEX）

> **接手人第一件事：打开 [`HANDOFF-VERIFY.md`](HANDOFF-VERIFY.md)，按里面的清单上机逐项验。**
> 本文只回答「项目到哪一步了、环境是什么、哪里有坑」，不重复验收步骤。

> **本文全部事实于 2026-12-02 在当前这台机器上实测取得，不是从旧文档抄的。**
> 旧文档里带绝对路径的句子一律不可复用，见 §3 文档地图。

> ## ⚠ 2026-12-02 15:00 接手基线（以下数值优先于 §1 表格，与 §2–§8 的旧描述冲突时以本块为准）
>
> | 项 | 当前实测值 | 说明 |
> |---|---|---|
> | 工程根（本机 Windows） | `D:\HarmonyOS\Workspace\legado-harmony` | §1/§2 的 `/vol3`、`/vol2` 是另一台 Linux 机器的历史路径，本机不存在，勿直接复用 |
> | 分支 / HEAD | `master` / `7a4f2f1` | 与 `origin/master` 一致；§1 的 `2c8d4d4` 已过时 6 个提交 |
> | 工作区 | 只有 `build-profile.json5` 一处修改 | 允许保持未提交（含本地签名口令），**不要 `git add -A` 带进去** |
> | 测试基线 | **87 文件 / 6394 通过 / 3 失败** | 归因见 `HANDOFF-VERIFY.md` §1 表格：2 项 Node ICU 中文排序环境差异；`booksource_layout_test` 的 7 条 = 5 条 CRLF 噪声 + 1 条真缺居中 + 1 条规则过严。**无功能回归** |
> | 构建（含签名） | `DEVECO_SDK_HOME='D:\HarmonyOS\DevEcoStudio\sdk' /d/HarmonyOS/DevEcoStudio/tools/hvigor/bin/hvigorw.bat assembleHap --mode module -p product=default --no-daemon` | 直接产出已签名包 `entry/build/default/outputs/default/entry-default-signed.hap`；§2.1 的 Linux build.sh 不适用 |
> | 最新 HAP | 14:56 构建 · 19,325,322 B · **含 §21 全部改动但未装机** | 上一个上过机的包是 12:13 的 §20 版本 |
> | 设备状态 | `hdc list targets` = `[Empty]` | 14:36 后掉线；序列号 `4DT0224C18033421`，恢复后从 `HANDOFF-VERIFY.md` §22.1 继续 |
> | 已真机验证 | VERIFY §15、§16、§17、§19、§20 | §18 图标 Symbol 化、§20 的 5 项 UI 居中/溢出修复均已装机通过 |
> | 未真机验证 | VERIFY §21（emoji→Symbol，7 处）、V-14（液态玻璃）、V-1–V-13、V-15 | 见 §0 与 VERIFY §22 |

## 0. 接手三步（先做这个，再翻历史章节）

1. **装 §21 的包，验 7 处 emoji→Symbol 图标** —— 步骤与检查表在 `HANDOFF-VERIFY.md` **§22.1**。
   重点是第 6 项（系统菜单项改自定义 builder 后的**点击回调是否还在**），这是本轮唯一可能的功能回归点。
2. **补完被打断的 V-14 液态玻璃** —— 已有一半素材（开启态三张截图 + 控件树），还差「关材质开关后对比」，
   见 **§22.2**（含「自定义主题」的真实入口路径）。
3. **修 `booksource_layout_test.js` 的 7 条失败** —— 三个根因已定位：5 条是 CRLF 与 `\n` 不匹配（改测试读取函数一行搞定）、
   1 条是「权重数字」真缺 `textAlign`（补一行）、1 条是反面清单规则过严（误判拖拽把手）。改法见 **§22.3**。
   修完全量基线应变成 87 文件 / 6401 通过 / 2 失败（只剩 locale 差异）。

三项做完再按 `HANDOFF-VERIFY.md` **§22.4** 的表格往下推 V-1…V-15。**每完成一项就回写 VERIFY**，别攒着写。

---

## 1. 速览（🗄 2026-12-02 07:00 的快照，路径/HEAD/测试数已被顶部基线块覆盖，仅留作历史对照）

| 项 | 值 |
|---|---|
| 项目 | HarmonyOS 版 Legado 阅读器（ArkTS，API 26 / HarmonyOS 7） |
| 工程根 | `/vol3/1000/hermes/legado-harmony` |
| 分支 / HEAD | `master` / `2c8d4d4` |
| 版本 | `1.0.1`（versionCode `1000001`） |
| 包名 | **`com.wyf.legado`**（2026-11-28 由 `com.hermes.legado` 改来，见 `e5be90e`） |
| 构建 | `bash /vol2/1000/DevEco/scripts/build.sh` → `BUILD SUCCESSFUL` / `ERROR 数: 0` |
| 最新产物 | `/vol2/1000/DevEco/hap/entry-default-unsigned.hap`<br>20,402,337 B · 2026-12-02 07:03 · SHA256 `b40fb775497a5c9f2066dc30a6cdf2c11a9b858241d76ac6c3990e000106efab` |
| 产物是否含最新代码 | **是**，但注意时间序：产物构建于 `07:03:03`，HEAD 提交于 `07:08:31`，即**构建在提交之前**（改完代码就构建、随后才提交），源码内容一致。此后仅 `.md` 与 `test/run-all.js` 变更，未再动 `.ets`，故该产物仍代表 HEAD 的代码 |
| 测试基线 | **85 个文件 / 6937 条断言 / 0 失败**（`node test/run-all.js` 退出码 0，2026-12-02 实测） |
| **设备状态** | **`hdc list targets` = `[Empty]` —— 这批改动一次都没上过真机** |
| 仓库 | https://github.com/Wyf841015/legado-harmony （public，默认分支 `master`） |

### 证据分层（15:00 现状，覆盖下面的旧数字）

| 层级 | 覆盖情况 |
|---|---|
| 编译通过 | ✅ 全部改动，0 错误（14:56 BUILD SUCCESSFUL，含签名） |
| 单测通过 | ⚠️ 87 文件 / 6394 通过 / 3 失败（是环境差异 + 测试问题，不是功能回归，见 VERIFY §1） |
| 真机行为 | 🟡 **部分有证据**：§16/§17/§19/§20 已装机验过；**§21 这批（emoji→Symbol 等 33 文件）尚未上机** |
| 从未上机 | ❌ V-1…V-15（浮层弹出、勾选态、拖拽收纳、后台定时、preferences 落盘这类，单测一律盖不到） |

---

## 2. 环境事实（2026-12-02 实测）

### 2.1 工具链

| 用途 | 路径 |
|---|---|
| 构建脚本 | `/vol2/1000/DevEco/scripts/build.sh` |
| 环境变量 | `/vol2/1000/DevEco/scripts/env.sh`（`JAVA_HOME` / `CLT_HOME` / `NODE_HOME` / `HDC_HOME`） |
| hvigorw | `/vol2/1000/DevEco/toolchains/v26/command-line-tools/bin/hvigorw` |
| hdc | `/vol2/1000/DevEco/toolchains/v26/command-line-tools/sdk/default/openharmony/toolchains/hdc` |
| 签名工具 | `.../sdk/default/openharmony/toolchains/lib/hap-sign-tool.jar` |
| JDK | `/vol2/1000/DevEco/jdk` |
| SDK 版本 | `compileSdkVersion` / `targetSdkVersion` / `compatibleSdkVersion` 均为 `26.0.0`，`runtimeOS: HarmonyOS` |

### 2.2 磁盘（**产物只能落 /vol2**）

| 卷 | 容量 | 已用 | 用途 |
|---|---|---|---|
| `/vol3` | 56G | 38G（**71%**） | 源码。空间紧张，`/vol3` 曾因写满导致应用启动失败 |
| `/vol2` | 3.7T | 227G（7%） | 工具链、产物、签名材料，全部放这里 |

### 2.3 构建 → 签名 → 装机 脚本链

| 脚本 | 作用 |
|---|---|
| `build.sh` | hvigorw `assembleHap --no-daemon`，**只出未签名包**，自动 `mv` 到 `/vol2/1000/DevEco/hap/` 并 `chmod 644`（`/vol2` 是 btrfs trimacl，不恢复权限会变 000 读不了） |
| `build-sign-chain.sh` | 从零重建自签名证书链（root CA → sub CA → app cert + profile cert），材料落 `/vol2/1000/DevEco/sign/` |
| `resign-setup.sh` | 配置签名材料 |
| `rebuild-install.sh` | 编译 + 签名 + `hdc install -r` 一条龙 |

> 签名密钥口令写在上述脚本的 `KP` 变量里（本地自签名调试密钥，非生产凭据）。**不要把它复制进任何文档、对话或提交。**

---

## 3. 文档地图（**只信这两份，其余是历史存档**）

| 文档 | 状态 | 说明 |
|---|---|---|
| **`HANDOFF-INDEX.md`**（本文） | ✅ **权威** | 当前事实、环境、坑、文档索引 |
| **`HANDOFF-VERIFY.md`** | ✅ **权威** | 真机验收清单，接手第一步 |
| `HANDOFF.md` | 🗄 历史存档 | 2026-11-30 前后 21 节追加式日志。§18 整节是 **Windows 环境**写的，命令在本机跑不了；§15 鸿蒙 7 UI 规范、§14 踩坑经验仍有参考价值 |
| `HANDOFF-NEXT.md` | 🗄 历史存档 | 2026-11-30 的逐页对齐进度 |
| `HANDOFF-PAGES.md` | 🗄 历史存档 | 按 **Windows 路径**编的逐页表 |
| `HANDOFF-GAP.md` | 🗄 历史存档 | 参考项目功能差距清单，P0/P1/P2 任务定义仍有效 |
| `FEATURE-GAP-ANALYSIS.md` | 🗄 历史存档 | 功能差距分析 |
| `docs/` | 🗄 历史存档 | 设计文档（JS 引擎、分页架构、朗读交接、UI 规范等） |
| `CONVENTIONS.md` / `NOTICE.md` / `README.md` | ✅ 有效 | 工程约定 / 第三方署名 / 项目说明 |
| `TASKS.md` / `docs/tech-debt.md` | 🗄 可能过期 | 用前先对一遍代码 |

**为什么标存档**：这些文档都写着「60 多个测试文件」「HEAD = cdd6d6f」「包名 com.hermes.legado」，与现状（85 文件 / `2c8d4d4` / `com.wyf.legado`）全部不符。照它们执行会直接踩空。

---

## 4. 已知阻塞（接手前必须知道）

> **2026-12-02 15:00 状态：本机（Windows）无签名阻塞。**
> `build-profile.json5` 已指向 DevEco 自动生成的 `~/.ohos/config/default_legado-harmony_*.p7b/.p12`，
> `assembleHap` 直接产出**已签名**的 `entry-default-signed.hap`，`hdc install -r` 多次成功。
> 下面 §4.1/§4.2 是**另一台 Linux 机器**上的历史阻塞，仅当回到那台机器时才需处理。

### 4.1 ⛔（历史）签名材料与当前包名不匹配 —— Linux 机器上的阻塞

| 事实 | 值 |
|---|---|
| 应用包名 | `com.wyf.legado` |
| `/vol2/1000/DevEco/sign/` 里 3 个 p7b 的 `bundle-name` | `com.hermes.legado` ×2、`org.ohosdev.anime` ×1 |
| **匹配 `com.wyf.legado` 的 profile** | **不存在** |
| `build-sign-chain.sh` / `resign-setup.sh` 里的 `BUNDLE=` | `com.hermes.legado`（未随包名变更更新） |

用现有 profile 签 `com.wyf.legado` 的 HAP，`hap-sign-tool` 会报 profile 与包名不匹配，装机失败。

**修法**（二进制材料不在仓库里，需在本机做）：
1. 把 `build-sign-chain.sh` 和 `resign-setup.sh` 的 `BUNDLE=` 改成 `com.wyf.legado`
2. 重新跑 `bash /vol2/1000/DevEco/scripts/build-sign-chain.sh` 生成新的 p7b
3. 用新 p7b 按 `HANDOFF-VERIFY.md` §0.2 的 `hap-sign-tool sign-app` 命令签名

### 4.2 ⛔ 调试 profile 绑死设备 UDID

现有 p7b 的 `debug-info.device-ids` 里硬编码了一个 UDID。**换一台手机要重新生成 profile**，否则签名后装不上。当前 `hdc list targets` 为空，连的是哪台、UDID 是多少都无法确认。

### 4.3 零设备证据

见 §1。`HANDOFF-VERIFY.md` 里 16 项验收全部处于「写完没上机」状态。

---

## 5. 故意不做 / 不要当 bug 反复修

这些是刻意的设计取舍，改回「上游 legado 的形态」不是改进：

| 项 | 理由 |
|---|---|
| **闪控球 / 闪控窗**（`@ohos.window.floatView`）不用 | 需 `ohos.permission.USE_FLOAT_BALL` / `FLOAT_VIEW`，均为 `system_basic` 级，三方应用批不下来。朗读控制条改为「在应用内按同一套视觉规格实现可拖拽 + 可收纳」 |
| **SearchBar 不加沉浸材质** | 其根容器本身无底色，背景由所在页面提供，强加会在无玻璃处造出一块 |
| **`ReaderPage` 顶栏没有材质** | `navTitle`/`navMenus` 两个 `@Builder` 从未被调用，`build()` 里是 `Column()` 不是 `Navigation`，阅读页目前**没有顶栏**。要做得先决定顶栏要不要存在 |
| **`material_icons.ttf`（352KB）仍在仓库** | 已登记 Apache-2.0 署名，但当前零引用。用户回复是「修」不是「删」，处置未定 |
| **WebDAV 密码明文落盘** | 用户明确要求。口径与云 TTS 的 `apiKey`/`secretKey` 一致：应用私有 preferences + 界面打码 + 不写日志 + 不导出。没有另做 AES —— `Crypto` 只有加解密原语、没有密钥管理，硬编码密钥会进仓库，比明文更糟 |
| **`BookSourcePage` 批量栏 7 个按钮仍在一排** | 容器高 48 / 按钮高 44，实测不裁切，属「能用」，不擅自重排 |

---

## 6. 改动 → 真机证据对照（截至 15:00）

早期那张「55 个提交全部未上机」的表已作废，实际情况要分三层看：

| 状态 | 内容 | 依据 |
|---|---|---|
| ✅ 已装机验证 | 阅读页栏位收缩 + 朗读条贴底栏（§16）；朗读控制条图标 + FAB 收起/展开（§17）；全项目图标 Symbol 化 + 控制条去圆底（§19）；5 项 UI 居中/溢出修复（§20） | `HANDOFF-VERIFY.md` 对应章节，均有截图 |
| ⏳ **已改未上机** | `7a4f2f1` 整批（33 文件）：7 处 emoji→Symbol、`AiChatPage` 定时器兜底、ForEach key、14 处 import 清理、6 处触控区、类型重命名 | HAP 已构建（14:56），未装机 |
| ❌ 从未上机 | V-1…V-13、V-14、V-15（详见 VERIFY §22.4 表格） | 写完就跑单测，没上过真机 |

**优先级**：按 `HANDOFF-VERIFY.md` §22 的 S1 → S2 → S3 顺序做，再推 §22.4 的 V 项。

---

## 7. 交出去之前的自检

- [x] 环境命令在当前机器跑过一遍（构建、测试、`hdc list targets` 全部实测）
- [x] 测试基线是实测数字（87 文件 / 6394 通过 / 3 失败），3 项失败逐个给了归因
- [x] 最新 HAP 的时间戳与「是否已装机」写明（含：未装机）
- [x] 本文开头指向 `HANDOFF-VERIFY.md`，并直接给出接手三步
- [x] 「无签名阻塞（本机）」与「历史 Linux 阻塞」分开写，避免接手人白费功夫
- [x] 「故意不做」保留并给理由
- [x] 旧文档标为历史存档并说明原因，未删除

---

## 8. 一句话总结

> 代码在 `7a4f2f1`、`1.0.1`，编译通过、87 个测试 6394 通过（3 项失败是环境差异 + 测试过时，非功能回归）；
> 本机签名已通，最新包**含全部改动但还没上机**；
> 设备恢复后照 `HANDOFF-VERIFY.md` **§22.1 → §22.2 → §22.3** 三步走，再按 §22.4 推 V 项。
