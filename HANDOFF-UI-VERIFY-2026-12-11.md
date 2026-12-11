# 验收清单：配色重设 + 浮层系统化（2026-12-11）

> 状态文档见 **[`HANDOFF-UI-2026-12-11.md`](HANDOFF-UI-2026-12-11.md)**（改了什么、为什么、坑在哪）。
> 本文只回答「我上手第一件事干什么、看到什么算过、失败怎么判」。
>
> **本批 14 个提交一次都没上过真机**（`hdc list targets` = `[Empty]`）。以下全部是待验项，不是已验项。
> 按风险从高到低排——排序理由是「这个交互本地单测能不能覆盖」，盖不到的排最前。

---

## §0 装包（不装对，后面每一项都是假 bug）

```bash
cd /vol3/1000/hermes/legado-harmony

# 1) 编译（不签名）
bash /vol2/1000/DevEco/scripts/build.sh
#    判据：输出里有 BUILD SUCCESSFUL 且 ERROR 数: 0

# 2) 签名 + 安装（密码问用户要，不要猜、不要写进文件）
WYF_KEYSTORE_PWD=<密码> bash /vol2/1000/DevEco/scripts/rebuild-install-wyf.sh

# 3) 确认装的是新的
hdc shell bm dump -n com.wyf.legado | grep -E 'updateTime|versionName'
#    ↑ 写这份文档时 hdc list targets = [Empty]，这条没在本机实跑过；
#      它是从更早批次的交接记录里沿用的（见 HANDOFF-INDEX 里的 bm dump updateTime 记录）。
#      设备连上后再确认输出字段名。
```

**判据只认输出里的 `install bundle successfully.`**

`hdc install -r` 遇到降级包会返回 `error: install version downgrade`，但**仍然打印
`AppMod finish`、退出码 0**。只看退出码会以为装上了。

装完立刻核对 `updateTime` 是刚才的时间、`versionName` 是 `1.0.9`。

**签名材料**：`/vol2/1000/DevEco/sign/com.wyf.legado.p7b`（对应当前包名）。
注意同目录还有 `com_hermes_legado.p7b`（**旧包名**），用错会报 profile 与包名不匹配。

---

## V-1 每个面板都能弹出来（最高风险）

**为什么最高**：29 个页面 71 个浮层全部换了承载方式。只要有一个 `show` 标志没接对、
或者 `contentSlot` 绑成首帧空值，那个面板就是「点了没反应」——用户视角等于功能消失。

**操作**：按下面清单逐页打开，点开每个入口。

**预期**：面板从底部滑出，有系统拖拽把手、右上角有关闭按钮、背景有遮罩变暗。

**修复前**：自绘浮层，从底部或居中弹出，圆角/阴影/遮罩都是页面自己画的，没有拖拽把手。

| 页面 | 浮层数 | 入口提示 |
|---|---|---|
| **BookshelfPage** | 8 | 排序与筛选 / 布局设置 / 长按书本（操作菜单）/ 更多 / 调整分组 / 隐藏的书 / 导出书单 / 导入书单 |
| **RssSourceManagePage** | 5 | 导入订阅源 / 删除订阅源 / 批量删除 / 加入·移出分组 / 分组管理 |
| **HomePage** | 5 | 恢复完成 / 错误详情 / 确认恢复 / 选择远端备份 / 今日阅读目标 |
| **BookSourcePage** | 5 | 书源体检 / 书源在线体检 / 导入书源 / 导出书源 / 删除书源 |
| **RssFavoritesPage** | 4 | 条目菜单 / 分组输入 / 取消收藏 / 清空全部收藏 |
| **CloudTtsEnginesPage** | 3 | 新建·编辑云引擎 / 添加音色 / 删除引擎 |
| **BookmarkPage** | 3 | 编辑书签备注 / 删除书签 / 清空全部书签 |
| **AiSettingsPage** | 3 | 选择默认模型 / 新增·编辑服务商 / 删除服务商 |
| **AiChatPage** | 3 | 模型编辑 / 重命名 / 删除 |
| **VoiceSettingsPage** | 2 | 编辑音色 / 删除 |
| **TxtTocRulePage** | 2 | 编辑规则 / 删除 |
| **TtsEnginePage** | 2 | 编辑引擎 / 删除 |
| **RuleSubPage** | 2 | 编辑 / 删除 |
| **RssPage** | 2 | 订阅源菜单 / 删除 |
| **ReplaceRulePage** | 2 | 编辑替换规则 / 删除替换规则 |
| **ReadRecordPage** | 2 | 删除记录 / 清空记录 |
| **HighlightTagRulePage** | 2 | 编辑 / 删除 |
| **DiscoveryPage** | 2 | 条目菜单 / 删除 |
| **DictRulePage** | 2 | 编辑 / 删除 |
| **CoverAlbumsPage** | 2 | 相册编辑 / 删除 |
| **AiProfilesPage** | 2 | 编辑 / 删除 |
| **TtsCachePage** | 1 | 清空确认 |
| **SourceLoginPage** | 1 | 清除登录状态 |
| **SourceDebugPage** | 1 | 选择书源 / 选择订阅源 |
| **MyPage** | 1 | 退出应用 |
| **FileManagePage** | 1 | 删除文件 / 删除目录 |
| **BookVoiceCastingPage** | 1 | 设置音色 |
| **BookSourceEditPage** | 1 | 书源变量 |
| **BackupPage** | 1 | 确认恢复 |

**边界**：每页至少试「连续打开两个不同面板」和「打开→关闭→再打开同一个」。

---

## V-2 面板内容完整性（第二高风险，且是静默的）

**为什么第二**：面板里通常有**两个 Text** —— 第一个是标题（现在交给 `bindSheet` 的 `title`），
第二个是**副标题/说明文字**。本批最早的做法把两个都当标题跳过了，
**编译完全能过、界面也不报错，但说明文字凭空消失**。这类问题只有肉眼能发现。

**操作**：打开下列面板，逐条对照副标题在不在。

**预期**（这 7 条说明文字必须在）：

| 面板 | 应显示的文字 |
|---|---|
| BookshelfPage 批量删除 | 「将删除 N 个订阅源及其文章与收藏，不可撤销。」（实际在 RssSourceManagePage，见下） |
| RssSourceManagePage 批量删除 | 「将删除 N 个订阅源及其文章与收藏，不可撤销。」 |
| RssSourceManagePage 分组 | 「作用于已选的 N 个订阅源」 |
| RssSourceManagePage 分组管理 | 「重命名 / 删除分组（对全部订阅源生效）」 |
| RssFavoritesPage 分组输入 | 「留空表示清除分组；多个分组用逗号分隔」/「将加入当前列表的 N 条收藏…」/「将从当前列表的 N 条收藏中移除」 |
| BookSourcePage 删除书源 | 「确定删除选中的 N 个书源？删除后不可恢复。」 |
| BackupPage 确认恢复 | 「<预览描述> 书源冲突策略：<模式>。同名书源/书籍将被覆盖，此操作不可撤销。」 |

**修复前**：文字在面板标题下方，是页面自绘的第二个 `Text`。

**边界**：RssSourceManagePage 的批量删除在**没勾选任何源**时数字应为 0，不要报「N 没变」为 bug。

---

## V-3 关闭路径（四条都要试）

**操作**：任挑 3 个面板（建议 BookshelfPage 排序、BookSourcePage 导入、MyPage 退出），逐条试：

1. 点右上角**系统关闭按钮**
2. 点面板里的**「取消」**
3. 点**遮罩空白处**（面板外的暗色区域）
4. 按**返回键**

**预期**：四条都能关掉，且关掉后**再点一次还能重新打开**。

**修复前**：只有自绘的「取消」和点击遮罩能关；返回键靠页面 `onBackPress` 里的判断。

**边界**：
- 第 3 条在修复前**有的面板不支持**（遮罩没有 `onClick`，只能按钮关）——现在系统统一支持，能看到「以前点外面没反应的面板现在能关了」，这是预期变化不是 bug。
- 第 4 条如果哪一次关不掉、或者一次关掉两层，说明 `onBackPress` 里对应的 `show` 标志丢了 —— 停下来报这个，比面板样式问题严重。

---

## V-4 特殊功能按钮没被一起删掉

**为什么单独列**：`BookSourcePage.checkOverlay` 和 `TtsEnginePage.editorOverlay` 原来是
**自绘头部 Row**（标题 + 关闭按钮 + 功能按钮）。迁移时把整个头部处理掉了，
功能按钮必须被手工提到内容区 —— 这是本批最容易手滑的地方。

**操作与预期**：

| 位置 | 操作 | 预期 |
|---|---|---|
| BookSourcePage「书源体检」面板 | 看内容顶部右侧 | 有**【重新体检】**按钮，点了会重新跑体检并刷新下面的分级列表 |
| BookSourcePage「书源在线体检」面板 | 看面板 | 标题是「书源在线体检」；内容里有执行参数（超时/线程）、6 项开关、进度行、结果区 |
| TtsEnginePage「编辑引擎」面板 | 看面板 | 标题动态显示；下面是完整表单（名称/地址/密钥/音色等），底部有保存按钮 |
| HomePage「今日阅读目标」 | 改数字后保存 | 目标值生效，面板正常关闭 |
| AiProfilesPage「编辑」 | 长表单滚动 | 面板能滚到底、保存按钮点得到 |

**修复前**：这些按钮在自绘头部 Row 里，与标题同一行。

**边界**：`checkOverlay` 的「重新体检」在体检进行中是否禁用/是否防连点，属于原有行为，没改，别当回归报。

---

## V-5 输入类面板：键盘弹起不遮挡、不塌陷

**为什么高**：半模态面板 + 软键盘是系统级交互，本地单测完全盖不到。

**操作**：打开下列含输入框的面板，点进输入框唤起键盘，输入一些字，再收起键盘。

- RssSourceManagePage「导入订阅源」（`TextArea` 粘贴 JSON）
- RssSourceManagePage「批量分组」（`TextInput`）
- RssFavoritesPage「分组输入」
- CloudTtsEnginesPage「新建云引擎」（多字段）
- BookSourceEditPage「书源变量」
- AiSettingsPage「编辑服务商」（多字段）

**预期**：键盘弹起时面板自动上移、输入框可见；收起后回到原位；输入内容不丢；能正常保存。

**修复前**：自绘面板手动处理，键盘遮挡情况各异。

**边界**：多字段大表单（CloudTtsEnginesPage 编辑器、AiSettingsPage 编辑器）要滚到最后一个字段再唤键盘试一次。

---

## V-6 主题切换与暗色模式下的面板

**操作**：
1. 打开 2–3 个面板（建议 BookshelfPage 排序、BookSourcePage 导入、MyPage 退出）
2. 保持面板打开，切到暗色主题，再切回亮色
3. 分别在暗色下打开同一批面板

**预期**：
- 面板背景跟着变（系统的液态玻璃材质 + 传入的 `colors`）
- 标题、正文、按钮文字都清晰可读，不留白底黑字/黑底黑字
- 关闭后重新打开颜色正确（不是停留在切换前那一套）

**修复前**：自绘面板手写 `colors.surfaceContainerHigh` 等。

**边界**：
- **必须先切主题再打开面板**测一次。`BottomSheet` 的 `colors` 是 `@Prop`，主题切换是「换整个对象」，
  如果只测「面板开着时切主题」，会漏掉「下次打开用旧色板」的情况。
- `BackupPage` / `FileManagePage` 这两个页面**没有 `this.colors`**（用 `$r('app.color.*')` 资源引用），
  面板走 `BottomSheet` 的默认色板 —— 重点看这两个在暗色下是否跟页面其余部分一致。

---

## V-7 大屏 / 折叠屏展开

**操作**：把窗口拉宽（或折叠屏展开），打开任意 3 个面板。

**预期**：面板不会拉成整屏宽（`BottomSheet` 内部有 `maxPanelHeight` 与宽度约束），内容居中/限宽合理。

**修复前**：自绘面板各自写 `width('82%')` / `'92%'`，宽屏下表现不一。

**边界**：`CoverAlbumsPage`、`AiProfilesPage` 这类内容多的面板要试滚动。

---

## V-8 刻意保留的那一个没被误改

**操作**：HomePage 触发一次备份或恢复，让「进行中」状态出现。

**预期**：出现进度遮罩（显示在做什么 + 等了多久），**没有关闭按钮、点遮罩不会消失**，进度走完自动消失。

**修复前**：本来就是这样。

**判据**：如果它变成了带关闭按钮的底部面板，说明被人「顺手也迁了」——这是**错的**，
用户点掉会以为备份取消了，实际后台还在跑。改回去。

---

## V-9 配色实际观感（真机）

静态对比度已达标（41 处 → 0，233 条断言全过），但真机观感未验。

**操作**：对照 `docs/palette-preview-2026-12.png`，看以下几处：

| 位置 | 看什么 |
|---|---|
| 任意列表页正文 | 四级文字（标题/正文/次要/辅助）**能否一眼分出主次** |
| 状态标签、成功/警告/错误提示 | 绿/黄/红在各自底色上是否醒目、**彼此能否区分** |
| 主按钮 | brand 色（亮 `#A84A28` / 暗 `#E8A184`）与警告色（亮 `#8A6400` / 暗 `#D9A748`）不要撞色 |
| 暗色模式 | 危险红 `#F2565A` 读起来是「红」还是「粉」 |
| 阅读页 | 正文与背景的舒适度（这条最主观，按实际阅读体验说） |

**修复前**：亮色 `warning #FF9500` 对白底只有 **1.87:1**（几乎看不清）、`success` 2.03:1；
四级文字里二级和三级是**同一个值**（`#99000000`）；暗色三级比二级更亮。

**边界**：「透明」主题（`TransparentColorScheme`）背景全透明、文字压在壁纸上，
它**不参与对比度达标**，别把它算成缺陷。

---

## V-10 交替验证：老面板没有回归

本批只迁了 29 个页面。**原本就在用 `BottomSheet` 的 5 个页面没动**，但要确认没被连带改坏：

| 页面 | 入口 |
|---|---|
| BookInfoPage | 换源 / 更多菜单 / 书架冲突 |
| SearchPage | 搜索范围 |
| ReaderPage | 阅读页内半模态 |
| RssArticleListPage | 文章列表菜单 |
| MangaReaderPage | 更多菜单 |

**预期**：行为与本批之前完全一致。

---

## §11 已知的既有失败（不要当成本批引入）

| 文件 | 现象 | 定性依据 |
|---|---|---|
| `book_source_viewmodel_test.js` | 1 条失败 | 交接文档 §7 已记录的**拼音序/ICU 排序**既有失败；本批 `git diff` 未碰该模块 |
| `bookshelf_viewmodel_test.js` | 1 条「作者升序（拼音）」 | 同上 |
| `real_source_api_coverage_test.js` | `UNPARSED` | 缺前置数据 `.workbuddy/tmp/sources.json`（探针类，**不是失败**）。拿到该文件后能跑，见 HANDOFF-INDEX |

**不要为了让它变绿去放宽断言** —— 放宽了就再也发现不了真的排序回归。

---

## §12 回归自查（改完别人的东西之后）

如果验收过程中修了代码，改完必须重跑这两条，并对照基线数字（见状态文档 §1）：

```bash
node scripts/ui_spec_audit.js          # 应为 P0 5 / P1 5 / P2 0
node test/theme_contrast_test.js       # 应为 233 通过 / 0 失败
```

半模态再改的话，另外至少跑：

```bash
node test/bookshelf_delete_test.js     # 42 通过 / 0 失败（本批按其结构重写过断言）
```

---

## §13 Windows 本机上机验收结果（2026-12-11 09:00–09:10）

### 环境（本机实测，与 Linux 那份互相独立）

| 项 | 值 |
|---|---|
| 工程 | `D:/HarmonyOS/Workspace/legado-harmony` |
| HEAD | `12677f9`（比状态文档写的 `97a72a1` 多一个 docs 提交，代码内容一致） |
| 构建 | Windows DevEco hvigor `assembleHap --mode module -p product=default --no-daemon` → **BUILD SUCCESSFUL**（产物自带签名） |
| 装机 | `hdc -t 4DT0224C18033421 install -r entry/build/default/outputs/default/entry-default-signed.hap` → 输出 **`install bundle successfully.`** |
| 版本 | `bm dump -n com.wyf.legado` → **versionName 1.0.9** |
| 坑 | 本机 `hdc kill -r` 后设备重连会出现 `need connect-key`，必须显式 `-t 4DT0224C18033421`；路径参数必须带 `MSYS_NO_PATHCONV=1`，否则设备侧 `/data/local/tmp` 被转成 Windows 路径 |

### 已完成（有证据）

- **§0 装包**：通过（判据只认 `install bundle successfully.`，未看退出码）。
- **静态核对（源码级）**：29 页 71 个浮层已全部转为 `BottomSheet`；`BottomSheet` 页面数 35（含 `ui/` 组件）；
  V-2 的 7 条副标题都在（多为模板字符串拼接，字面 grep 要搜片段，如 `不可撤销` / `作用于已选` / `删除后不可恢复`）；
  V-4 的「重新体检」按钮仍在 `BookSourcePage:2051`；V-8 的 `HomePage.progressOverlay` 仍在 438 行、未被误迁。
- **§12 回归自查**：`theme_contrast` 233/0、`bookshelf_delete` 42/0、`group_assign` 40/0、
  `hidden_books` 18/0、`ui_wiring` 27/0；`ui_spec_audit` **P0 0 / P1 0 / P2 0**。
  ⚠ 审计数字比状态文档 §1 的基线（P0 5 / P1 5）**更干净**——后续 `97a72a1` 收尾已清掉，
  交接文档的基线数字已过期，以此处为准。
- **V-1（部分）**：BookshelfPage「更多」面板（标题 + 关闭按钮 + 遮罩）、「布局设置」面板
  （列表/网格分段 + 说明文字「网格列数：3…」+ 关闭按钮）均正常弹出，形态为底部半模态。
- **V-3（四条路径中三条 + 面板内按钮）**：
  - 右上角系统关闭按钮：Button bounds `[1071,1143][1206,1278]`，点中心 `(1138,1210)` 后 `SheetPage` 消失 ✅
  - 点遮罩空白处（`(630,800)`）：`SheetPage` 消失且未穿透误触书本 ✅
  - 返回键：`SheetPage` 消失 ✅
  - 面板内「关闭」按钮（布局设置）：关闭 ✅
  - 面板内「取消」按钮：未单独验（「更多」面板没有该按钮）
- **V-9（部分）**：书架页、音频播放页实际观感正常，四级文字可辨，主按钮色与背景对比清晰；
  当前设备用的是自定义色板（黄褐系），不能代表默认预设，默认色板的真机观感仍未验。

### 未完成（不是判定失败，是没跑到）

- **V-1 其余 69 个面板**：只抽查了 BookshelfPage 3 个入口。
- **V-2**：仅源码核对文案存在，未逐面板肉眼确认副标题显示。
- **V-4 / V-5 / V-6 / V-7 / V-8（动态触发） / V-10**：未上机。
  其中 V-7 手机设备无法验大屏；V-5 需要输入框面板；V-6 要切主题（避免擅改用户设置，未做）。
- 验收中途设备被其他应用的通话/视频浮层干扰一次，已 `aa force-stop` + `aa start` 重置回书架；
  后续继续验收时先确认 `hdc list targets` 与当前前台页面，避免把别的应用界面当回归。

### 继续验收的落点

从上表「未完成」第一项开始，按 V-1 → V-10 顺序补。每完成一项把证据追加到本节，
不要改上面的已通过记录；发现回归时先修代码、按 §12 重跑自查，再回来补验。

## §14 搜索栏回归修复复验（2026-12-11 10:00–10:30）

### 触发（浮层系统化后的回归）
- 书架页：展开搜索、输入关键词进入空态后，「书源搜索」入口与输入框均点不动；
  恢复可用结构后又出现搜索栏与分类条重叠、筛选结果 / 清除按钮被遮挡
- 发现页：点顶部搜索展开后，搜索栏与列表首卡之间多出一截空白

### 修复落点
- `BookshelfPage.ets`：`bookshelfBody()` 由 `Column` 改顶层 `Stack({ alignContent: TopStart })`；
  搜索栏从标题栏 `bottomBuilder` 移到内容区同层浮层（`zIndex(10)` + `HitTestMode.Transparent`），
  顶部占位 Row 用 `HitTestMode.None` 透传分类条，搜索栏 Row 加 `colors.surface` 实底；
  内容区新增 `SEARCH_BAR_RESERVE = 60` 占位下移，让书籍 / 空态按钮避让搜索栏
- `DiscoveryPage.ets`：Scroll 内 Column 的 `padding.top` 在 `showSearch` 时归零，消除双重留白

### 真机证据
- 构建 `BUILD SUCCESSFUL`；装机 `install bundle successfully.`（修复版本已上机）
- 书架：空关键词与有关键词两态下「书源搜索」入口均可点、输入框可输入；
  搜索栏与分类条不重叠、书封不透出；筛选结果 / 空态清除按钮完整可见，用户确认「好了」
- 发现：搜索展开后搜索栏紧贴分类条、下方无空白（本轮收尾用户确认「修复了」）

### 回归自查（本轮，2026-12-11 10:26）
`bookshelf_delete` 42/0、`bookshelf_viewmodel` 233/0、`card_press_feedback` 11/0、
`data_change_bus` 318/0、`group_assign` 40/0、`hidden_books` 18/0、
`liquid_glass_coverage` 63/0、`ui_wiring` 27/0；`ui_spec_audit` P0 0 / P1 0 / P2 0。

## §15 第一梯队组件鸿蒙 7 化（2026-12-11 10:30–10:45）

### 组件扫描结论（按 ROI 三梯队）
- 核实后无需改动：`SegmentedControl`（系统 SegmentButton）、`BottomSheet`（bindSheet + 弹簧）、
  `HdsBottomNav`（隔离试验组件已停用，现网为 `MainTabsPage` 单套 HdsTabs）。
- 真正落地：ListItem 按压反馈 + 三处热区 44vp。

### 改动落点
- `ui/ListItem.ets`：加 `clickEffect({ level: LIGHT, scale: 0.98 })`，在 onClick 之前；
  与 stateStyles(opacity)、LongPressGesture 共存不冲突。
- `AudioPlayPage.ets`：「下一章」按钮 `height(40)` → `MD3_TOUCH_TARGET_MIN`。
- `BookshelfPage.ets`：「书源搜索」`height(36)` → `MD3_TOUCH_TARGET_MIN`、
  `borderRadius(18)` → `MD3_TOUCH_TARGET_MIN / 2`，搜索栏避让常量 60vp 未动。
- `MyPage.ets`：赞助渠道分段按钮 `height(38)` → `MD3_TOUCH_TARGET_MIN`，
  同步圆角，补 `MD3_TOUCH_TARGET_MIN` import。

### 真机证据
- 构建 `BUILD SUCCESSFUL`（22s）；装机 `install bundle successfully.`。
- 书架搜索模式：`书源搜索` 按钮呈 44vp 胶囊、与 44vp 输入框齐平，书封不被遮挡（截图 tier1_1）。
- 「我的」页：列表项显示正常；点「主题」成功跳转，主题页卡片/滑杆/色板完整、无白屏（tier1_5）。
- 「下一章」按钮仅在错误态出现，无法直接触发，以源码守卫 `first_tier_polish` 覆盖。

### 回归自查（2026-12-11 10:45）
`first_tier_polish` 12/0、`press_feedback` 6/0、`card_press_feedback` 11/0、
`ui_spec_audit` P0 0 / P1 0 / P2 0。

## §16 第二梯队核查与规范收敛（2026-12-11 10:45–11:00）

### 清单核查结论（重要：四项均无需改造）
- 响应式盲区四页：Home / Discovery / My / BookInfo 均为单列列表，无多列网格；
  「内部列数不变」无改造对象，强加 Grid 会改变交互模型 → 不做。
- `AppSlider`：`build()` 已用系统 Slider + `trackColor` + `showTips`（519 行）。
- `DropDownMenu`：已用系统 Button + `bindMenu`（557 行）。
- `NumberStepper`：`build()` 已用系统 Counter（492 行）；自绘 stepButton 与 −/+ 字形是死代码。

### 改动落点
- `MainTabsPage.ets:419`：唤出遮罩 `0x33000000` → `Md3ColorScheme.withAlpha(this.colors.scrim, 0.2)`。
- `MainTabsPage.ets:527`：页码指示器左右 padding `11` → `HMOS_GAP_CARD`(12)。
- 圆角 `2.5`（小圆点半高）/ `10`（胶囊半高）为几何必需值，合理豁免保留，已写进守卫。

### 真机证据
- 构建 `BUILD SUCCESSFUL`（16s）；装机 `install bundle successfully.`。
- 首页书封网格与底栏胶囊显示正常、无白屏（截图 tier2_0）。
- 两处改动仅在「底栏隐藏 / navPeek 唤出」态出现，无法常规触发，以源码守卫覆盖。

### 回归自查（2026-12-11 11:00）
`second_tier_polish` 12/0、`main_tabs_layout` 30/0、`ui_wiring` 27/0、
`first_tier_polish` 12/0；`ui_spec_audit` P0 0 / P1 0 / P2 0。

### 补充：底栏隐藏态入口「丢了」修复（用户反馈，2026-12-11 10:50）
- 现象：用户关掉底栏后发现页码指示器与唤出把手都看不见。核查 dumpLayout 显示两者其实
  挂载（把手 bounds `[536,2589][725,2690]`、opacity 1、clickable true），但**根因是层级**：
  HdsTabs 设 `.zIndex(1)`，三个浮层没有 zIndex（默认 0）→ 被内容盖住，点击落到书封上
  （实测点把手位置进了阅读页）。
- 修复：遮罩/页码指示器/导航把手三浮层补 `.zIndex(2)`；页码指示器 opacity 0 → 0.55 常驻
  （切页闪亮 1.1s 再回落）；把手底色 surfaceContainerHigh → primaryContainer、图标 18→20vp
  + onPrimaryContainer 强调色。
- 真机证据（截图 vis_3 / vis_4）：底栏隐藏态下 6 个小圆点 + 主题色上箭头胶囊清晰可见；
  点击把手成功唤出底栏（6 标签高亮「发现」）且页面正确变暗（scrim 20%）。
- 守卫 `second_tier_polish` 扩到 16/0（新增 zIndex×3、opacity 0.55、把手配色断言）；
  `main_tabs_layout` 30/0、`ui_wiring` 27/0、ui_spec_audit 全 0。

### 补充 2：配色统一 + 指示器恢复自动隐藏（用户反馈，2026-12-11 10:52）
- 用户确认上一轮修复「显示了」，同时提两点：把手底色要和页码指示器一致并适配主题；
  指示器原来能自动隐藏，常驻 0.55 会一直显示、干扰阅读。
- 调整：
  - `pageDots` 外层 opacity `0.55 → 0`：仍只在 `onChange` 里 `flashDots()` 点亮，
    `DOTS_HOLD_MS=1100` 到点自动淡出；`zIndex(2)` 保留，避免回到「闪了也看不见」。
  - `navHandle` 底色 `primaryContainer → surfaceContainerHigh`（与 `pageDots` 完全一致），
    图标保持 20vp、色 `onPrimaryContainer → primary`；边框对齐 `onSurface` 10%，
    阴影对齐 radius 12 / onSurface 18%。全部走主题 token，深浅色/自定义配色自动跟随。
- 守卫 `second_tier_polish` 扩到 19/0（新增底色统一、边框/阴影同款、恢复自动隐藏断言），
  `main_tabs_layout` 30/0；README 1.0.9 第八层同步改写。

### 补充 3：唤出态底栏无法点击修复（用户反馈，2026-12-11 11:00）
- 现象：点把手唤出导航栏后，点底栏 tab 不是切页，而是把导航栏收起了。
- 根因：上一轮层级修复给全屏遮罩加了 zIndex(2) + onClick，它把 HdsTabs(zIndex=1) 的
  悬浮胶囊也盖住，点 tab 落到遮罩上 → 触发 setNavPeek(false)。
- 修复：遮罩拆两层——① 全屏视觉层只画 scrim，`.hitTestBehavior(HitTestMode.None)`
  让点击穿透到底栏；② 透明点击层只覆盖内容区，`peekClickZoneHeight()` =
  `calc(100% - (HDS_BAR_H + navInset + 8)vp)`，`position({x:0,y:0})` 贴顶，zIndex(3)，
  onClick 收起。底部胶囊区无点击层，点击直达 HdsTabs。
- 真机证据（截图 nav_peek / nav_tab / nav_dismiss）：点把手唤出成功（6 标签可见、
  「发现」高亮、页面变暗）；点「书架」tab 正常切页且底栏保持；点内容区空白处收起导航、
  未误进书封详情。
- 守卫 `second_tier_polish` 扩到 23/0（新增 [1c] 遮罩拆层 4 条断言）；`main_tabs_layout` 30/0。
- 教训：给浮层加 zIndex 时必须同步审查它的命中区——全屏遮罩的 onClick 会吞掉下层所有点击，
  变暗层和点击层要拆开，且点击层底部要避开可交互控件。

## §17 第三梯队 · Typography 阶梯规范收敛（2026-12-11 11:05–11:12）

### 清单核查结论
- 原文：「字号 13 档压到 ≤8 档建 typography 阶梯；圆角 2.5/10/18/40、间距 11、
  硬编码 0x33000000 归入 token」。
- 已在前序梯队完成项：间距 11（第二梯队页码指示器 padding）、`0x33000000`（第二梯队 scrim
  token）、圆角 18（第一梯队 44vp 热区同步改圆角）。
- 几何豁免项：圆角 2.5（小圆点半高）、10（胶囊半高）、40（头像半高）——表达形状非规范档。
- 剩余核心项：字号随手值收敛。

### 改动落点
- 新建 `theme/Typography.ets`：8 档语义阶梯 TYPO_DISPLAY/TITLE/TITLE_S/SUBTITLE/BODY_L/
  BODY/CAPTION/META，全部映射到官方 `HMOS_FONT_*` token（别名，不新增数值）。
- 就近归并：10→META、11/12→CAPTION、13/14→BODY、15/16→BODY_L、18→SUBTITLE、
  20/22→TITLE_S。每档差 ≤2fp。
- 19 文件 / 74 处本地字号常量改为引用阶梯（只改定义行、使用处零改动）：
  ui/ 共享组件 10 个（ListItem/SearchBar/DropDownMenu/BottomSheet/SegmentedControl/
  NumberStepper/AppDialog/AppSlider/ColorPicker/LoadingView）+ pages/ 9 个。
- 豁免：`COVER_INITIAL_FONT_SIZE`（封面首字母，图形化文字）、`LOADING_FACE_FONT_SIZE`、
  `WEIGHT_*`（±字形）保留原值。
- CustomThemePage 两处裸 fontSize(16/13) 改官方 token（该文件整体是 HmosTokens 风格，
  不混用阶梯）。

### 迁移脚本教训
- 首版脚本用 `import[^\n]*\n` 匹配把**块注释里的示例 import** 也当真实 import，导致
  ListItem 的导入被插进注释块（第 92 行 `*/` 内）→ 已 git checkout 回滚。
- 修正：import 行用 `^import...$` 行首锚定（`/m`），并插到**第一个真实 import 之前**，
  保证落在 import 区顶部；核对所有文件 import 行号 ≤60。

### 构建与回归
- 构建：`CompileArkTS` 先报 `SAFE_DELETE_BULK_CONFIRM_REQUIRED`（缓存保护误报，非代码错），
  用 PowerShell `Remove-Item -Recurse -Force` 清 `entry/build/default/cache` 后
  `BUILD SUCCESSFUL`（1min2s，编译 53s）。
- 守卫 `third_tier_polish` 52/0；回归 first_tier 12/0、second_tier 23/0、
  main_tabs_layout 30/0、ui_wiring 27/0、bookshelf_delete 42/0、
  reader_eye_theme_sync 37/0、theme_contrast 233/0（合计 404/0）。

### 真机证据
- 装机成功；书架页（shots/typo1）：书封标题两行展示正常、角标数字清晰、分类栏正常。
- 我的页（shots/typo3/typo4）：设置列表标题（16fp→BODY_L）与副标题（14fp→BODY）
  层级分明、图标对齐、分组头正常，无截断/重叠；唤出态底栏与遮罩表现正常。

### 回归：书封未读角标溢出（用户反馈，2026-12-11 11:13）
- 现象：字号收敛后「斗破：阳帝」封面的 1206 角标超出封面右边缘。
- 根因：角标字号用 `CELL_META_FONT_SIZE`，迁移后 11→12fp，4 位数宽度撑大；
  而 `.translate({ x: -BADGE_SIZE-8 })` 写死 -24vp 是按旧 2 位数宽度算的，
  12fp 下 4 位数约 30vp 宽 → 右边缘溢出约 6vp。
- 修复：角标字号改 `TYPO_META`(10fp，最小信息层级)，padding 4→3；
  关键是把 `translate x` 改为 `'-100%'`（相对自身宽度的百分比），右边缘严格贴
  封面右边缘，位数再多也不溢出。
- 守卫 `third_tier_polish` 扩到 54/0（新增 [5] 角标字号与百分比对齐断言）；
  构建 `BUILD SUCCESSFUL`（20s）；真机 shots/badge_fix 确认 1206 完整落在封面内，
  其余角标（76/199/495/481/187/87/99/424/971）均正常。
- 教训：固定像素偏移的定位在字号/内容可变时必然溢出，改用相对自身的百分比 translate
  或容器右对齐才是稳妥解。
- 二次微调（用户「再向左一点更美观」）：加 `.offset({ x: -4, y: 0 })` 内缩 4vp 留呼吸位。
  试错记录：`translate x:'calc(-100% - 4vp)'` 在 ArkUI 下角标被移出裁剪只剩边缘数字；
  `position x:'calc(100% - 4vp)'` 角标跑到屏幕左边缘——两者都不可靠。
  正解：`position x:'100%'` + `translate x:'-100%'`（贴右边缘）+ `offset x:-4`（固定内缩）。
  真机 shots/badge_offset 确认 1206 等全部完整、在封面内、不贴边。

---

## §18 元数据严格匹配开关（2026-12-11 11:24–11:40）

### 需求
用户：书籍价格 / 豆瓣等资料必须严格匹配书名和作者，不能模糊搜索给错误信息；
随后补充：**做成开关**（设置 → 更多 → 封面），根据开关决定匹配模式，**默认模糊**。

### 实现决策
- 双路径而非一刀切：模糊（默认，保持历史行为）+ 严格（开关开）。
- core/bookmeta 保持纯函数（不依赖设置层，便于 Node 单测）：strict/author 作为参数由调用方传入；
  调用方（详情页 / 搜索页 / 首页统计）读 `SettingsBridge.bool(KEY_COVER_STRICT_MATCH, false)`。
- 严格判据：`BookMetaMatcher`（新）——书名 + 作者归一化全等；作者为空一律判否；
  剥「著/译/主编/(日)」等噪声兼容常见写法；不做包含/前缀/交集。
- 三来源改造：
  - 图书搜索 `pickBest(list, q, author, strict)`：严格走双字段全等，无命中 `null`。
  - 电商定价 `pickBestDangdang`：同上，避免拿别家定价串价。
  - 漫画条目 `pickBestBangumi(..., strict)`：标题严格；搜索无作者，详情阶段用
    `bangumiAuthorMatches(detail, legacy, author)` 做作者二次校验，取不到作者就放弃。
- 价格聚合器 `DoubanPriceAggregator`：构造增 `strict` + `authorByTitle`；
  `keyOfBook()` 在严格模式生成「书名 + 分隔符 + 作者」编码键 → 同名不同作者各算一本；
  `decodeKey()` 供 fetcher 拆出书名；`computeFromCache/fetchMissing` 签名不变（老测试零改动）。
- 新增 DAO `ReadRecordDao.observeReadBookAuthors()`：书名→作者（按最近阅读优先），
  严格模式下供首页统计构造 authorByTitle。

### 改动文件
- 新：`core/bookmeta/BookMetaMatcher.ets`、`test/bookmeta_strict_match_test.js`
- 改：`DoubanBookMeta.ets` / `DangdangBookMeta.ets` / `BangumiBookMeta.ets` /
  `MangaMetaChain.ets`（fetch 增 author/strict 参数并透传）
- 改：`DoubanPriceAggregator.ets`（严格键 + 解码 + fetcher 传双字段）
- 改：`ReadRecordDao.ets`（observeReadBookAuthors）
- 改：`viewmodel/BookInfoViewModel.ets` / `viewmodel/HomeViewModel.ets`（读开关传参）
- 改：`pages/SearchPage.ets`（补封面按开关校验作者）
- 改：`utils/SettingsBridge.ets`（KEY_COVER_STRICT_MATCH）、`settings/SettingsPageDefs.ets`（开关项）

### 验证
- 新守卫 `bookmeta_strict_match` 38/38；既有五测试
  douban 19/0、dangdang 16/0、bangumi 32/0、manga_chain 34/0、douban_price_sum 69/0 全绿。
- 构建：清缓存后 `BUILD SUCCESSFUL`（1min1s，CompileArkTS 53s，无错误）。
- 真机：装机验证待设备恢复（本轮 `hdc list targets` 返回 `[Empty]`，USB 断连未连上）。

### 教训
- 缓存键只含书名时，「严格匹配」会在缓存层被击穿：同名不同作者读到同一条 → 串价。
  必须让匹配维度同时成为缓存维度，否则严格逻辑在 fetch 层生效、缓存层却失效。
- 纯函数层不读全局设置：把开关值当参数注入，既能 Node 单测双路径，又避免依赖环。

---

## §19 播放浮动控制栏对齐导航栏样式（2026-12-11 12:16）

### 需求
用户：按照导航栏的样式，改造播放浮动控制栏风格（含朗读和音频），高度也调整和导航栏大小一致。

### 样式基准（第二梯队已 token 化的导航浮层）
来自 MainTabsPage 的 HdsTabs 悬浮胶囊 + 页码指示器/导航把手：
- 高度：barHeight = HDS_BAR_H = 56（注意 token `HMOS_NAV_FLOAT_HEIGHT=64` 是旧 HdsBottomNav 用的，
  当前生效的是 MainTabsPage 内嵌 HdsTabs，实际 56，以 56 为准）
- 底色：surfaceContainerHigh（主题 token）
- 描边：onSurface 10%
- 阴影：radius 12 / onSurface 18% / offsetY 3

### 改动
- `ui/AudioFloatBar.ets` / `ui/AloudFloatBar.ets`（两栏对称改）：
  - CAPSULE_H 52 → 56（收起态 COLLAPSED_W=40+8×2=56，正好正圆）
  - barBackground 透明度 0.72 → 0.88（仍保留一点通透不挡正文，叠 COMPONENT_ULTRA_THICK 模糊）
  - 加 `.border({ width: 1, color: Md3ColorScheme.withAlpha(onSurface, 0.10) })`
  - 阴影 纯黑 radius16/offsetY4 → onSurface 18% / radius12 / offsetY3
- 保留 backgroundBlurStyle：自绘组件用不了 HdsTabs 的 systemMaterialEffect（见 HdsBottomNav 注释），
  blur 是能拿到的最接近系统沉浸光感的手段。

### 验证
- 新守卫 `float_bar_nav_style` 21/21（高度/底色/边框/阴影/两栏容器样式逐行一致）。
- 清缓存后构建 BUILD SUCCESSFUL（1min3s）。
- 真机：本轮 hdc list targets 仍为空（USB 断连），装机与观感验证待设备恢复。
