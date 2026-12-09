# 真机功能测试问题记录（第 2 轮：功能，非 UI）

设备：HBN-AL00 / API26
版本：commit a268a57（鸿蒙7蓝主题已生效，书架/分类/按钮/底栏均变蓝）
测试时间：2026-11-28
书源：https://legado.aoaostar.com/sources/b778fe6b.json（21MB，HTTP 200 可访问）
订阅源：https://legado.aoaostar.com/sources/c5791307.json（480B，HTTP 200 可访问）

## F-001（P0 功能缺口）书源/订阅源导入不支持 URL

- 现象：我的→书源管理→导入，弹窗只有「书源 JSON 文件路径」TextInput + 同源处理方式，
  底部说明「支持 legado bookSource.json（裸数组）、单个对象、带 version 包装」——
  **没有 URL 输入框、没有粘贴文本入口、没有网络导入**。而用户拿到书源的方式就是给一个 URL。
- 代码根因：
  - BookSourcePage.ets:462 `doImport()` → vm.importFromFile(vm.importPath, mode)
  - BookSourceViewModel.ets:1577 importFromFile → importBookSourcesFromFile(target)
  - BookSourceIO.ets:575 importBookSourcesFromFile → FileUtils.exist(path) → readTextAuto(path)
    **整条链只走本地文件，无 http(s) 分支**。
- 订阅源同理（RssSourceManagePage 导入也是文件路径）。
- 修法：importFromFile 检测 path 以 http(s):// 开头 → 用 node:fetch 拉文本 → parseBookSources(text)；
  同时给导入弹窗加「粘贴 URL / 粘贴 JSON 文本」输入模式。

## F-002（P0 真机路径陷阱）App 读不到 /data/local/tmp

- 现象：把书源推到 /data/local/tmp/b778fe6b.json（hdc shell 可读），
  在 App 导入框输入该路径 → 提示「文件不存在：/data/local/tmp/b778fe6b.json」。
- 根因：hdc shell（uid 2000）与 App（uid 20020284）沙箱隔离，App 无权访问 /data/local/tmp。
- 影响：即使用户通过文件选择器选了 /data/local/tmp 的文件，App 也读不到。
- 修法：配合 F-001 改成 URL 导入即可绕开（App 有 INTERNET 权限）。
  文件导入应改用系统文件选择器（PhotoViewPicker / 文档选择器）拿到 App 可读的 uri，
  而不是手填绝对路径。

## F-003（P1）导入弹窗无「粘贴 JSON 文本」模式

- 上游 legado 支持「剪贴板导入」「网络导入」「文件导入」三种。
- 本工程只有文件导入。书源分享场景（微信群/论坛贴一段 JSON）无法直接用。

## F-004（P1 UI，第 1 轮已记录，重装后仍在）空状态插画比例失衡

- 重装后空状态是淡蓝圆底 + 很小的黑色书本图标（圆约 240px，图标约 20px），辨识度低。
- LoadingView 已把图标改 52vp，但书架空状态可能走的是另一处自绘（BookshelfPage 的 emptyView）。

## F-005（P1 UI）主题蓝色饱和度偏高

- 重装后主色 #0A59F7 在真机上偏亮偏刺眼，选中态和按钮很跳。
- 可考虑降饱和到 #0A59F7 的深色变体（如 #0B4CC4）用于大面积，亮蓝只用于小徽标。

## 已验证正常的功能
- ✅ 主题切换生效：重装后全 App 蓝色（分类选中/按钮/底栏/空状态圆底）
- ✅ 我的→书源管理页面能打开，5 个顶栏按钮（体检/导入/导出/登录/调试）都在
- ✅ 导入弹窗能输入路径、能选同源处理方式（覆盖/跳过/建副本）、能返回「文件不存在」明确错误
- ✅ 控件树 dumpLayout 可靠，可做精确 UI 自动化测试
- ✅ 两个书源 URL 本机 HTTP 200 可访问

## 已修复
- ✅ F-001 书源/订阅源导入支持 URL（commit 4a1c3eb）
- ✅ F-003 导入弹窗支持粘贴 JSON 文本与 URL（commit 4a1c3eb）
- ✅ F-006 导入结果失败详情置顶 + 明细可展开（commit ba34344）
  真机 URL 导入 3907 条成功（新增 2583/跳过 1323/失败 1），
  但失败原因排在最后被 160vp 滚动区截断 —— 失败小节置顶 + 240/480vp 展开

## 待继续测（装新包后）
- [x] 用 URL 真机导入书源（3907 条，2583 新增成功）— 已验证
- [ ] 订阅源 URL 导入（c5791307.json）
- [ ] 搜索功能（2583 个书源已导入，可测）
- [ ] 阅读器（需要书籍，暂无）
- [ ] 设置项持久化（改字号→重启→是否保留）
