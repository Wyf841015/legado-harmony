# 交接：配色重设 + 浮层系统化（2026-12-11）

> ## 接手人第一件事
> 打开 **[`HANDOFF-UI-VERIFY-2026-12-11.md`](HANDOFF-UI-VERIFY-2026-12-11.md)**，按 §0 装包、按 V-1…V-9 逐项上机。
> **本文只回答「改了什么、为什么这么改、哪里有坑、还剩什么」，不重复验收步骤。**
>
> 更早批次的验收仍在 [`HANDOFF-REALDEVICE-VERIFY-2026-12-03.md`](HANDOFF-REALDEVICE-VERIFY-2026-12-03.md)
> 与 [`HANDOFF-VERIFY.md`](HANDOFF-VERIFY.md)，**大部分仍未上机，依然有效**。
> 项目总入口与文档地图见 [`HANDOFF-INDEX.md`](HANDOFF-INDEX.md)。

---

## 0. 本批做了什么（一句话）

**两件事**：①把配色体系按 WCAG 重做了一遍（语义色全部达标 + 拉开文字层级 + 修一处超范围色值 bug）；
②把 **29 个页面里的 71 个自绘浮层**迁到系统半模态 `bindSheet`，剩下 2 个未迁（各有理由，见 §4.2）。

14 个提交（3 个配色 + 11 个浮层），`+3980 / −4316` 行。

| | 迁移前 | 现在 |
|---|---|---|
| 自绘浮层 | 73 个 | **2 个**（见 §4.2，各有保留理由） |
| 已迁移的 SheetContent 浮层 | 0 | **71 个**（29 个页面） |
| 用 `ui/BottomSheet` 的页面 | 6 个 | **34 个** |
| 资源层对比度不达标项 | 41 处 | **0** |
| 预设色板对比度不达标项 | 21 处（10 套色板） | **0** |

---

## 1. 环境事实（2026-12-11 08:30 在本机实测，不是抄的）

| 项 | 值 |
|---|---|
| 工程根 | `/vol3/1000/hermes/legado-harmony` |
| 分支 / HEAD | `master` / **`97a72a1`** |
| 远端 | `origin/master` 落后 11 个提交（**未推送**，见 §7） |
| 版本 / 包名 | `1.0.9` / **`com.wyf.legado`** |
| 构建 | `bash /vol2/1000/DevEco/scripts/build.sh` → 看 `BUILD SUCCESSFUL` 与 `ERROR 数: 0` |
| 最新产物 | `/vol2/1000/DevEco/hap/com.wyf.legado-1.0.9-20261211-082910.hap`<br>23,251,500 B · 2026-12-11 08:29:10 · SHA256 `db0e2ccc…58e` |
| 产物是否含 HEAD | **是**。源码最后改动 08:26:46，产物 08:29:10 晚于它；此后工作树无源码改动 |
| **产物是否签名** | **否**。`build-profile.json5` 里 `signingConfig` **0 处**，`build.sh` 只编译不签名（`SignHap` 7ms 空跑）。**装不上机**，必须走 §2 重签 |
| 签名材料 | `/vol2/1000/DevEco/sign/` —— `com.wyf.legado.p7b`（**与当前包名匹配**）、`com.wyf.tvbox.p7b`、`com_hermes_legado.p7b`（旧包名，别用错）、`selfsign-*.cer/p12` |
| 重签脚本 | `WYF_KEYSTORE_PWD=<问用户要> bash /vol2/1000/DevEco/scripts/rebuild-install-wyf.sh` |
| **设备状态** | **`hdc list targets` = `[Empty]` —— 本批 14 个提交一次都没上过真机** |
| 审计基线 | `node scripts/ui_spec_audit.js` → **P0 5 / P1 5 / P2 0**（每批改完都复查，与本批前完全一致，**不是新引入**） |
| 测试基线 | **182 个文件 / 9536 条断言通过 / 5 个未通过**（fail-closed 逐文件跑，2026-12-11 09:05 实测）。5 个逐项定性见 §1.1 |
| **有效基线** | **182 文件 / 3 个未通过**（2 个既有 + 1 个缺数据；本批引入的 2 个已修） |

### 1.1 测试基线里 5 个非 PASS 的逐项定性

| 文件 | 现象 | 性质 | 处置 |
|---|---|---|---|
| `book_source_viewmodel_test.js` | EXIT1，1 条拼音序 | **既有失败**（更早交接文档 §7 已记录，本批 `git diff` 未碰该模块） | **不要去改松断言** |
| `bookshelf_viewmodel_test.js` | EXIT1，1 条「作者升序（拼音）」 | 同上 | 同上 |
| `group_assign_test.js` | EXIT1（浮层已挂到页面上 / groupPickerOverlay 已定义） | **本批引入**：断言绑了旧方法名 `groupPickerOverlay` | **已修**：判据改指 `if (this.showGroupPicker) { BottomSheet({` 与 `groupPickerSheetContent()`，重跑 **40 通过 / 0 失败** |
| `hidden_books_test.js` | EXIT1（有 hiddenBooksOverlay 弹窗） | **本批引入**：同上 | **已修**：改指 `hiddenBooksSheetContent()`，重跑 **全部通过** |
| `real_source_api_coverage_test.js` | UNPARSED | **不是失败**：缺前置数据 `.workbuddy/tmp/sources.json`（探针类，拿到该文件即可跑） | 见 HANDOFF-INDEX；别当成回归 |

另：`ui_wiring_test.js` 也绑了旧名（`resultDetailOverlay` / `errorDetailOverlay`），
基线的字母序在跑完 `u` 之前就报了这一个 —— **已修**（改指 `resultDetailSheetContent()` /
`errorDetailSheetContent()`，重跑 **27 通过 / 0 失败**）。

> **这正是本批最容易漏的地方**：换实现形态时，`test/*.js` 里那些**源码级 grep 断言**会集体失效，
> 而它们分散在各文件、不会一次报出来。改完浮层后务必 `grep -rn 'Overlay' test/*.js` 全扫一遍，
> 一处一处改判据（**不删、不放松**），不要等到接手人上机时才发现。

**密码规则**：`WYF_KEYSTORE_PWD` 不在仓库里。问用户要，通过环境变量传，**不要猜、不要写进任何文件**。

---

## 2. 装包步骤（含「怎么确认装对了」）

```bash
# 1) 构建（不签名）
bash /vol2/1000/DevEco/scripts/build.sh

# 2) 签名 + 安装（密码问用户）
WYF_KEYSTORE_PWD=<密码> bash /vol2/1000/DevEco/scripts/rebuild-install-wyf.sh

# 3) 确认装的是新的（别只信「装完了」）
hdc shell bm dump -n com.wyf.legado | grep -E 'updateTime|versionName'
```

**判据只认输出里的 `install bundle successfully.`** —— `hdc install -r` 遇到降级包会返回
`error: install version downgrade`，但**仍然打印 `AppMod finish`、退出码 0**。别被退出码骗了。

装完立刻检查 `updateTime` 是不是刚才的时间。装的是旧包时，后面每一项验收都是假 bug。

---

## 3. 配色改了什么、为什么

### 3.1 起点：审计出 41 处不达标

按 WCAG 2.1 跑了 22 套色板 × 8 个表面 + 两份 `color.json`（各 36 token），带 alpha 的前景先合成到背景再算。
判据沿用项目既有口径：正文 ≥ 4.5、大字号 ≥ 3.0、控件背板 ≥ 2.2，`onSurface/surface` ≥ 7.0，`outline` ≥ 3.0。

三类问题：

| 类别 | 实例 |
|---|---|
| **语义色当文字完全不行** | 亮色 `warning #FF9500` **1.87:1**、`success #64BB5C` **2.03:1**、`warn #ED6F21` 2.60、`danger #E84026` 3.45 |
| **文字层级是扁的、暗色甚至是反的** | 亮色 `font_secondary` = `font_tertiary` = `#99000000`（都 5.58:1，同档）；暗色 `text3 #B3FFFFFF`(10.02) **比** `text2 #A9FFFFFF`(8.94) **更亮** |
| **一处超范围色值（真 bug）** | `ThemeTokensLight` 的 `onSurface` 写成 `0xFFE5000000` —— 9 个 hex 位，超出 32 位 ARGB，`>>24` 取 alpha 得 0x00（全透明） |

### 3.2 改法

语义色一律按「能当正文文字用」定深度（Material 700/800 档），文字层级重新拉开成严格递减：

```
亮色  success #64BB5C→#236B26   warn #FF9500→#8A6400   danger #E84026→#C62828   brand #B25534→#A84A28
暗色  success #4EB35A→#6BCB77   warn #DB6B42→#D9A748   danger #D94838→#F2565A
文字层级  亮色 15.8 → 7.5 → 5.6 → 4.6    暗色 21.0 → 10.6 → 7.8 → 5.7
```

`ThemeTokens` 是页面 `resolveColors()` 的 fallback 入口，**只改预设表不改它，界面颜色根本不会变** ——
所以 `color.json` / `ColorScheme.ets` / `ThemeTokens.ets` 三处是一起改的。

其余 10 套预设（21 处）保持色相 H 与饱和度 S 不变，只用二分找「刚好跨过门槛、离原值最近」的亮度 L，
视觉上几乎无感。例：`Lemon.primary #867413→#7E6D12`。

### 3.3 一个只有「看图」才能发现的问题

数值全绿之后，把色板渲染成预览图看，发现亮色 `brand #A84A28` 与 `warn #96400A` **色相完全相同（都 16°）**，
各自对背景 5.7 / 5.9 都合格，但**并排放就是同一个颜色**，警告语义根本传达不出来。

> **对比度保证的是「前景 vs 背景」可读性，管不了「两个前景色彼此能不能分开」。**
> 这条差点被漏掉，是靠 `docs/palette-preview-2026-12.png` 看出来的。

于是只动色相不动亮度策略：warn 16°→43°（琥珀）、暗色 warn 20°→39°（金黄）、danger 6°→358°（正红）。
拉开后色相差 19–27°，一眼可辨。

### 3.4 Transparent 主题是刻意排除的

`TransparentColorScheme` 有 38 处「不达标」—— 它**设计上就让背景全透明**（`background/surface` 为 `0x00000000`），
文字压的是用户壁纸，对比度本来就无法由配色保证。这与技能里「全屏遮罩上的文字」属同一类例外，**不是缺陷，不要去改**。

---

## 4. 浮层迁了什么

把 **29 个页面里 71 个**页面内自绘浮层（`if (this.showXxx) { this.xxxOverlay() }` + 手写遮罩/面板/圆角/阴影）
迁到项目**已有但只被 6 个页面用**的 `ui/BottomSheet`（底层 `bindSheet`）。

换来的是框架负责的部分：系统遮罩、上滑/下滑动画与拖拽把手、关闭按钮、
**液态玻璃材质（`SheetOptions.systemMaterial` / `GlassScene.BOTTOM_SHEET`）**、安全区自动避让、无障碍焦点管理。

统一形态：

```ts
if (this.showXxx) {
  BottomSheet({
    show: true,
    title: '标题',
    sheetHeight: XXX_SHEET_HEIGHT,
    showClose: true,
    showEmptyHint: false,
    colors: this.colors,            // 页面没有主题对象时不要传（@Prop 有 defaultColors()）
    onClose: (): void => { this.showXxx = false; },
  }) {
    this.xxxSheetContent()          // 原面板内容原样搬进来
  }
}
```

### 4.1 必须保持的

- **`onBackPress` 逐层关闭全部保留** —— 这比换组件更要紧，一个 `show` 标志都不能少
- **用条件挂载**（`if (show) { BottomSheet({ show: true }) }`）而非常驻挂载：
  常驻时 `contentSlot` 只绑首帧，后续 vm 变化不重绘（这是 BottomSheet 源码注释里记着的坑）
- 面板内容（`MdListItem` 列表、输入框、按钮行）原样保留，功能未动
- 组件对外 API 未改

### 4.2 剩下没迁的 2 个（都有理由，不要「顺手补上」）

| 浮层 | 理由 |
|---|---|
| `HomePage.progressOverlay`（`backupBusy`） | **刻意保留**：「备份/恢复进行中」的进度提示。改成带遮罩和关闭按钮的半模态，用户点掉会以为操作取消了，实际后台还在跑。按技能「**进行中的状态不要拦**」 |
| `MyPage.sponsorOverlay` | **不在本次目标内**：赞助图查看器，面板首项是 `Image`（点图放大/长按识别），形态是「看图」而不是「标题 + 列表」。`bindSheet` 能装，但半模态的拖拽把手 + 关闭按钮对图片查看是干扰。要改的话应走 `bindContentCover`（全屏覆盖），属另一类改造，别按本批模板硬套 |

另注：`MyPage` 的反馈弹层是**独立组件** `FeedbackDialog({...})`（不是 `xxxOverlay()` 方法），同样不在本批范围。

---

## 5. 脚本化批量改 `.ets` 的 6 条铁律（本批血泪，务必沿用）

本批大量改动是脚本做的。以下每条都是实际翻过车的，不是理论。

### ① 绝不用字符偏移切片，也用不了「整行剥离」

```python
# ✗ 长度一变，后续 match 的 start/end 全失效 —— 实测吞掉一个 class 声明、少一行
text = text[:m.start()] + new + text[m.end():]
```

同理，提取标题不能按「整行去掉 `Text(` 前缀」：有的文件把标题和样式写在**同一行**
`Text('确认恢复').fontSize(...).fontWeight(...)`，整行剥离得到 `'确认恢复').fontSize(...)`，
直接当 `title` 用是语法错，还曾把内容切歪、代码跑出类外（`arkts-no-standalone-this`）。
**要用字符级括号匹配定位 `Text(...)` 在行内的真正闭合点。**

### ② 三处边界都要靠「语法结构」，不能靠行首字符或缩进

| 找什么 | 错法 | 对法 |
|---|---|---|
| 标题结束 | 「下一行行首是不是 `.`」→ 跨行三元 `Text(a ? b :\n (c ? d : e))` 会在第二行就停，把表达式尾巴留成语法垃圾 | **圆括号深度** |
| 面板结束 | 「第一个 6 空格缩进的 `}`」→ 面板内有 `List`/`ForEach`/嵌套 `if` 时提前截断 | **花括号深度** |
| 关闭语句 | 只认最后一个 `.onClick` 块 → 不少对话框的遮罩**没有 onClick**（只能按钮关闭） | 优先最后一个 `.onClick`，没有则退化为全方法体扫描 |

另外两类特例：
- 面板首项可能是**注释**（`// 标题：订阅源名称`）或 **`Row()` 自定义头部**（标题 + 关闭 + 功能按钮），
  要求「首项必须是 `Text(`」的脚本会安全拒绝 —— 那就手工处理，不要放宽判据硬改
- 关闭可能走**封装方法**（`this.resetDelete()`）而不是 `this.X = 空值`；
  `deleteId` 这类字段的关闭值是**数字 `0`** 而不是 `''`

### ③ 常量必须插在「最后一个 `from '…';` 行」之后

连踩两次：按「第一个 `@`/`struct` 前的最后一个 `;`」会落进顶层 `function` 体内的局部 `const`（实测插进 `subjectLabelOf`，报 `Cannot find name`）；
按「以 `import` 开头的行」会插进**跨行 import 中间**（报 `arkts-no-comma-outside-loops`）。

### ④ 写盘前硬校验 `{` / `}` 计数，不等就拒写

```python
if src.count('{') != src.count('}'):
    print('括号不平衡，不写盘'); return 1
```

这条单独列，因为**它拦下了 3 次半成品**。没有它就会像最早那批一样一次性写出 108 个编译错误。

### ⑤ 一次只改「一个」单元，改完重新扫描

预先收集所有目标再逐个处理，第一个改完行号就全变了 —— 实测第二个直接 `IndexError`。
正确做法：**每次只处理一个，写盘后重新扫描，外层循环到没有可改的为止。**

### ⑥ 元数统计陷阱：判断「是否已存在」要看定义不看引用

```python
# ✗ 页面里已经有 `sheetHeight: XXX_SHEET_HEIGHT`（引用），于是被判成「已定义」而跳过 → 常量从未写入
if not any(cname in x for x in lines): ...
# ✓ 只认定义行
if not re.search(rf'^\s*const {cname}\s*:', src, re.M): ...
```

同类：验证产物有没有更新要看 mtime，不能看「命令成功」；判断测试过没过要解析输出，不能看退出码。

---

## 6. 剩余待办（按 ROI 排，有具体位置）

第一批（最大项）已经做完。剩下这些都没开始：

### 6.1 第二批：小改动、可机器判定

| 项 | 位置 / 现状 |
|---|---|
| **响应式盲区** | `HomePage` / `DiscoveryPage` / `MyPage` / `BookInfoPage` 无自身响应式（`BookshelfPage` 已做：用 `onAreaChange` 自己算列数交给 ViewModel）。大屏/折叠屏展开时这些页内部列数不变 |
| **热区不足 44vp** | `AudioPlayPage:888`（40vp）、`BookshelfPage:1379`（36vp）、`MyPage:687`（38vp） |
| **字号非阶梯** | 审计报 13 档，规范 ≤8 档；全局 |
| **圆角非规范档** | `2.5 / 10 / 18 / 40` 不在档位上；全局 |
| **硬编码色值** | `MainTabsPage` 有 `0x33000000` |
| **间距非网格** | `MainTabsPage` 的 `11` |
| **动效时长 0ms** | `ui/HdsBottomNav` |

### 6.2 第三批：动效覆盖

**80 个页面里 50 个完全没有动效 API**（`animateTo` / `Curve.` / `transition` / `springMotion` 一个都没有）；
`ui/` 24 个组件只有 4 个含动效。现有分布：`Curve.*` 32 文件、`animateTo` 5、`TransitionEffect` 4、`springMotion` 4。

**杠杆点在共享组件层，不要逐页改**：先给 `ui/ListItem`、`ui/BottomSheet`、`ui/HdsBottomNav` 这几个
高频组件统一加转场/按压动效，再挑用户停留久的页面（阅读/书架/详情）单独补。

### 6.3 官方形态的取舍（这是「刻意不做」，不是缺口）

`GridRow`/`GridCol` 全项目 0/1 处，实际走 `BP_WIDTH` + 手写断点（73 个文件在用，`BreakpointObserver` 已建）。
功能等价，**不要为了「符合官方形态」推倒重来** —— 除非某个页面确实需要 `GridRow` 的断点栅格能力。

---

## 7. 推送状态

```bash
cd /vol3/1000/hermes/legado-harmony
git log --oneline origin/master..HEAD        # 11 个（截至本文件写完时）
git push origin master                       # 直连成功后仍需核对
```

直连 GitHub 在本机间歇性报 `GnuTLS recv error (-110)`。对策：

```bash
git push https://gh-proxy.com/https://github.com/Wyf841015/legado-harmony.git master
```

**走代理 URL 推送后 `origin/master` 不会更新**，于是 `rev-list origin/master..HEAD` 仍报「未推 N 个」——
别据此重新推，也别当成失败。对齐 tracking ref：

```bash
git fetch https://gh-proxy.com/https://github.com/Wyf841015/legado-harmony.git master:refs/remotes/origin/master
```

判据始终是「**远端实测 SHA == 本地 HEAD**」，不是 `rev-list` 那个计数。
`ls-remote` 取不到时要判「没查到」还是「没有」，**取进变量后显式判等**。

---

## 8. 本批的诚实声明

1. **零设备证据。** 14 个提交一次都没上过真机（`hdc list targets` = `[Empty]`）。
   编译通过只证明语法，不证明行为。半模态的观感、动画、材质、安全区避让**全部未验**。
2. **配色未做视觉验收。** 静态对比度达标 + 预览图看过，但真机上的实际观感（尤其暗色和液态玻璃叠加）未验。
3. **自动化脚本的正确性靠编译兜底。** 6 条铁律是从翻车里总结的，但没被穷举证明 ——
   遇到新形态仍可能出错。**每改一页就编译一次**，不要连续改多页再一次编译（本批第一次这么做就出了 79 个错误且无法定位）。

## 9. 相关文件

| 文件 | 说明 |
|---|---|
| `entry/src/main/ets/theme/ColorScheme.ets` | 11 套预设色板（1446 行）；`TransparentColorScheme` 故意全透明 |
| `entry/src/main/ets/theme/ThemeTokens.ets` | 页面 fallback 入口 —— 改色**必须**同步这里 |
| `entry/src/main/resources/{base,dark}/element/color.json` | 各 36 个 token |
| `entry/src/main/ets/ui/BottomSheet.ets` | 系统半模态封装（22KB），本批 34 个页面在用 |
| `docs/palette-preview-2026-12.png` | 色板预览图（亮/暗：品牌语义色 + 四级文字 + 表面层级 + 真实卡片） |
| `scripts/ui_spec_audit.js` | 机器审计（字号/圆角/热区/材质覆盖/无障碍），**不含对比度** |
| `test/theme_contrast_test.js` | 233 条对比度断言 |
| `test/bookshelf_delete_test.js` | 书架浮层测试，本批按其结构重写了 6 条断言 |
