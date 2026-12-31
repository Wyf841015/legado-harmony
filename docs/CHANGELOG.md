# 更新记录（完整）

逐版本、逐项的施工记录：改了什么、为什么改、踩了哪些坑、真机验证结论。
README 里只保留面向使用者的要点，两者不重复。

详细历史按版本倒序排列，最早的在前（1.0.3）。

---

## 1.5.1 更新

（承接 **1.5.0 发布之后**的全部改动；面向用户要点见 README 更新日志，应用内首次升级弹窗与「关于 → 查看更新说明」共用 `entry/src/main/ets/utils/ReleaseNotes.ets`）

**新增**
1. 订阅源导入支持浏览本地文件：导入面板新增「选择本地文件」，可选取 .json / .txt 订阅源文件，选中后优先于输入框内容解析，免去手工复制粘贴；
2. 全页面接入鸿蒙 7 页面转场：79 个页面统一加入淡入淡出与轻位移转场，按钮与底部页签补充轻按缩放反馈，页面切换与点击手感更连贯；
3. 性能与稳定性审查报告：新增审查文档，逐条记录正则旁路、RSS 写入与虚拟化、同步 HTTP 边界等问题的实测与修复口径；

**修复**
1. 用户可控正则绕过安全编译：补齐正文替换规则、TXT 目录规则、JS 解释器 split/search 与 XPath matches 四条主链路的 safeCompile 守卫，避免高风险回溯正则卡死 UI 线程；
2. RSS 文章打开即全量刷新并逐条写库：改为只写新增与更新条目并整批事务提交，列表改用 LazyForEach 虚拟化，文章行 key 不再包含已读状态与下标；
3. 同步 HTTP 边界保护：补 DNS 解析超时、响应体 8MB 上限与重定向共享总超时，避免异常服务端长时间挂起或撑爆内存；
4. 本地订阅源文件兼容 UTF-8 BOM 并限制 8MB：带 BOM 的 JSON 不再首字符解析失败，空文件与超大文件给出明确提示并清理选择态；

**优化**
1. RSS 收藏页改用虚拟化列表：不再一次性建出全部收藏卡片，避免大收藏夹占用内存；
2. 定向守卫测试补强：新增本地订阅源文件导入守卫（含 BOM / 8MB / 空文件 / CRLF 断言），锁定本次改动不回退；

施工记录（关键决策与验证）：

- 本地订阅源导入（`f32f1d9` / `a8dcd11`）：`RssSourceManagePage.pickRssFile()` 用 `picker.DocumentViewPicker` 单选 `.json,.txt` 或 `.*`，只记选择、导入时才 `readPickedFileText()`，优先于输入框内容；补 8MB 上限、空文件提示与 UTF-8 BOM（`0xFEFF`）剥离；`test/rss_local_file_import_test.js` 读取源码后统一 CRLF → LF 消除误报，26/0。
- 鸿蒙 7 页面转场与动效（`b58007e`）：79 个页面统一 `pageTransition()`（进 300ms opacity+translateY 16、出 200ms opacity+translateY -8），`AppButton`/`AppChip` `clickEffect 0.96`、`HIconButton` `0.94`、`MainTabsPage` 非激活页签缩放 0.92 / 透明度 0.78。
- 性能与稳定性审查（`9226231` / `9c83870`）：`docs/PERFORMANCE-STABILITY-AUDIT-2026-12-30.md` 记录 4 个 P1、1 个 P2 与实测口径；`ReadBookViewModel.compileRuleRegex`、`JsValue.ofRegex` + `JsBuiltins.split/search`、`XPath.matches`、`TxtParser.compilePattern` 全接管 `safeCompile`；`RssArticleDao.upsertAll()` 改 `runStoreTransaction()` 整批事务，VM 只写 `addedArticles.concat(updatedArticles)`；`RssArticleListPage` 与 `RssFavoritesPage` 改 `ArrayDataSource` + `LazyForEach`，`RssStarDao.allKeys()` 代替 `all()`；`sync_http.cpp` 补 `ResolveWithTimeout()`、响应体 8MB 上限与重定向共享 deadline。
- 版本收尾：`AppScope/app.json5` versionCode `1001501` / versionName `1.5.1`，两份 `oh-package.json5` 同步 1.5.1；`README.md`、`docs/CHANGELOG.md`、`utils/ReleaseNotes.ets` 三处 1.5.1 更新内容逐条一致，`test/release_notes_test.js` 守卫同步并通过；定向测试全绿、未跑全量 `run-all.js`。

---

## 1.5.0 更新

（承接 **1.4.0 发布之后**的全部改动；面向用户要点见 README 更新日志，应用内首次升级弹窗与「关于 → 查看更新说明」共用 `entry/src/main/ets/utils/ReleaseNotes.ets`）

**新增**
1. 书源编辑页规则预检：输入时字段级实时提示，规则页整源汇总「失效 / 降级 / 提示」并列出问题清单，保存前仅拦截「失效」，把静默失效提前到编辑期；
2. 网页源完整支持：导入网页地址自动识别为网页源，重复导入时就地升级已有订阅源（兼容尾斜杠差异并保留用户字段），无规则的纯网址也可直接打开；
3. 网络语音倒数倍速占位符：新增 {{speakSpeedInverse}}，按 1 / 朗读倍速 实时换算并钳制在 0.50～2.00，适配「speed 表示时长倍率、越大越慢」的语音合成接口；
4. 网络朗读源导入重复查询参数提示：解析时检测重复参数并提示部分服务会直接返回 400，不替用户静默删改模板；
5. 全应用按钮动作绑定守卫：锁定顶栏搜索、更多等按钮必须绑定有效动作，防止新增页面出现点不动的入口；

**修复**
1. 书源规则引擎 ## 守卫键碰撞与正则风险误判：补齐 Java 正则码点转义与中段内联标志提升，全量语料正文段编译失败归零；
2. 新建订阅源时订阅地址作为主键不可编辑，导致无法添加新订阅源；
3. 网页地址订阅源添加后打不开：覆盖手工新建与历史旧记录，无解析规则的纯网址统一按网页模式打开，管理页改动后订阅页即时刷新；
4. 顶栏「更多」下拉菜单点击无响应、订阅源编辑页顶栏图标风格不一致；
5. 书架空态 / 加载态 / 错误态图标未避让沉浸顶栏而钻进分类条底下，三态与有书布局共用同一套避让留白；
6. 设置页字号步进器越界、书架页顶栏搜索按钮未绑定动作与全应用实底 FAB 混排；
7. 主题页「预览明暗」切换看不出效果：整张预览卡片改用预览配色并前移到深色模式设置之后，附切换提示；
8. 订阅页显示禁用源且切换启用状态后不刷新：订阅页只展示启用源，启用 / 禁用后自动重查；

**优化**
1. 全应用弹出菜单统一为鸿蒙 7 底部半模态：动作与筛选菜单、首页「更多」、语音设置「更多」与主题页「预览明暗」全部对齐书架「更多」的底部弹出风格；
2. 主题页右上角改为标准「更多」图标并配「预览明暗」底部面板，取代原先难以辨识的圆形裸图标；
3. 全应用顶栏统一为全图标按钮体系：44vp 透明圆钮 + 22vp 主题色图标，新增 AppButton / AppChip 组件层收敛按钮尺寸与风格；
4. 定向守卫测试补强：新增规则预检、网页源、底部半模态、顶栏动作绑定与倍速倒数等断言，锁定本次修复不回退；

施工记录（关键决策与验证）：

- 规则预检（`d091ece`）：新增 `rule/RulePrecheck.ets`，四类字段口径（RawRegex / RawJs / Literal / Selector）+ `hasEngineSegments()` 回退引擎分段 + `maskRuleParams` 先剥 `{{...}}`/`@get:`/`$N` + JS 失败定 Warn 不定 Error；4367 源 / 68181 条规则实测 Error 6 / Warn 179 / Info 98，与全量审计口径一致，非选择器字段假阳性 49 → 0；`test/rule_precheck_test.js` 94/0。
- 书源引擎正则修复（`590f26a`）：`##` 守卫键按段隔离、风险分析口径与真实引擎 `translatePattern` 对齐，补齐 `\x{...}` 码点翻译与中段内联标志提升；占有量词因会平移捕获组编号而**故意不翻译**，宁可不生效也不改错替换结果；全量 4367 源编译失败 42 → 14、正文段归零，剩余 14 条逐条核实均为源本身写法问题；`test/regex_replace_guard_test.js` 47/0。
- 网页源与订阅源（`4152a12` / `0f81380` / `2de1084` / `3495ae1`）：新建时地址主键可编辑；`urlVariants()` 兼容尾斜杠、`upgradeToWebSource()` 就地升级已有源并保留用户字段；`shouldOpenAsWeb()` 同时覆盖手工新建与历史旧记录；`RssSourceManagePage.afterVm()` 广播 `DataChangeDomain.RSS` 让订阅页即时重查；`test/rss_web_source_test.js` 69/0。
- 底部半模态统一（`8de109d` / `e74fcbd` / `60a88ab`）：`DropDownMenu` 一处收口，全工程十余处调用点统一改为 `BottomSheet`；`HomePage`、`VoiceSettingsPage` 顶栏「更多」与 `CustomThemePage` 右上角「预览明暗」全部对齐书架「更多」风格，不再使用 `bindMenu` / `promptAction.showActionMenu`；主题预览整卡随 `previewScheme` 翻转并真机像素取证；`test/topbar_style_guard_test.js` 18/0。
- 顶栏与按钮体系（`7d5ab32` / `f363431` / `bcdfb7e` / `88892a7` / `24dd21f` / `853b898` / `229b044`）：全图标顶栏 + 44vp 圆钮 + 22vp 图标，新增 `AppButton` / `AppChip` 组件层与按钮动作绑定守卫；书架三态共用 `BODY_TOP_RESERVE` 避让沉浸顶栏；`test/bookshelf_empty_avoid_test.js` 13/0。
- 网络语音模板（`78609de` / `a1000ae`）：Android 导入器检测重复查询参数并告警，不静默替用户选音色；实测某网络合成服务 `speed` 有效区间 `[0.5, 2.0]` 且为时长倍率，超界静默回落 1.0；新增 `{{speakSpeedInverse}} = clamp(1 / 倍速, 0.5, 2.0)`，端到端时长与基准 / 倍速吻合；`test/readaloud_engine_test.js` 215/0。
- 版本收尾：`AppScope/app.json5` versionCode `1001500` / versionName `1.5.0`，两份 `oh-package.json5` 同步 1.5.0；`README.md`、`docs/CHANGELOG.md`、`utils/ReleaseNotes.ets` 三处 1.5.0 更新内容逐条一致，`test/release_notes_test.js` 守卫同步并通过；定向测试全绿、未跑全量 `run-all.js`。

---

## 1.4.0 更新

（承接 **1.3.1 发布之后**的全部改动；面向用户要点见 README 更新日志，应用内首次升级弹窗与「关于 → 查看更新说明」共用 `entry/src/main/ets/utils/ReleaseNotes.ets`）

**新增**
1. 多角色朗读自动识别与逐段换引擎：按角色绑定音色反查所属引擎，逐段在系统 / 云 / HTTP 引擎间自动切换，合成缓存按角色、引擎与音色隔离；
2. 免配置自动角色配音：开启多角色朗读且未配置角色规则 / 人物档案时，自动从正文引号引导语识别高频说话人，并轮换绑定当前可用音色；
3. 本地人物档案自动识别说话人：按书中人物姓名与别名匹配引号前引导语，唯一命中才归属，支持繁体与古典白话说话动词，并排除「叫某人道」的宾语歧义；
4. 同一引号内多段角色延续：长对白被切分为多段后，后续段首自动补角色标记，续句保持角色音色，不回落旁白；
5. 语音设置升级为一级菜单：从「更多」移到「阅读设置」与「书签」之间，统一收口引擎 / 音色池 / 多角色 / BGM / 音效与识别符号、角色胶囊样式入口；
6. 音色池完整接线：支持创建 / 编辑音色池与成员、启停、设为默认，无角色旁白段按段序号在默认池成员间轮换音色；
7. 音色池与引擎音色目录打通：朗读引擎保存后自动同步 read_aloud_voices，音色池可直接添加；语音列表为空的 HTTP 引擎自动生成默认音色，避免选不到；
8. 「以角色」正则规则真正生效：规则保存为 role 类型并支持目标音色、变声预设、启用状态与作用域，命中引号对白后逐段切换音色与音效；
9. 「音效」预设落地：支持创建 / 编辑音高、语速倍率等参数（混响、金属音保存时收敛），按预设名解析并作用于 TTS 音高、合成语速与缓存 key；
10. 「BGM」朗读背景音乐：支持导入本地音频到应用私有目录、关联 BGM 池、设置朗读 BGM 池与音量，随播放 / 暂停 / 停止及会话释放循环播放，失败静默降级；
11. 阅读设置 / 云 TTS / 备份分组 / 封面相册 / AI 服务商与模型预设等后台设置项接通，原本只改界面不生效的选项真正落入业务链路；
12. 朗读引擎列表每条新增显式「编辑」按钮，保留左侧名称区域点击编辑，入口更直观；
13. 角色胶囊样式与朗读浮动条外观设置接通：支持头像偏移 / 缩放等配置的即时预览与持久化，浮动条封面按居中规则显示；

**修复**
1. 本地书目录落库 bookUrl：TXT / EPUB 等解析器只填章节 url，仓储层统一回填 bookUrl，修复目录页显示「还没有目录」；
2. CRLF 换行文本目录规则漏选：目录规则样本统一 CRLF → LF，避免内置行尾规则在部分 JS 引擎漏选，修复目录变成「1 章 · 全文」；
3. 书架布局设置未持久化：列表 / 网格选择写入 preferences，冷启动保持上次布局，网格列数仍随屏宽自动计算；
4. 朗读引擎请求方法按钮点不动：@Builder 数组形参按值冻结导致选中态不刷新，改为 builder 内直接读 @State 并按 which 分派，同步修复高亮分组规则页同类芯片；
5. 页面顶部栏压盖正文 / 书架书封上部：沉浸页跳子页时补 onPageHide() 恢复系统条，书架主体增加标题栏分类条占位；
6. 语音设置芯片与列表项编辑后不刷新：选择芯片按值冻结改为 which/key 分派直接读 @State，列表 ForEach key 纳入 updatedAt / enabled / isDefault，BGM 音量在 AVPlayer prepared 后设置；
7. 阅读页「更多」翻页动画点不动：改为系统 Select 下拉框，9 档动画一目了然，选中即生效并在重启后保持，与「阅读设置」共用配置；
8. 全应用顶栏按钮风格不统一：返回 / 图标统一 44vp 透明圆钮 + 22vp 正文色图标，顶栏文字操作 14vp 主题色无底色，新建 / 添加主操作 44vp 主题色实心圆，并用矢量图标替换 +、…、刷新箭头；
9. 多角色切换 / 单引擎模式失效：关闭多角色后卸载按段路由并短路 routeFor()，角色绑定 / 规则 / 人物档案 / 旁白轮换 / 音效预设全部不参与，修复仍换引擎的问题；
10. 数字步进器数字不居中 / 被裁切、加减号不显示、点击无变化、数值不刷新：系统 Counter 改自绘 Row 步进器，按下即步进、Text 覆盖层刷新、加减按钮透明底与无障碍文案统一，设置页字号 / 首行缩进、朗读引擎语速与语速范围、书源权重同步修复；
11. 朗读浮动播控条封面偏移、展开显示多余书名与「默认音色」占位：收起 / 展开封面均保持正中对齐，移除多余文案；
12. 音色池卡片添加成员被折叠吞掉：卡片仅标题区域可折叠，展开区按钮点击不再折叠，成员选择区显示可用音色并可直接添加；
13. 引擎保存后音色池仍无可用音色：保存引擎时与进入音色池时同步 read_aloud_voices，修复缓存不同步与旧数据；
14. 书源管理权重步进器减号错误显示为关闭图标：统一改为 minus / plus 矢量图标并同步无障碍文案；
15. 多角色开关打开但无角色规则时界面无反馈：朗读页模式卡补充未配置提示，并支持免配置自动识别角色配音；HTTP 引擎无语音列表时自动生成默认音色；
16. 设置界面残留未接线项：封面相册、AI 服务商 / 模型预设、角色胶囊样式、BGM / 朗读浮动条、书源 / 订阅 / 标签 / 日志等入口与后台消费补齐；
17. 订阅页隐藏禁用源并自动刷新：订阅页只展示启用源，分组计数同步收敛；在订阅页菜单或订阅源管理页启用 / 禁用后，经 DataChangeDomain.RSS 立即重查订阅页，无需返回手动刷新；

**优化**
1. 朗读设置统一归口：阅读页 / 朗读页统一进入「语音设置」，清理重复分隔线，多角色识别符号入口并入角色设置区；
2. 朗读模式一眼可辨：朗读播放页首屏新增模式状态卡显示「多角色朗读 / 单引擎朗读」，多角色列出角色绑定 / 规则 / 人物档案 / 旁白轮换数量，单引擎直接显示「当前引擎」下拉；
3. 朗读引擎页当前引擎更醒目：顶部新增当前引擎横幅与多角色配置摘要，列表与系统卡片用实心「当前」徽标标识；
4. 多角色 / 单引擎随时切换：模式卡新增「多角色朗读」开关，切换即刻落盘并重开当前段，重启后保持；
5. 音色管理入口更直观：音色池卡片操作区按钮完整保留，引擎列表显式「编辑」入口，保存反馈与空态提示更清晰；
6. 数字步进器交互统一：全应用步进器重绘为自绘控件，支持长按连续步进、范围钳制与按下反馈，触控区保持 44vp；
7. 全量守卫测试同步：更新版本 / 更新记录守卫并补充多角色、音色同步、顶栏样式、步进器等防回归断言；

施工记录（关键决策与验证）：

- 对标参考项目 `legado-ref` 的 `SpeechVoiceRouter.kt` / `BuildSpeechPlanUseCase.kt` / `LocalCharacterSpeakerResolver.kt`，新增 `readaloud/SpeechVoiceRouter.ets`（稳定音色 ID `voice:<32hex>`、引擎 key 与 `TtsEngineConfig.engineKey` 对齐、目录同步与回退路由）、`core/LocalSpeakerResolver.ets`（人物档案自动识别）、`readaloud/SpeechRolePropagation.ets`（引号内角色传播）。
- `ReadAloudController` 新增 `SpeechVoiceChoice`，合成与缓存按段取引擎/音色；`ReadAloudWiring` 注入音色目录、回退链与人物档案，并在 `ReaderChapterSource.loadChapter()` 串起「DB 角色分配 → 正则规则 → 本地人物档案 → 标记注入 → 引号内传播」。修复 `ensureController()` 中 `controller` 赋值与 `refreshVoiceRouter()` 的先后顺序（此前 `router=false`）。
- `AudioDownloadService` 复用 `speakText()` 与 `routeFor()`，下载本章音频与播放使用完全一致的角色文本、音色、引擎与缓存 key；补 `[ReadAloudRoute]` 诊断日志（`router` / `engine` / `voice` / `voiceId` / `fallback` / `text`，下载侧 `source=download`）。
- 古典白话「叫X道」主谓歧义：`忽被祖師看見，叫孫悟空道「...」` 中「孙悟空」是宾语而非说话人。新增 `calledObjectAt()` 排除宾语，并用 `clauseSubjectOf()` 回溯前半句唯一主语；同时扩展繁体/副词说话动词与词边界集合。
- 模拟器端到端验证（Mate 90 Pro，WebDAV 导入公版《西遊記》对话密集测试书，两套百度 HTTP 引擎 `per0` / `per3`，6 个人物档案 + 7 条角色绑定）：
  - 目录从「1 章 · 全文」恢复为 4 章，`TocPage` 显示 `xiyouji_role_test · 4 章` 与全部章节；
  - 清缓存后逐段路由日志确认 `router=true` 且按角色换引擎：标题/旁白 `httpTts:1 per0`，`忽被祖師看見，叫孫悟空道...` → `httpTts:2 per3`（祖师），`悟空道：「弟子誠心聽講...` → `httpTts:1 per0`，`望師父恕罪。」` 与长对白续句仍为 `per0`；
  - 下载本章音频日志出现 `source=download` 且按段切换引擎。
- 书架布局持久化：`AppPrefs` 新增 `PREF_SHELF_LAYOUT_MODE`（`setting.bookshelf.layoutMode.i`，取值与 `ShelfLayoutMode` 一致：0=网格、1=列表；与上游 `bookshelfLayoutMode` 取值相反，故另起键名避免混淆）。`BookshelfViewModel` 新增 `ShelfPrefsPort` 注入接口、`loadLayoutPref()` / `attachPrefsPort()`，`setLayout()` 与 `toggleLayout()` 统一落盘；`layoutUserTouched` 防止用户刚切完布局被迟到的异步读回覆盖；页面 `aboutToAppear` 注入基于 `AppPrefs` 的 `BookshelfPrefsPort` 并读回。`test/bookshelf_viewmodel_test.js` 新增 `[4b]` 21 条断言（冷启动读回、非法值回落、读写异常、竞态、页面静态锁）。
- 模拟器端到端验证：点击「更多 → 布局设置 → 列表」后 preferences 落盘 `1.000000`、书架变宽行；`aa force-stop` + 重启后仍为列表；再切回网格落盘 `0.000000`、重启后仍为网格卡片。
- 回归基线：`node test/run-all.js` 通过 212 文件 / 11605 断言 / 0 失败（新增 `test/multi_role_route_test.js`、`test/local_toc_bookurl_test.js`、CRLF 目录规则守卫与书架布局持久化守卫）；`assembleHap BUILD SUCCESSFUL`。
- 朗读设置归口与顶部栏修复（按用户要求只跑相关定向测试，不跑全量）：
  - `ReaderPage.openAloudSettings()` 与 `ReadAloudPage.openEngineSettings()` 统一指向 `pages/VoiceSettingsPage`，顶栏入口文案改为「语音设置」；`VoiceSettingsPage` 顶栏新增「引擎」进入 `TtsEnginePage`，清理 `limitsCard` 重复分隔线并把多角色识别符号入口并入角色设置区；
  - 新增 `test/voice_settings_and_topbar_guard_test.js`（30 条断言）锁定入口归口、一级菜单顺序、`@Builder` 选中态读 `@State` 与四个沉浸页 `onPageHide` 复位；相关定向测试 `cast_syntax_test.js` 57、`cast_markup_test.js` 46、`multi_role_route_test.js` 72、`accessibility_descriptions_test.js` 6、`aloud-coord-test.js` 11 全部通过；
  - 模拟器端到端验证：阅读页 → 朗读 → 语音设置 → 朗读引擎，顶栏从修复前的 y=0 恢复为 y=137；点击 POST 后 GET 选中色 `(219,228,245)` → `(236,237,239)`、POST `(236,237,239)` → `(219,228,245)`；「我的」页一级菜单顺序为「阅读设置 → 语音设置 → 书签」；`assembleHap BUILD SUCCESSFUL`。
- 语音设置四 tab 补齐并接入朗读链路（「开始补」，只跑相关定向测试）：
  - DAO 补齐编辑 API：`VoicePoolDao` 的 `setMemberEnabled / setPoolEnabled / setDefault / removeMember`，`BgmPoolDao` 的 `setPoolEnabled / setTrackEnabled / setTrackVolume / addTrackToPool / removeTrackFromPool`，`RegexCastRuleDao` 的 `update / setEnabled`，`VoiceEffectPresetDao` 的 `renameAndSave`；`VoiceSettingsPage` 四 tab 全部打通新建/编辑/启停/选择/导入；
  - 纯逻辑核心：`core/VoicePoolRotation.ets`（`enabledVoiceIdsOf / rotatedVoiceOf / pickRotationPoolId`，`RotationPoolSpec` 规避 `arkts-no-obj-literals-as-types`）与 `core/VoiceEffectResolver.ets`（`resolveVoiceEffectParams`，音高夹取 0.25～4、语速倍率 0.5～2）；
  - 朗读链路：`ReadAloudWiring` 新增 `setVoicePoolRotation / setVoiceEffectPresets`，`routeFor()` 按段注入旋转音色与音效参数；`ReadAloudController` 与 `AudioDownloadService` 把 `speedFactor` / `pitch` / `effectTag` 同步到合成与缓存 key；`AppPrefs` 新增 `PREF_READ_ALOUD_BGM_POOL` / `PREF_READ_ALOUD_BGM_VOLUME`（默认 0.25）；
  - ArkTS 踩坑：`fs.mkdirSync(dir, true)` 而非 `{ recursive: true }`；换行芯片需 `Flex({ wrap: FlexWrap.Wrap })` 而非 `Row().flexWrap(Wrap.Wrap)`；`@Builder` 内不能写局部 `const` 再用于 UI 属性；`primary = configured ?? null` 处理 `undefined` / `null` 差异；
  - 新增 `test/voice_feature_completion_test.js`（31 条断言，含 BGM `prepared` 后设音量守卫）；定向结果：31 / 32 / 72 / 46 / 57 / 174 全部 0 失败；`hvigor BUILD SUCCESSFUL in 42 s 482 ms` 且 `install bundle successfully`；
  - 模拟器端到端验证：创建「旁白轮换池」含 `per0` / `per3`，朗读日志确认旁白段在两音色间轮换；创建「低沉慢速」预设（音高 1.40、语速 1.60）并绑定正则规则「悟空 / 林动 / 百度女声 per3 · per3 / 低沉慢速」，朗读日志出现 `effect=p140s160`；BGM 池「轻音乐池」选择与 25% 音量偏好、各芯片选中态与编辑后列表刷新、冷启动四项数据保留均验证通过；
  - 环境限制：模拟器 shell 为 uid 2000 且无 root，`/sdcard` 不存在、`/storage/media/100/local/files` 与 `/mnt/user/100/currentUser/filemgr/Download` 均 `permission denied`，`DocumentViewPicker` 无法看到 `/data/local/tmp`，故 BGM 音频真实导入与独立音轨出声未在本模拟器闭环，需在真机（可写媒体目录）上验收；代码链路与降级路径已由守卫与构建覆盖。
- 翻页动画下拉框与朗读模式辨识（只跑相关定向测试）：
  - `ReaderPage`：新增 `pageFlipSelect()`（9 档 `PAGE_FLIP_LABELS`，`selected(pageFlipOptionOf(this.pageFlip))`，`onSelect → applyPageFlip(index)`）与 `morePageFlipRow()`，`moreSheetContent()` 对 `page_flip` 走下拉行；`settingsSheet()` 原 `Button(cyclePageFlip)` 一并替换为同一 `pageFlipSelect()`；`cyclePageFlip()` 保留作为 `onMoreAction('page_flip')` 的兜底分支；
  - `ReadAloudWiring` / `ReadAloudPage` / `TtsEnginePage`：`ReadAloudVoiceMode` 两态标签（`multiRole ? '多角色朗读' : '单引擎朗读'`，音色池轮换降为摘要说明，避免首屏出现第三种状态），`voiceModeCard()` + `engineSelect()`，引擎切换走 `TtsEngineStore.choose()` 落盘；`TtsEnginePage` 新增 `currentEngineBanner()` / `refreshMultiRoleHint()`，列表「当前」实心徽标与系统卡片「当前」标识；
  - `test/voice_feature_completion_test.js` 新增 `[5]` 5 条守卫断言（共 36 条）；定向结果：`voice_feature_completion_test` 36、`voice_settings_and_topbar_guard_test` 32、`multi_role_route_test` 72、`readaloud_store_test` 174（`[J]/[K]` 平台模块跳过）、`reader_actions_test` 113、`reader_bottom_menu_test` 82、`reader_menu_trim_test` 24、`accessibility_descriptions_test` 6、`reader_aloud_bar_test` 87、`page_curl_geometry_test` 44 全部 0 失败（`player_immersive_test` 的「退出顺序」为既有失败，与本次改动无关）；
  - 构建：`hvigor BUILD SUCCESSFUL in 44 s 39 ms`，`install bundle successfully`；
  - 模拟器端到端验证：阅读页「更多 → 显示 → 翻页动画」为 `Select`（值「滑动」），展开 9 个选项，选「淡入淡出」后值即时变为「淡入淡出」，`aa force-stop` 重启后仍为「淡入淡出」；「阅读设置」面板同一项也为 `Select` 且值同步；
  - 朗读模式验证：多角色书（7 角色绑定 / 1 条规则 / 6 个人物档案）首屏显示「多角色朗读 · 按角色自动切换」与摘要；临时停用唯一角色规则并导入一本无角色配置的普通书后，首屏显示「单引擎朗读」+「当前引擎」`Select`（当时为「百度女声 per3（HTTP 源）」），下拉切到「百度男声 per0」后值即时变化，重启后仍记住（`choose()` 落盘生效），随后恢复规则并删除临时书；「朗读引擎」页顶部横幅显示「当前引擎 百度男声 per0（HTTP 源）」与「已配置 1 条角色规则 · 1 个音色池，朗读时按角色自动切换引擎」，列表当前项为实心「当前」徽标；验证结束后已重新启用角色规则，多角色书恢复「多角色朗读」。
- 朗读页多角色 / 单引擎切换开关（只跑相关定向测试）：
  - `AppPrefs` 新增 `PREF_READ_ALOUD_MULTI_ROLE = 'readAloudMultiRole'`（默认 1）；`ReadAloudSession` 新增 `multiRoleEnabled`（默认 true）、`setMultiRoleEnabled()`、`multiRoleOn()`、`restartCurrentSegment()`（仅在播放中按当前位置重开当前段）；`voiceFor()` 加开关守卫，`routeFor()` 关闭且无旁白轮换时直接返回 `null`，有轮换时 `plan = null` 不解析角色标记、不套角色绑定与音效预设，仅保留旁白音色池轮换；`ReadAloudVoiceMode` 新增 `multiRoleOn / configured`，`multiRole = multiRoleOn && configured`；
  - `ReadAloudPage.voiceModeCard()` 顶部新增「多角色朗读」`Toggle` 开关（`switchSelectedColor / switchPointColor / switchStyleFor` 取自 `ThemeTokens`，与朗读引擎页一致），`onToggleMultiRole()` 同步会话开关、落盘并重开当前段（值未变时早退，避免初始化回显重复触发）；`boot()` 读回偏好并 `session.setMultiRoleEnabled(on)`；
  - `test/voice_feature_completion_test.js` 新增 1 条守卫断言（共 37 条）；定向结果：`voice_feature_completion_test` 37、`multi_role_route_test` 72、`readaloud_store_test` 174（`[J]/[K]` 平台模块跳过）、`voice_settings_and_topbar_guard_test` 32 全部 0 失败；
  - 构建：`hvigor BUILD SUCCESSFUL in 1 min 6 s 953 ms`，`install bundle successfully`；
  - 模拟器端到端验证：多角色书朗读页开关默认开（`checked=true`），标签「多角色朗读 · 按角色自动切换」与摘要正常；关开关后标签即时变「单引擎朗读」，出现「当前引擎」`Select`（百度男声 per0），当前段重开（第 2 段 → 第 4 段）；`aa force-stop` 重启后仍为关、单引擎、当前引擎下拉正常；重新打开后恢复「多角色朗读」与摘要。
- 单引擎开关失效修复（只跑相关定向测试）：
  - 根因：`routeFor()` 在关闭多角色时只把 `plan` 置空，仍落入「旁白音色池轮换」分支；测试书轮换池含属于 `httpTts:2` 的 per3 音色，`SpeechVoiceRouter.route()` 按音色反查引擎后仍会换到另一引擎，听感与多角色无异；
  - 修复：`refreshVoiceRouter()` 增加 `!this.multiRoleEnabled` 直接 `setVoiceRouter(null)`；`routeFor()` 入口短路返回 `null`；`voiceMode()` 摘要「旁白轮换」改为仅在开关打开时显示；
  - `test/voice_feature_completion_test.js` 新增 1 条守卫（共 38 条）；定向结果：`voice_feature_completion_test` 38、`multi_role_route_test` 72、`readaloud_store_test` 174 全部 0 失败；
  - 构建：`hvigor BUILD SUCCESSFUL in 40 s 498 ms`，`install bundle successfully`；
  - 模拟器缓存对比验证（模拟器 hilog 未输出 JS 日志，改用朗读音频缓存集合对比）：同一本多角色书、同一章文本，清空 `read_aloud_cache` 后单引擎模式播完两章共 17 个缓存文件，全部为当前引擎 per0 合成结果；切回多角色重播同一章，同一段文本生成了单引擎模式不存在的缓存文件（`e6a91c...`，按角色路由到另一引擎/音色），而单引擎模式的缓存集合中没有该文件，证明单引擎模式不再走角色绑定与旁白轮换路由。


**1.4.0 收尾阶段补充施工记录**

- 全应用顶栏按钮规范统一（`70b36f3`）：返回 / 图标按钮 44vp 透明圆钮 + 22vp `onSurface` 图标，文字操作 14vp `primary` 无底色，主操作 `primary` 实心圆；`+` / `…` / 刷新箭头改为矢量图标；新增 `test/topbar_style_guard_test.js` 守卫。
- 设置界面与后台消费补齐（`7f20385` / `dc13a3f`）：阅读设置、云 TTS 同步、备份分组、AI 服务商/模型预设、封面相册、角色胶囊样式、BGM、朗读浮动条、书源/订阅/标签/日志等残留未接线入口接通。
- 数字步进器重做（`8d49a10` → `a1288ac` / `2a763be`）：系统 `Counter` 改为自绘 `Row`（减号 / 分隔线 / 居中数值 / 分隔线 / 加号），`Text` 覆盖层保证随值刷新，按下即步进不依赖 `click/up`，加减号透明底恢复可见，书源权重步进器统一 `minus` / `plus` 图标；设置页字号 / 首行缩进、朗读引擎语源语速与语速范围、书源权重同步修复。
- 朗读浮动条与角色胶囊（`b3ae086` / `b0ef1cc` / `de51c88` / `6fd8d82` / `d2e365d`）：收起与展开封面忽略头像偏移保持正中对齐，展开条移除书名与「默认音色」占位文案。
- 朗读引擎与音色池闭环（`b2069af` / `ed1b09a` / `2e648b0` / `de001cc` / `1052a76`）：引擎列表增加显式「编辑」按钮；保存引擎/进入音色池同步 `read_aloud_voices`；音色池卡片仅标题可折叠，点击添加成员不再被外层折叠吞掉；HTTP 引擎无语音列表时自动生成默认音色；新增 `core/AutoCastDetector.ets` 从正文引号引导语自动识别高频说话人并由会话按可用音色轮换绑定，实现免配置自动角色配音；`multi_role_route_test.js` 81/81 通过。
- 版本收尾：`AppScope/app.json5` versionCode `1001400` / versionName `1.4.0`，两份 `oh-package.json5` 同步 1.4.0；`README.md`、`docs/CHANGELOG.md`、`utils/ReleaseNotes.ets` 三处 1.4.0 更新内容逐条一致，`test/release_notes_test.js` 守卫更新并通过。

---
## 1.3.1 更新

（承接 **1.3.0 发布之后**的全部改动；面向用户要点见 README 更新日志，应用内首次升级弹窗与「关于 → 查看更新说明」共用 `entry/src/main/ets/utils/ReleaseNotes.ets`）

**新增**
1. 安卓版网络语音引擎原文导入：在「朗读引擎」页点「导入」直接粘贴 url,{json} 原文，自动翻译编码函数与算术表达式，并拆分请求方法、body、header 与 contentType，无需手工改写模板；
2. 显式编码占位符：新增 {{speakTextEncoded}} 与 {{speakTextDoubleEncoded}}，在 POST body 中也能精确控制 URL 编码次数，兼容需要双重编码的语音接口；
3. 全屏阅读正文顶部避让挖孔屏：开启避让元数据并动态监听顶部安全区，沉浸全屏时正文与翻页邻页按挖孔高度留白，旋转或折叠变化实时跟随。

**修复**
1. 冷启动闪现图标固定为默认图标：系统启动窗口图标透明化，应用内启动闪屏读取用户选中的图标并显示圆环放大淡入动画，版本更新首弹等闪屏结束后再出现；
2. 配置新朗读引擎后不会自动切换：新建引擎直接设为当前，引擎列表增加「使用 / 当前」切换按钮，返回朗读页时当前播放会话立即跟随切换；
3. 导入语音引擎后调语速没有作用：依赖语速的算术表达式不再按默认语速固化为常量，改为直连 {{speakSpeed}} 按倍速实时换算，纯常量表达式仍按原语义求值；
4. 导入浮层软键盘弹出后「解析并编辑」按钮被遮挡：按钮移至输入框上方，输入后可立即解析，避免按返回键直接关闭浮层丢失输入。

**优化**
1. 导入反馈与占位符说明：明确提示已直连语速与已求值的表达式数量，占位符列表补充两种文本编码占位符；
2. 启动闪屏与挖孔避让守卫补强：新增启动图标、闪屏时序、顶部避让高度与原文导入解析的守卫测试，锁定关键接线防止回退。

施工记录（关键决策与验证）：

- 挖孔避让：`entry/src/main/module.json5` 开启 `avoid_cutout` 元数据（API 12+ 默认不把挖孔算作避让区）；`WindowImmersive.watchTopInset` 取 `Math.max(TYPE_SYSTEM, TYPE_CUTOUT)` 顶部高度并监听 `avoidAreaChange`，发布到 `AppStorage('topCutoutInsetVp')`；`ReaderPage` 在正文根层与翻页邻页同步补顶部 padding，padding 计入层内高度后 `onViewportAreaChange` 自动触发重排。真机沉浸状态下 `readerPageSurface` 正文首行从 y=76px 起，避让生效。
- 动态启动闪屏：`startWindowIcon` 是静态 manifest 资源，无法随 `setAlternateIcon` 变化，因此改为全透明图 `$media:start_window_transparent` 避免冷启动闪默认图标；`EntryAbility.onCreate` 提前 `initAppIcon` 写入 `AppStorage('appIconId')`，`SplashOverlay` 读取选中图标播放圆环 + 放大淡入动画（配色全走主题 token），`LaunchNotice` 加闪屏闸门与 3.2s 兜底避免首弹盖住动画。真机切换图标后冷启动比对闪屏中心，60% 像素变化且主色随选中图标改变。
- 安卓语音原文导入：`AndroidTtsImport.ets` 纯函数解析 `url,{json}`，翻译 `java.encodeURI` 到 `{{speakTextEncoded}}` / `{{speakTextDoubleEncoded}}`，拆分 JSON 选项；算术表达式分两类处理——含 `speakSpeed` 的直连 `{{speakSpeed}}`（本工程 0..80 口径与安卓一致，经 `TtsTemplate.resolveSpeakSpeed` 按倍速实时换算），纯常量按 Java 整数除法求值。真机落盘 `spd={{speakSpeed}}`，实测 `spd=3/5/10` 对应音频 2.45s/1.96s/1.31s；导入浮层「解析并编辑」移至输入框上方以避开软键盘。
- 引擎切换闭环：`TtsEngineStore.save()` 新建引擎直接设为当前，`choose()` 落盘切换；`TtsEnginePage` 行尾增加「使用 / 当前」；`ReadAloudPage.onPageShow()` 调 `syncSessionEngine()` 让当前播放会话即时跟随。
- 回归基线：`node test/run-all.js --quiet` 通过 210 文件 / 11502 断言 / 0 失败；`assembleHap BUILD SUCCESSFUL`（arm64-v8a 发布包），真机完成启动闪屏、挖孔避让、原文导入与语速联动验证。

---
## 1.3.0 更新

（承接 **1.2.0 发布之后**的全部改动；面向用户要点见 README 更新日志，应用内首次升级弹窗与「关于 → 查看更新说明」共用 `entry/src/main/ets/utils/ReleaseNotes.ets`）

**新增**
1. 多源 WebDAV 书库：支持添加 / 编辑 / 删除多个 WebDAV 源，进入目录浏览子目录、下载书籍加入书架，导入后可直接阅读；
2. WebDAV 密码加密保存：可选「加密保存密码」，由 HUKS 设备级密钥加密后仅落密文（不勾选则密码只存内存），支持一键带入备份账号；
3. 远程书籍入口分流：书架「远程书籍」改为先选 OPDS 书库或 WebDAV 书库并直达对应页面，「我的」页补充 WebDAV 书库入口；
4. 统一跨设备同步管理：新增「同步管理」页，支持本地分布式 KV、WebDAV 快照与 KOSync 协议三种后端，提供立即同步 / 仅上传 / 仅下载、冲突策略、设备清单与连接测试；
5. 阅读页单手模式：阅读页「更多」第一项新增开关，开启后点击屏幕上 / 下 / 左 / 右均翻下一页，仅中间区域弹出菜单，右滑回上一页（滚动模式右滑回退一屏）；
6. 阅读体检 v2：体检清单扩至 12 项（新增单手可达性、字重、文本对齐、休息提醒、护眼滤光、自动翻页），处方码升级 LD2- 并兼容 LD1-，支持撤销、全部采用建议与「去开启」直达。

**修复**
1. 强制深色下阅读页「更多」与「阅读设置」半模态看不清：禁用系统玻璃材质，底色、标题与关闭图标改为与阅读主题 100% 同源的不透明实底，实测标题 / 关闭图标对比度超过 13:1；
2. 深色主题下开关不好看：全工程 56 处 Toggle 统一采用 primaryContainer 轨道与 onPrimaryContainer 拇指语义配色，轨道 / 拇指对比度由 1.34:1 提升至 7.55:1；
3. 深色主题下按钮融进背景：16 处下拉触发按钮提亮至 surfaceContainerHighest 并补 onSurface 22% 自适应描边，与页面底色边缘对比约 3.5:1；
4. 深色主题下分段控件残留系统浅灰选中块：5 处 SegmentedControl 显式接入 backgroundColor / selectedBackgroundColor / fontColor / selectedFontColor 主题 token；
5. 切换深浅色时划线面板与备份确认弹层配色不刷新：划线面板色板改为 @StorageLink 实时跟随，备份确认 BottomSheet 补传同源色板；
6. 深色下表单输入框与阅读控件字色不清：书源编辑、在线体检、登录表单、分组、标签、RSS、OPDS 与护眼时段等页 TextInput 补显式字色与占位色，阅读页滑条、加载态与开关跟随阅读主题；
7. 阅读体检正文限宽口径与阅读页不一致、自动翻页设置不同步：统一 readerMaxWidthFor 断点，自动翻页状态与 AppStorage 双向镜像；
8. 全量守卫测试旧断言漂移：同步更新下拉菜单与开关配色断言，恢复 210 文件 / 11437 条断言全绿。

**优化**
1. 界面配色全量 token 化：新增派生语义色 SemanticColors、预设色板 PresetPalettes 与资源色兼容层 ResourceColorTokens，消除 UI 硬编码色值与 188 处资源色双轨引用；
2. 主题对比度与联动：阅读主题 3 处低对比色提升至 4.5:1 以上，漫画仿真翻页纸背 / 高光、性能浮层与内置 Web 服务样式同步跟随主题；
3. 系统下拉菜单统一收口：全工程 13 处 bindMenu 全部迁入 DropDownMenu，补齐动作模式、自定义触发与分组头支持，菜单文字、底板与分组头全部走主题 token；
4. 深色守卫补强：新增强制深色配色守卫与深色控件配色守卫，锁定半模态实底、色板实时刷新、控件同源配色与 dark 资源映射，防止回退；
5. 阅读同步收口到 SyncManager：进度与划线同步统一调度，本地分布式 KV 始终作为落地缓存与降级底座，远端失败静默降级不阻断翻页，自动同步带 30 秒节流与单飞防重；
6. 关键界面深浅主题一致性复核：阅读「更多」、阅读设置与书源管理页按钮 / 开关 / 分段控件在真机完成截图与像素对比验证。

施工记录（关键决策与验证）：

- WebDAV 多源与加密：`entry/src/main/ets/net/WebDavSourceStore.ets` 管理源列表，`entry/src/main/ets/utils/SecretVault.ets` 调用 HUKS 设备级 AES 密钥加密密码，Preferences 只落 `base64(IV)|base64(cipher)`；书架「远程书籍」弹 OPDS / WebDAV 二选一后直接跳转，导入后在本页直接「阅读」。
- 统一同步：`entry/src/main/ets/sync/` 拆分 SyncTypes / SyncProvider / SyncManager，三种后端共享快照契约；阅读页与 MarkingViewModel 改经 SyncManager 收发，本地分布式 KV 始终落地兜底，远端失败静默降级，自动同步 30 秒节流 + 进程内单飞。
- 单手模式：`ReadBookViewModel.tapZoneForOneHand` 与 ReaderPage 配合，上 / 下 / 左 / 右点击翻下一页、中间弹菜单、右滑回上一页；开关落盘 `reader.oneHand.b`，入口在阅读页「更多」第一项。
- 阅读体检 v2：LD2- 处方兼容 LD1-，`readerMaxWidthFor` 统一阅读页与体检限宽断点，自动翻页开关与秒数镜像到 AppStorage。
- 强制深色实底：真机证伪 `materialColor` 混色方案（ArkUI `bindSheet` 只要 `systemMaterial` 非空即被系统刷深底 `#FF202224`），最终 `BottomSheet.usePanelTheme` 与 ReaderPage 主 `bindSheet` 全部禁用玻璃材质、使用不透明 `withAlpha(panelColor, 1)` 实底并自绘同源标题。
- 深色控件配色：`ThemeTokens.ets` 新增 `switchSelectedColor` / `switchPointColor` / `switchStyleFor`，56 处 Toggle、16 处 DropDownMenu 触发按钮与 5 处 SegmentedControl 统一接入主题 token；书源管理页真机对比：开关轨道 / 拇指对比 1.34:1 → 7.55:1，按钮描边约 3.5:1。
- 菜单收口与守卫：全工程 13 处 `bindMenu` 迁入 `DropDownMenu`；新增 `forced_dark_guard_test.js`、`dark_control_guard_test.js`、`theme_token_guard_test.js` 等守卫；正式基线 `node test/run-all.js --quiet` 通过 210 文件 / 11437 断言 / 0 失败，`assembleHap BUILD SUCCESSFUL`，关键界面真机截图复核通过。

---
## 1.2.0 更新

（承接 **1.1.2 发布之后**的全部改动：15 个已提交 commit + 本轮入口与阅读设置修复；面向用户要点见 README 更新日志，应用内首次升级弹窗与「关于 → 查看更新说明」共用 `entry/src/main/ets/utils/ReleaseNotes.ets`）

**新增**
1. 应用图标库：内置 18 套图标方案（3 种造型 × 6 种配色），在「我的 → 其它 → 应用图标」切换桌面与应用内图标，当前选中项带对勾与「当前」标记；
2. 安卓 Legado 备份 ZIP 兼容：支持导入与导出，兼容多种目录结构、前导斜杠路径与大文本编码；
3. 书源搜索质量统计与软熔断：按成功 / 空 / 失败与连续失败次数给书源降权，可在设置中查看统计并重置；
4. StarDict 本地词典：导入本地词典 ZIP 后即可离线查词；
5. 划线导出：划线列表支持导出 Markdown / JSON 两种格式；
6. AI 真流式输出：接入 requestInStream 逐字显示，支持中途停止生成与工具调用结果展示；
7. 主题包导出 / 导入：自定义配色可打包分享或恢复；
8. 阅读月报 / 年报与月历热力图：阅读记录页常驻「概览」入口，查看阅读时长、书籍数与活跃日历；
9. 阅读体检与处方码：生成体检报告并一键采用建议，新增字重、对齐、阅读尺等舒适度设置；
10. 连续阅读休息提醒可配置：支持开关与 10–180 分钟自定义间隔（默认 40 分钟），入口在阅读设置面板与「阅读舒适度」；
11. 阅读尺全局开关：在「阅读舒适度」统一开关，阅读页仍可拖动色带；
12. 仿真翻页起手位置感应与仿真 2 档位：按按压位置决定页角半径、阴影、光照与收尾方向。

**修复**
1. 单本书阅读设置页翻页动画、自动播放模式、开关、TTS 引擎等点击不刷新：修复普通 @State 对象不重绘与 @Builder 按值传参两项根因；
2. 阅读设置面板「休息提醒」跳转错误：改为直达「其它设置 → 阅读舒适度」；
3. 阅读体检报告「采用建议」后不刷新、标题出现占位符泄漏；
4. AI 工具调用回灌后最终正文不显示、流式气泡分段不刷新（不改动用户 AI 配置）；
5. Legado ZIP 大文本导出崩溃与 JSON 导出进度卡住：改为有界编码与分块写入；
6. Legado ZIP / StarDict 导入误报「备份包包含非法路径」：规范化相对路径前导斜杠；
7. 划线筛选计数 chip 不刷新与漫画沉浸工具栏守卫失效；
8. 全量守卫测试解析规则与并发抖动：恢复 201 文件 / 10862 条断言全绿；
9. 深色主题下阅读页目录、设置、翻译、词典等菜单看不清：半模态材质深浅改为跟随阅读主题而非应用深浅，目录文字改取阅读主题色板，羊皮纸/青苔/纯黑主题次级文字与强调色对比度提升至 4.5:1 以上；
10. 深色主题下半模态白底浅字、首页更多菜单按钮看不清：通用 BottomSheet 显式使用主题容器底色，首页动作菜单按钮改用主题强调色，系统 Select 下拉补齐选项文字色

**优化**
1. 新增功能入口梳理：书源质量统计、阅读概览、休息提醒、阅读尺与应用图标入口均可达，无死路由；
2. 应用图标入口置于「我的 → AI 对话」上方，移除设置页重复项；
3. 划线 MD/JSON、主题包导入导出、本地词典、月报年报切换等触控区统一扩至 44vp 并补无障碍描述；
4. 阅读器动作清单与入口文案收敛：划线查看与导出共用同一入口；
5. 界面配色全量 token 化：新增派生语义色 SemanticColors、预设色板 PresetPalettes 与资源色兼容层 ResourceColorTokens，消除 UI 硬编码色值与 188 处资源色双轨引用，漫画仿真翻页与内置 Web 服务样式同步跟随主题，全部系统下拉菜单（13 处）统一迁入 DropDownMenu（菜单文字、分组头与底板色均走主题 token），新增守卫测试防回退

施工记录（commit 与关键决策）：

- 新功能 8 个提交：`dde0afc` Legado 备份 ZIP、`f894d08` 书源搜索质量、`f3f1b95` StarDict 词典、`af28f8f` 划线导出、`59807ed` AI 真流式、`bb33663` 主题包、`c82cba5` 阅读月报年报、`5603353` 阅读体检与舒适度设置；修复与交接 `93a1e74` / `53b420e` / `afa01a6`；仿真翻页 `872ca14` / `a1d28a9`
- 阅读设置页不可点击：两层根因叠加。第一层 `ReadConfig` 是普通 class（非 `@Observed`），直接改 `this.cfg.playMode` 不触发 ArkUI 重绘；ArkTS 禁用 `Object.assign`，因此在 `ReadConfig.ets` 新增 `clone()`，以 `this.cfg = this.cfg.clone()` 整体替换。第二层 `@Builder` 按值传参，`chipRow` / `switchRow` 收到的 `current` / `value` 不随 `@State cfg` 刷新，改为只传 `which`、在 Builder 内直接读 `this.cfg`；同时移除造成真机点击失效的 `responseRegion`
- 休息提醒与阅读尺全局入口：`SettingsPageDefs.ets` 新增「阅读舒适度」分组，`ReaderPage.ets` 支持动态时长（10–180 分钟、默认 40）与开关，`toggleRuler` 通过 `SettingsBridge.notify('reader.ruler.b', ...)` 同步全局
- 应用图标：参照 `tvbox-harmony`，`AppScope/app.json5` 声明 18 枚 `alternateIcons`，`AppIconManager` 负责 `bundleManager.setAlternateIcon` 与 `AppPrefs` / `AppStorage` 同步，`MainTabsPage.aboutToAppear` 启动恢复；应用图标入口按用户要求放在「我的 → 其它」首项（AI 对话上方），并标记当前选中项
- 应用内更新记录机制：参照 `tvbox-harmony` 的 `ReleaseNotes.ets` / `LaunchNotice.ets` / `NoticeDialog.ets` 落地，版本号落盘确认键 `release_notes_seen_<version>` 保证每个版本升级后只弹一次；【新增】/【修复】/【优化】分类抬头不加序号且加粗，具体内容连续编号；「关于」页提供当前 / 全部版本说明手动入口
- 质量基线：正式守卫 `node test/run-all.js --quiet` 通过 `201 文件 / 10862 断言 / 0 失败`；新增 `test/entry_optimization_test.js` 91/0、`test/release_notes_test.js` 覆盖更新记录格式与首弹机制

---

## 1.1.2 更新

（承接 **1.1.1 发布之后**的全部改动，共 13 个提交；面向用户要点见 README 更新日志）

**漫画阅读（commit 85cdb71 / 925d1b2 / b81319c / f5be21b / a9b5499 / 54c4f1d / 90ace61）**
- 页漫改为一张图一页，接入与文字书一致的翻页特效与章末换章；漫画翻页独立开关，不再跟随文字书全局设置
- 翻页视图菜单页码贴底，中间点击可唤出菜单；新增仿真 / iOS / 谷歌卷曲翻页
- 对照参考项目补齐进度锚点、九宫格点击、章末过渡卡
- 代码审查修复 6 个 P1 + 2 个 P2；回退条漫自动判定，修复全部漫画变滚动模式的回归
- 新增参考实现分析与审查报告文档（9b559df / c2a93db）

**阅读器（commit 0ea059f / 75c118c / 432e9bc / cdba027）**
- 点击 / 长按手势分离，普通菜单与划线菜单不再一起弹出
- 新增划线 / 笔记列表页；划线改为按需等待初始化，去掉「标记功能还在初始化」误报
- 修正划线初始化断言，测试与实现顺序对齐

## 1.1.1 更新

（承接 **1.1.0 发布之后**的全部改动，共 24 个提交；面向用户要点见 README 更新日志）

**OPDS 书库（commit 793d76b / 55f7a55 / 6ca6b0b / f597b4f / 6f697f6 / 7e94216 / 2493ef8）**
- B1 接入 OPDS / Calibre 书库（只连用户自填目录），按真实 feed 修正解析（封面 rel `/image` `/cover` `/thumbnail`、站外链接、书与目录判定）
- 多源管理 + 下载进度；加入书架改本地书入库（origin=loc_book），修复「书源不存在：opds」
- 下载改后台单例任务管理器 + 任务页（暂停/继续/停止/删除/重试/清空）；深拷贝发布 + 状态化 key + 1s 刷新解决列表不更新
- 文件类型适配移到解析层：`epub+zip` 优先判 EPUB（旧逻辑含 zip 误判 cbz），多 acquisition 收集为 `downloads[]`，只保留本地支持的格式
- 兼容 comic-library CBZ 漫画源（后缀按 URL/MIME 推断）；遇源站 500 异步生成等待重试最长 3 分钟
- 修复大 epub 下载写文件失败；源列表对齐发现页风格、从顶部显示

**EPUB 阅读（commit aa6f1e1 / 708fa7f / 2d2f3e5）**
- B3 EPUB 脚注正确渲染（注文不打断正文）
- 实测 Gutenberg《西游记》spine[0] 是纯图片封面页 → 旧逻辑当第 0 章导致「正文为空」；跳过空正文+有图的 spine 项，老书加首章自愈（现场重解析免重下）
- 封面改优先用 OPDS 远程 URL（本地沙箱路径在书架不稳）
- 大 chunk（100 回塞进 11 个 XHTML）按 TOC fragment `#chapter-NNN` 精确切成每回一章；仅当单 chunk 对应 ≥2 fragment 时启用，其它书行为不变；用真实 chunk-0 验证 11 锚点全覆盖

**目录体验（commit 438d9a5 / 77d8a8e / 6f6b50e / 0e35c08）**
- 目录浮层改独立高对比冷色（不再跟随阅读主题的暗橙 accent），去掉把整行文字淡化成 12% 的 `.opacity`
- 深浅判断用 `this.isDarkTheme()`（FOLLOW_APP 读 appDarkMode），弃用会被亮色兜底坑的 `vm.isDarkTheme()`
- 章节标题统一亮色，不再按 `isChapterTitle` 正则区分明暗（○/〇/中文数字字符类不全导致明暗混杂）
- 目录加上下翻页（每页 41 章，打开定位当前章，页码 `1-41 / 101`），解决窗口化只显示约 20 章的问题

**其它（commit 5203887）**
- 桌面卡片快照测试随公共入口重构更新

## 1.1.0 更新

（承接 1.0.9 发布之后的改动；面向用户要点见 README 更新日志）

- 桌面「继续阅读」服务卡片（2×4，四类书籍联动、翻页即刷新、修复重复点击）
- 书源链接签名过期（403）自动重解析换链并写回目录，缓存/预取同步支持
- 跨设备续读与划线/笔记同步（分布式 KV）
- 缓存保护名单持久化、阅读页异步回调离页判活、JS 正则安全编译、书源解析全量审计

## 1.0.9 更新

（2026-12-10 起，承接 **1.0.8 发布之后**的全部改动，逐层累积到本次 1.0.9 发布；共 37 个提交）

面向 HarmonyOS 7（API 26）的交互与美观优化，按「手感 → 转场 → 无障碍 → 反馈一致性」逐层推进。

**第一层① · 动效换弹簧曲线**
- 新增 `MotionSpring.ets` 弹簧曲线令牌层，集中定义局部反馈（response 0.32 / damping 0.86）
  与柔和浮层（0.45 / 0.82）两档，统一项目弹簧手感
- 朗读条收起、分段指示器滑动改为弹簧曲线（离散状态切换，过冲表现为自然回弹）
- 明确边界：翻页核心的连续进度动画保留原贝塞尔曲线——弹簧会忽略指定时长且欠阻尼过冲，
  会让翻页进度越过 0/1 导致绘制越界；守卫测试锁定这一边界，防止后续批量替换踩坑

**第一层② · 搜索 → 详情共享元素转场**
- 公共封面组件 `BookCoverView` 增加可选 `sharedId`（默认空串，不影响其他调用方）：
  搜索结果封面传 `bookUrl` 作为共享 id，详情页封面容器用同一个路由参数接住
- 转场类型选 `SharedTransitionEffectType.Static`：只做透明度过渡、不改几何位置，
  与项目纯 router 架构兼容；`geometryTransition` 只支持 NavDestination，明确不误用（守卫测试锁定）
- 真机验证搜索 → 详情跳转正常，封面 / 目录 / 按钮显示正常，无白屏崩溃
- 已知边界：详情页加载态尚未渲染封面容器，共享 id 在转场瞬间不在组件树上，
  当前视觉表现为页面交叉淡入而非封面几何飞入；后续若调整加载态可自动升级

**第一层③ · 无障碍描述补全**
- 扫描 29 处「可点击图标按钮缺描述」后确认：核心链路（阅读工具栏、音频播放控制条、
  朗读悬浮条、详情页顶栏）大多已有描述，缺口集中在公共组件的纯图标与书封语义
- 公共书封 `BookCoverView` 加「书名封面」读屏语义（一处改动覆盖搜索 / 书架等所有书封），
  底部浮层关闭按钮补「关闭」
- 不盲补带可见文字的按钮：读屏会重复朗读，反而更吵；守卫测试锁定核心描述不回退
- 真机安装验证书架页书封 / 分段 / 导航正常，无白屏崩溃

**第一层④ · 过界回弹与离手减速一致性核对**
- 核对结论：两种阅读器是不同交互模型，阈值口径不同但各自自洽，不需要强行统一
  - 文字翻阅：进度 0.35 或甩速 900 提交；提交与回弹都按「剩余距离」算 120~320ms，
    快甩短、慢拖长；仿真卷曲与普通翻页口径一致
  - 漫画越界翻章：起手必须已在边界且再推 280vp（>1/3 屏），避免从中间甩到底误翻章；
    首尾章给明确提示
- 红线复核：翻页是连续进度动画，回弹保留贝塞尔曲线；弹簧会过冲越过 0/1 导致绘制越界
- 守卫测试锁定上述参数，防止后续「批量统一手感」误改；真机滑动翻页验证进度连续递增、
  无白屏崩溃

**第二层① · 按压反馈层次化**
- 底部导航、分段控件、阅读页工具栏改用 ArkUI 原生 `clickEffect`（LIGHT 档 + 0.94/0.96/0.95
  轻微缩放），按压从单纯变淡升级为「按下去」的物理反馈；缩放是绘制变换，不改布局与点击区域
- 关键坑：`stateStyles({ pressed: { scale } })` 编译报 10905203，必须用 `clickEffect({ level, scale })`；
  守卫测试锁定这一约束，避免后续回退踩坑
- 保留第一层①的贝塞尔曲线回落与禁用态纯变淡语义，不回退
- 真机验证搜索框展开、分段切换、导航点击正常，无白屏崩溃

**第二层② · 按压反馈推广到详情页按钮组**
- 详情页 `actionRow`（加入书架 / 开始阅读 / 换源）与 `cacheActionRow`（缓存整本 / 缓存未读）
  共 5 个按钮补 `clickEffect`（LIGHT + 0.96），与第一层入口同一套物理手感
- 边界：详情页按钮的「不可用」是 opacity 模拟（`canRead()` / `canChangeSource()`），
  沿用既有语义，不改交互逻辑、不为禁用态单独关闭效果
- 守卫测试锁定 5 个按钮数量与位置；真机点击「换源」面板正常弹出，无白屏崩溃

**第二层③ · 按压反馈推广到音频播放与朗读交互**
- 音频播放页 `AudioPlayPage` 的返回、上一章/下一章、退15秒/进15秒、主播放/暂停、
  定时/目录/停止共 9 个控制键，以及朗读悬浮条 `AloudFloatPage` 的播放/暂停与关闭共 2 个按钮，
  统一补 `clickEffect`（LIGHT + 0.96），与前两层入口同一套物理手感
- 保留禁用态 `opacity: 0.4` 与已有无障碍描述，不回退；守卫测试锁定 9+2 数量与「不用 stateStyles scale」约束
- 真机验证：播放/暂停切换、进15秒（01:18→01:33）、定时面板（关/15/30/60分）、目录（200 章列表）、
  停止返回书架、朗读悬浮条播放/暂停状态切换与进度随朗读推进，均正常无白屏崩溃

**第二层④ · 按压反馈推广到列表项/卡片**
- 搜索结果卡片、书架书封卡片、目录章节行三类最高频列表项补 `clickEffect`（LIGHT + 0.98）
- 卡片面积大，缩放比按钮（0.94~0.96）更轻，避免整卡过冲；长按多选/选择手势全部保留
- 守卫测试锁定 11 项（含"clickEffect 在 onClick 之前、不踩 stateStyles scale 坑、长按手势保留"）
- 真机验证：书封点击进阅读页、目录章节点击跳章、搜索结果点击进详情均正常，无白屏崩溃

**第三层① · 底部导航换用 HdsTabs 原生沉浸胶囊**
- 底栏从自绘胶囊改为 `@kit.UIDesignKit` 的 HdsTabs 原生悬浮胶囊：
  系统材质实时采样背后内容（自绘 backgroundBlurStyle 做不到），材质强度跟随「界面材质」开关
- 采用隔离方案：六个页签为空壳、不吃内容区手势；横滑切页、首尾循环、返回代转、侧边导航等
  原逻辑全部保留，切换开关一行即可回滚到自绘底栏
- 真机验证：六个页签点击跳转/选中态、横滑切页均正常；图标文字在胶囊内垂直居中、
  与内容区水平对齐；相关守卫测试 37/0 + 6/0 + 37/0 + 16/0 通过

**第三层② · 首页顶栏换用 HdsNavigation 沉浸渐变 + 底栏/弹层收尾**
- 首页顶栏改用 `@kit.UIDesignKit` 的 HdsNavigation，标题栏用 `IMMERSIVE_GRADIENT_BLUR`
  真实采样滚动内容变色：滚动时标题栏随卡片/封面渐变模糊，回到顶部自动恢复；
  对比度两态都固定标题与图标色，深浅主题下均清晰可读
- 标题与两个菜单按钮全部走原生接口（原生菜单项 + 系统动作菜单），
  保证点击命中：自定义 stackBuilder 会被标题栏命中层盖住导致按钮点不动（真机实测）
- 修复首页组件弹层遮罩全黑：原误用全不透明 scrim token，改为 32% alpha 标准模态遮罩
- 修复底栏区域多余白底：HdsTabs bar/空壳内容区/根容器统一铺页面背景色，
  并用 expandSafeArea 把绘制区扩展到系统安全区底部，胶囊下方不再露出异色白带
- 修复原生菜单图标在深色主题下看不清：SymbolGlyphModifier 显式跟随主题前景色
- 回滚开关：首页 `USE_HDS_TOP_BAR`、底栏 `USE_HDS_BOTTOM_NAV` 置 false 即可

**第三层③ · 全主 Tab 顶栏统一 HdsNavigation + 分类条进标题栏用真材质**
- 推荐 / 书架 / 发现 / 订阅 / 我的五个主 Tab 顶栏统一换用 HdsNavigation 沉浸渐变，
  标题、菜单、副标题全部走原生接口；保留各自 `USE_HDS_TOP_BAR` 回滚分支
- 底部导航重构成「单个全屏 HdsTabs 直接承载 6 个真实页面 TabContent」，
  按 lxmusic 架构去掉空壳叠加层，消除胶囊下方多余底衬长方形；
  `barOverlap(true)` 下内容铺满到屏幕底、胶囊真正浮在内容之上，各页 Scroll 底部
  用 `HMOS_NAV_FLOAT_RESERVED` 避让；按用户选择放弃循环切页（HdsTabs 无 onGestureSwipe）
- 书架 / 发现的分类条移进标题栏 `bottomBuilder`，挂 HDS `uiMaterial.ImmersiveMaterial`
  真材质（该属性仅在标题栏作用域生效，自绘组件无效），与顶部标题共用同一块玻璃；
  书架用 `bindToScrollable` 绑定滚动容器，让被 Refresh 包裹的 Grid 也能被标题栏采样到滚动量
- 修副标题重复：内置分组改用定义的短标题，避免分组实体名再拼后缀出现「本地 本地」
- 更多菜单（14 项）改由原生「更多」按钮触发自绘浮层，绕开原生菜单无二级子菜单的限制；
  浮层底部加导航避让（`HMOS_NAV_FLOAT_RESERVED`），14 项滚动后全部落在胶囊上方可见可点，
  修复底部「缓存管理 / 书单导入导出 / 日志」等项被悬浮胶囊遮住的问题
- 书架搜索框移进标题栏 `bottomBuilder`（放在分类条下方）：原先放内容区会被标题栏蒙版
  完全盖住看不见；「书源搜索」入口改 primary 实心胶囊 + onPrimary 白字，浅色材质底上也醒目；
  副标题补 `subTitleColor`，深浅主题下始终可读
- 守卫测试全绿：bookshelf_viewmodel 233、group_assign 39、main_tabs_layout 30、
  liquid_glass_coverage 63、explore_source_filter 8、book_source_viewmodel 440（均 0 失败）

**第四层① · 阅读页离散状态弹簧动效补全**
- 朗读控制条折叠态新增统一入口 `setAloudCollapsed()`：FAB 三态分支（关闭→展开、收缩→展开、展开→收成一条）、
  控制条头部展开/收起按钮，与翻页自动收起共用同一条弹簧路径；此前只有自动收起那一条用了弹簧，其余仍是硬切
- 菜单显隐（点击正文中央）补弹簧曲线：条件渲染新建组件本身不参与动画，但依赖 `menuVisible` 的朗读条/FAB
  位置计算一直挂载，能被 animateTo 采样到，真机手感有可见差异
- 边界：翻页核心 4 处 `Curve.FastOutSlowIn` 全部保留 —— turnProgress 是 0→1 连续插值，
  弹簧欠阻尼过冲会越过 0/1 导致绘制越界（见 MotionSpring.ets 实测记录）
- 守卫测试：reader_spring_coverage 11、motion_spring 11、reader_aloud_bar 87、
  flip_edge_consistency 10、card_press_feedback 11、main_tabs_layout 30（均 0 失败）

**第四层② · 目录/设置半模态接 HDS 沉浸材质**
- 阅读器半模态（目录 / 设置 / 翻译 / 词典）接入 HarmonyOS 7 系统沉浸材质：
  `bindSheet` 的 `systemMaterial` 选项（API 26 起 `SheetOptions` 支持）直接传
  `ImmersiveMaterialConfig.materialFor()`，按内容选档 —— 目录用「目录抽屉」、设置用「设置弹窗」、
  翻译/词典用「底部面板」，均走用户总开关与低算力降级判断
- 关键坑：`SheetOptions.backgroundColor` 默认 `Color.White`，不透明底色会整片盖住材质；
  材质生效时显式改 `Color.Transparent`，材质关闭/不支持时回退不透明 `panelColor`
  （避免透出正文重影、深色下发黑的老问题）；移除原来写死的 `BlurStyle.NONE`，模糊交给系统材质接管
- 目录面板的整体底色随材质开关分支：生效时透明让 bindSheet 的系统材质透上来；章节列表容器、
  列表项、书签列表也统一走同一策略，整块面板是一张连续的毛玻璃，上下不再有实色块分界；
  当前章保留 accent 高亮（选中态可辨），材质关闭时全部回退不透明底色
- 真机验证（浅色主题）：目录半模态呈半透明毛玻璃，底层正文透出并被模糊，标题与列表文字清晰可读；
  点章节跳章正常（第 6 → 17 章）、面板自动关闭，功能未被材质改动破坏
- 用户反馈「目录下半部分实色块与上面不一致、不好看」后补修：章节列表容器与列表项原先写死不透明
  `panelColor`，是分界的根因；统一改为 `sheetRootColor()/tocItemColor()` 后，深色主题真机验证整块面板
  是一张连续的深色毛玻璃、上下无分界，文字与当前章高亮仍清晰
- 守卫测试：reader_sheet_material 18、reader_spring_coverage 11、motion_spring 11、
  reader_aloud_bar 87（均 0 失败）

**第四层③ · 护眼模式与主题实时联动**
- 修正 `ReaderPage.isDarkTheme()` 的档位误判：旧实现把 `mode===2`（黄栌 / 暖黄浅纸）当成深色，
  而真深色「月黑 = 4」「纯黑 = 5」反而判浅色 —— 「跟随深色」实际完全失灵；
  改为复用 `ReaderTheme.isDark()` 单一真相源，消除页面内自造的枚举魔数
- 「跟随 App 主题」档位不再硬编码浅色：`@StorageProp('appDarkMode')` + `@Watch` 观察 App 深浅色，
  App 切深 / 切浅时护眼立即重算，不再等下一分钟定时器
- 护眼定时器统一走 `syncEyeTimer()`：只要护眼「仍可能生效」（手动开，或跟随深色且当前为深色）
  就保持时钟运行，使主题切换、跟随开关切换、时段边界都能实时生效，关闭时停表不空转；
  `toggleEye()` / 设置加载 / 跟随开关 / `changeTheme()` / App 深浅变化全部接入同一入口
- 深色档位护眼叠加色按 0.35 折减 alpha：滤光的作用是压低浅色纸面的蓝光，
  月黑 / 纯黑底色本身已是暗色，满强度暖色会把 AMOLED 纯黑糊成灰板；折减后保留一点暖意但不破坏深色层次
- 真机验证：护眼正常（用户确认），主题与护眼联动符合预期
- 守卫测试：reader_eye_theme_sync 37、eye_protection 57、settings_viewmodel 326、
  theme_contrast 233、reader_spring_coverage 11、reader_sheet_material 18（均 0 失败）

**第四层④ · 进入阅读自动全屏沉浸**
- 文字阅读页进入即真全屏：旧实现只调 `setWindowLayoutFullScreen(true)`，那只是让内容延伸进系统条区域，
  状态栏 / 导航条本身仍显示（SDK 明确写了 layout full screen 不影响系统条显示）；
  现按 SDK 成对写法补 `setWindowSystemBarEnable([])` 真正隐藏两条系统栏，退出时逆序恢复
  （先恢复系统条、再退出全屏布局，避免内容跳一下）
- 沉浸默认开启（`reader.immersive.b` 默认 1），手动关闭的选择仍被记住；
  `aboutToAppear` / `onPageShow` / `aboutToDisappear` 三处都落地，从设置页或系统下拉返回不会漏掉恢复
- 漫画阅读页补齐同一套自动沉浸（用户反馈「文字成功、漫画没有」）：复用同一偏好键，
  进页自动隐藏系统栏、离页复位；翻章不再重建页面实例（见下条），全程保持同一副沉浸画面
- 漫画翻章由 `router.replaceUrl` 重建页面改为**原地换章**：直接改 `chapterIndex` 并复用 `load()`。
  旧路径每次换章都会让新页 `aboutToAppear()` 再亮一次工具栏、旧页离页恢复系统条 ——
  表现为「下滑切到下一章弹出菜单栏、状态栏闪一下」（接力标记未能挡住）；原地换章后工具栏保持收起、
  沉浸不复位。保留「往前从章首、往回落末页」接读语义，加载期间加锁避免连翻多章
- 真机验证：文字书进入自动全屏成功；漫画进入自动全屏成功；漫画下滑换章不再弹菜单（用户确认）
- 守卫测试：reader_auto_immersive 33、manga_immersive_toolbar 44、reader_actions 113、
  reader_actions_wired 54、ui_wiring 27（均 0 失败）

**第五层① · 播放页自动全屏沉浸**
- 抽 `theme/WindowImmersive.ets` 作为窗口沉浸统一入口：读同一个偏好键（`reader.immersive.b`），
  成对调用 `setWindowLayoutFullScreen` + `setWindowSystemBarEnable`，与阅读页共用一套开关，
  不再各页各写一遍
- 音频播放页 / 朗读播放页进入即隐藏状态栏与导航条，离页逆序恢复；`onPageShow` 再落地一次，
  从目录等子页返回不会漏掉恢复
- 关键坑：`.catch((raw: ESObject): void => { ...; return true; })` 会让整条链退化成
  `Promise<boolean | void>`，ArkTS 编译报 10505001；catch 必须标注 `boolean` 返回值
- 真机验证：两页进入后系统条全部隐藏、返回后恢复
- 守卫测试：player_immersive 20（0 失败）

**第五层② · 播放控制条「退15秒 / 进15秒」图标不显示**
- 根因：`HIcon` 的 `iconPath()` 对未注册的图标名返回空串，Path 空 commands 不绘制也不报错 ——
  构建与单测全绿，只有肉眼能发现；这两个名字既没进 `SYMBOL_MAP` 也没进 `ICON_PATHS`
- 映射到 HarmonyOS 原生 15 秒符号（`sys.symbol.gobackward_15` / `goforward_15`，
  已在 SDK 符号清单中核实存在）
- 顺带体检全项目 59 个图标名，又发现 `trash`（阅读记录 / 订阅源管理页的删除图标）同样未定义，一并补上
- 守卫测试新增硬断言：所有 `HIcon({ name: 'x' })` 的 x 必须落在两张表之一，
  把「未定义就静默消失」变成可测项（harmony_symbol_icons 112，0 失败）
- 真机验证：控制条五个键图标与文字齐全，全屏沉浸不受影响

**第六层 · 书架 / 发现页搜索栏真机回归（12-11）**
- 背景：交接手册批次把自绘浮层迁成底部半模态后，书架页展开搜索、输入关键词进入空态时，
  「书源搜索」入口和输入框都点不动；发现页展开搜索后，搜索栏与首卡之间多出一截空白
- 书架根因：HDS 标题栏 `bottomBuilder`（搜索栏）与内容区 `NavBarContent` 是兄弟分支，
  内容区在视图树中排在后面，空态铺满时吞掉搜索栏命中；局部 `zIndex`、`hitTestBehavior`、
  `Refresh.enabled`、`bottomBuilder.height` 逐一试过均无效
- 修复：把搜索栏从标题栏移到 `bookshelfBody()` 顶层 `Stack` 浮层，与内容同处一层并 `zIndex(10)`；
  顶部占位 Row 用 `None` 透传分类条点击，搜索栏 Row 加实底防止书封透出造成「重叠」错觉；
  内容区再加一条 60vp 占位，让筛选结果 / 空态清除按钮不再被搜索栏压住
- 发现页根因：搜索栏 Row 已用 `padding-top` 让出标题栏 + 分类条高度，Scroll 内 Column 又让一次，
  双重留白；搜索展开时把 Scroll 的 top padding 归零
- 真机验证：书架搜索输入后按钮 / 输入框均可点、清除按钮不被遮挡；发现页搜索框与首卡之间无空白
- 收尾自查全绿：`bookshelf_delete` 42/0、`bookshelf_viewmodel` 233/0、`card_press_feedback` 11/0、
  `data_change_bus` 318/0、`group_assign` 40/0、`hidden_books` 18/0、`liquid_glass_coverage` 63/0、
  `ui_wiring` 27/0；`ui_spec_audit` P0/P1/P2 全 0

**第七层 · 共享组件动效 + 热区 44vp 基线（12-11）**
- 先做全项目组件扫描与鸿蒙 7 化清单，按 ROI 排三梯队；核实发现清单四项中：
  `SegmentedControl` 的 `build()` 已走系统 `SegmentButton`（自绘指示器是残留死代码），
  `BottomSheet` 已是 `bindSheet` 半模态 + 弹簧吸附，`HdsBottomNav` 是已停用的隔离试验组件
  （现网为 `MainTabsPage` 单套 HdsTabs）——三项已完成或失效，无需改动
- 真正落地两项：`ui/ListItem` 加原生 `clickEffect`（LIGHT + 0.98，列表项面积大、缩放更轻，
  与长按多选和 state layer 三者互不冲突）；三处热区 36/38/40vp 统一改用
  `MD3_TOUCH_TARGET_MIN`（44vp）常量并同步圆角——「下一章」重试按钮 / 「书源搜索」/ 赞助渠道分段
- 守卫新测试 `first_tier_polish` 12/0，锁定 44vp token 与 clickEffect 防回退；
  回归 `press_feedback` 6/0、`card_press_feedback` 11/0、`ui_spec_audit` P0/P1/P2 全 0
- 真机验证：书架搜索栏按钮变为 44vp 胶囊、与输入框高度协调且不遮书封；「我的」页列表项
  点击正常跳主题页、卡片 / 滑杆 / 色板显示完整，无白屏崩溃

**第八层 · 第二梯队核查与规范收敛（12-11）**
- 清单四项经现网代码核查：响应式四页（Home / Discovery / My / BookInfo）实际都是单列列表、
  没有多列网格，「内部列数」无改造对象，强加 Grid 会改交互模型；AppSlider 已用系统
  Slider + trackColor + showTips；DropDownMenu 已用系统 Button + bindMenu；
  NumberStepper 的 `build()` 已用系统 Counter（自绘 stepButton 与 −/+ 字形是死代码）
- 落地真实残留两处：`MainTabsPage` 唤出遮罩硬编码 `0x33000000` 改为
  `Md3ColorScheme.withAlpha(colors.scrim, 0.2)`（暗色主题跟随）；页码指示器左右 padding
  `11` 改 `HMOS_GAP_CARD`(12) token。圆角 `2.5` / `10` 是圆点与胶囊的几何半高，合理豁免保留
- 守卫新测试 `second_tier_polish` 12/0，同时锁定四项核查结论防止照过期手册返工；
  回归 `main_tabs_layout` 30/0、`ui_wiring` 27/0、`first_tier_polish` 12/0、`ui_spec_audit` 全 0
- 真机：首页书封网格与底栏胶囊正常、无白屏；两处改动只在底栏隐藏/唤出态出现，由守卫覆盖
- 用户反馈该态下「页码指示器和导航把手丢了」——核查发现控件其实挂载但被 HdsTabs(zIndex=1)
  盖住。根因修复：三个浮层（遮罩/指示器/把手）补 `zIndex(2)`，图标 18→20vp
- 二次微调（用户反馈「指示器一直显示」）：指示器恢复切页闪现 1.1s 后自动淡出（不再常驻
  0.55）；把手底色与指示器统一为 `surfaceContainerHigh`（MD3 主题 token，深浅/自定义配色
  自动跟随），图标改主题 `primary`，边框与阴影同款，两个底部浮层视觉成一套。
  `second_tier_polish` 守卫扩到 19/0；真机确认圆点与把手清晰可见、点击把手能唤出底栏
- 唤出态底栏点击回归：全屏遮罩曾盖住悬浮胶囊，点 tab 变成「收起导航」。改为遮罩拆两层——
  全屏视觉层仅变暗且 `hitTest=None` 穿透点击，点击层只覆盖内容区（底部避开胶囊+手势条）；
  真机确认点 tab 正常切页且底栏保持、点空白仍可收起。守卫扩到 23/0

**第九层 · 第三梯队规范收敛：Typography 阶梯（12-11）**
- 清单原文「字号 13 档压到 ≤8 档建 typography 阶梯；圆角/间距/硬编码色归入 token」；
  其中间距 11 与硬编码遮罩色已在第二梯队处理，圆角 2.5/10/40 是几何半高豁免、
  18 已随 44vp 热区改掉——剩余核心项就是字号收敛
- 官方 13 档 `HMOS_FONT_*` 是鸿蒙规范不能改；真正问题是 19 个文件散落 74 个本地字号常量
  用了 11/13/15/22 随手值。新建 `theme/Typography.ets` 定义 8 档语义阶梯（全部映射到官方
  token、不新增数值），就近归并（11→12 / 13→14 / 15→16 / 22→20），封面首字母等
  「图形化文字」保留原值豁免
- 只改常量定义行、使用处零改动；新增守卫 `third_tier_polish` 52/0 锁定 8 档与随手值清零；
  回归 first/second_tier、main_tabs_layout、ui_wiring、bookshelf_delete、theme_contrast 全 0
- 真机：书架书封网格与标题、我的页设置列表标题/副标题、角标数字均显示正常，无截断/重叠
- 角标回归（用户反馈）：字号收敛后 4 位数（如 1206）撑宽超出封面右边缘。角标改用
  `TYPO_META`(10fp) + `position 100% / translate -100%` 贴右边缘；再按用户要求用
  `offset x:-4` 向左内缩留呼吸位。守卫扩到 54/0，真机确认 1206 完整且在封面内不贴边

**第十层 · 元数据严格匹配开关（12-11）**
- 「更多 → 封面」新增 **严格匹配书名和作者** 开关，默认关闭（模糊匹配，保持既有行为）。
  打开后书籍定价 / 评分 / 出版信息等事实字段必须「书名 + 作者」双字段都匹配才采用，
  不再用「标题包含 / 有封面就取 / 第一个结果」这类兜底，避免同名不同作者的书串错数据
- 三来源（图书搜索 / 电商定价 / 漫画条目）的最佳匹配函数都加了 strict 路径：双字段归一化
  全等才返回，作者缺失或不符一律 `null`，不降级模糊结果；漫画条目的作者要在详情里做二次校验，
  作者取不到就放弃。归一化会剥掉「著 / 译 / (日)」等噪声，兼容常见作者写法
- 首页「累计阅读书籍价格」的缓存键在严格模式下带作者，同名不同作者各算一本不串价；
  详情页、搜索补封面、首页统计三处调用都按开关传作者与匹配模式
- 新增守卫 `bookmeta_strict_match` 38/38（双字段校验 / 无模糊兜底 / 缓存隔离 / 开关接线），
  既有五个元数据测试全绿，构建通过

**第十一层 · 播放浮动控制栏对齐导航栏样式（12-11）**
- 音频/朗读两个浮动播控胶囊改为与底部导航同一套悬浮视觉：高度 52→56vp（与导航栏
  `HDS_BAR_H` 一致，收起态 56×56 成正圆），底色统一 `surfaceContainerHigh` 主题 token，
  新增 `onSurface 10%` 描边，阴影从纯黑 radius16 改为 `onSurface 18% / radius12 / offsetY3`，
  深浅主题/自定义配色自动跟随；保留背景模糊（自绘组件无法用系统级沉浸材质）
- 新增守卫 `float_bar_nav_style` 21/21（高度 / 底色 / 边框 / 阴影 / 两栏逐行一致），构建通过；
  真机验证待设备恢复

**第十二层 · 配色对比度重设（12-11）**
- 按 WCAG 2.1 重做配色：22 套预设色板 × 8 个表面 + 两份 `color.json`（各 36 token）全量扫描，
  带 alpha 的前景先合成到背景再算比值。判据沿用项目既有口径（正文 ≥4.5 / 大字号 ≥3.0 /
  控件背板 ≥2.2 / `onSurface:surface` ≥7.0 / `outline` ≥3.0）
- **资源层不达标 41 处 → 0**。主要两类：①语义色当文字完全看不清——亮色 `warning #FF9500`
  对白底只有 **1.87:1**、`success #64BB5C` 2.03:1；②文字层级是扁的、暗色甚至是反的——
  亮色 `font_secondary` 与 `font_tertiary` 同值 `#99000000`（都 5.58:1），暗色 `text3`
  反而比 `text2` 更亮。语义色一律按「能当正文用」定深度（Material 700/800 档），
  文字层级重新拉开成严格递减（亮 15.8→7.5→5.6→4.6，暗 21.0→10.6→7.8→5.7）
- 顺带修掉一处**超范围色值真 bug**：`ThemeTokensLight` 的 `onSurface` 写成 `0xFFE5000000`
  —— 9 个 hex 位，`>>24` 取 alpha 得 0x00（全透明）。长得像正常色值、编译不报错，只有审计抓得到
- **其余 10 套预设 21 处 → 0**：保持色相 H / 饱和度 S 不变，只用二分找「刚好跨过门槛、
  离原值最近」的亮度 L，视觉上几乎无感（例 `Lemon.primary #867413→#7E6D12`）
- `theme_contrast_test` 扩到 **233 断言全过**（原 40 条锚点绑了旧色值，改用新值并写明理由）。
  `TransparentColorScheme` 的 38 处**刻意排除**——它设计上就让背景全透明、文字压用户壁纸，
  对比度无法由配色保证
- **对比度合格 ≠ 语义色可区分**：数值全绿后渲染色板预览图复核，发现亮色 `brand #A84A28`
  与 `warn #96400A` 色相都是 16°、并排像同一个颜色，警告语义丢光。只动色相不动亮度档位
  （warn → 琥珀 43°、暗色 warn → 金黄 39°、danger → 正红 358°），拉开后色相差 19–27°
- 真机验证待设备恢复

**第十三层 · 自绘浮层全量迁到系统半模态（12-11）**
- 项目早就有 `ui/BottomSheet.ets`（systemMaterial + 安全区 + 拖拽把手），但只有 6 个页面在用；
  其余全是页面内自绘浮层（`if (this.showXxx) { this.xxxOverlay() }` + 手写遮罩/圆角/阴影）
- **29 个页面 / 71 个自绘浮层迁到 `bindSheet`**，用 `BottomSheet` 的页面 **6 → 34**。
  净变化 `+3980 / −4316`（删掉的自绘布局比新增的槽位多）
- 收益一次到位：系统遮罩、上滑/下滑动画与拖拽把手、关闭按钮、液态玻璃材质
  （`GlassScene.BOTTOM_SHEET`）、安全区自动避让、无障碍焦点管理
- **行为变化（预期，非 bug）**：原来很多面板的遮罩没有 `onClick`、只能点按钮关；
  换成 `bindSheet` 后点面板外也能关。`onBackPress` 逐层关闭全部保留（换组件不是删返回键）
- 用条件挂载（`if (show) { BottomSheet({ show: true }) }`）而非常驻挂载——
  常驻时 `contentSlot` 只绑首帧，后续 vm 变化不重绘
- **2 个刻意保留**：`HomePage.progressOverlay`（`backupBusy` 是「进行中」状态，
  改成可关闭会让用户以为备份取消了）；`MyPage.sponsorOverlay`（赞助图查看器，
  形态是「看图」不是「标题 + 列表」，要改应走 `bindContentCover`）
- 施工纪律（血泪）：切分边界一律按**语法结构**——标题用圆括号深度（跨行三元安全）、
  面板结束用花括号深度（`List`/`ForEach`/嵌套 `if` 安全）；写盘前硬校验 `{}` 计数
  （拦下 3 次半成品）；**一次只迁一页、改一页编译一页**——8 页一起编曾报 79 个错且无法定位
- 换形态后 `test/*.js` 里那些源码级 grep 断言会集体失效（分散在各文件、不会一次报出来），
  已按「改判据、不删不放松」修 3 处：`group_assign` 40/0、`hidden_books` 全过、`ui_wiring` 27/0
- 新增交接文档 `HANDOFF-UI-2026-12-11.md`（状态）/ `HANDOFF-UI-VERIFY-2026-12-11.md`
  （验收 V-1…V-10，按「单测盖不到」排风险）
- 真机验证待设备恢复（29 页逐页浮层清单已在验收文档里）

**第十四层 · 浮动播控胶囊玻璃态（12-11）**
- 音频/朗读两个浮动播控胶囊此前反馈「没有半透明、没有玻璃态」。**根因是底色档位用错**：
  一直用 `surfaceContainerHigh` 的 0.88（后降到 0.72），那是「卡片/弹层」那一档的厚度，
  压在一条悬浮条上必然是实心白牌子
- 对标派音（lxmusic-harmony）的悬浮控件分层配方后重做：
  ①底色取场景配置里的 tint（`TTS_PLAYER_BAR` 浅 `0x33FFFFFF` = 20% 白 / 深 `0x5912110F`），
  不再自己算主题色透明度，与主题页材质档位设置自动联动
  ②模糊档位 `THIN → ULTRA_THICK`（底淡下来后模糊必须够厚，否则背后正文透上来干扰阅读）
  ③描边 `onSurface 10% 灰 → 亮白`（浅纯白 / 深 40% 白，玻璃的厚度感靠这条亮边）
  ④阴影 `onSurface 18% / r12 → 黑 6% / r8`（派音悬浮控件不画阴影）
- 玻璃不可用（用户关掉 / 设备不支持 / 低算力被策略关）时底色补成实色，
  否则只剩一层「半透明脏底」，比纯色更难看
- 结构结论：浮动胶囊由 `OverlayManager` 挂在窗口 UI 树顶层，**不在沉浸光感的生效范围内**
  （`Navigation` 标题栏 / `barPosition=End` 的 TabBar / 弹窗类），系统材质在这里静默失效
  （`Material inactive: out of scope`）。派音的「双导航栏」正是靠 `Tabs.barFloatingStyle`
  把页签栏与迷你播放条塞进那个生效范围才拿到真材质；本项目浮动条是跨页面浮层，
  结构上没有这个位置，只能走 `backgroundBlurStyle` 自绘，差别全在配方
- 真机验证待设备恢复

---

## 1.0.8 更新

（2026-12-09 ~ 12-10，承接 1.0.7 发布之后的改动）

**解析引擎与书源能力强化：本地 4083 源全量审计 + 真机实测驱动的修复。**

搜索与发现
- **首批结果即时显示**：第一本书一到就同步上屏并重置节流/首屏标志，不必攒满 60 个源；
  增量合帧 + 游标去重保证不会卡主线程
- 发现页书单与搜索结果同口径剥 HTML（`<em>` 包裹的书名不再带标签）

解析引擎（@js / 规则求值）
- **修 Date 时间戳语义**：书源里 `Math.round(new Date())` 生成签名时间戳极常见
  （部分书源用 `Math.round(new Date())` 生成签名时间戳），此前解释器把 Date 当普通对象、转数字得 `NaN`，服务端报「不合法时间戳」。
  现在 Date 实例按 ECMAScript 语义参与数值/字符串转换，真机验证该类书源搜索 0 → 20 条
- **@js 宿主对象补齐**：`source/book/chapter` 上真实书源用到的方法名（`getVariable`、`map` 等）
  在未注入宿主时不再抛错（`typeof source.getVariable` 这类探测写法得以成立）；
  chapter 补 `index`/`isVip` 等正文规则常用字段；`java.refreshTocUrl/refreshContent/refreshExplore`
  的请求记录与立即生效行为按上游语义补齐
- **书源 `cache.*` 存储落地**：新增 `SourceCacheStore`，对齐上游「内存 Map + 落盘」语义 ——
  4083 个启用源里 `cache.get` 122 处、`cache.put` 89 处此前无存储。同步读、异步防抖落盘，
  分源隔离 + 备份恢复

有声书源
- 新增 **AudioUrlResolver**，对齐上游 `AudioPlay.loadPlayUrl` —— 播放地址走
  `ruleContent.content` 解析（不是 chapter.url 的播放页），歌词取 `subContent`，
  音频正文不做 HTML 净化；播放页改为先按书源规则解析、失败再降级通用媒体地址抽取

有声书播放（真机实测）
- **播放页完整落地**：UI 对齐朗读页沉浸式布局 + 常驻浮动控制条，书架/详情/目录任一入口都能进
- **后台播放 + 实况窗**：接 AVSession 与音频长时任务，返回键不再销毁会话，退回后台声音继续；
  锁屏与顶部实况窗可播放/暂停/上下章/快进快退，元数据带封面、书名、章名、时长
- **续听进度**：落盘「本书最后听到第几章」，从书架进来直接停在上次那章；
  先定章节再建会话，不会先闪一下第 1 章再跳；暂停/退出/停止均留痕
- **目录直达**：朗读页与音频播放页辅助栏都加「目录」，点章节回到该播放页继续播
  （不再错跳到文字阅读页）；目录点章走 back 消栈，返回一次即可退回书架
- **修切章丢索引**：浮动条回播放页时把会话真实的章节索引传回去，
  不再「怎么切都是第一章」
- **朗读与音频互斥**：打开任一方先停掉对方，两路声音与两条浮动条都不再共存；
  统一共享 AVSession，切换时先撤旧实况窗再建新的，旧播控不再赖着不走

阅读与正文
- **占位章脏目录自愈**：目录只剩 1 章且 URL 带空数组指纹时，联网按规则重拉真实目录
  （真机实测 1 → 1663 章）；空白 HTML 外壳（`<p></p>`）判定收紧，不再把空章节写进缓存
- **阅读器「源自定义」菜单按需出现**：仅当前书源声明了 `customButton` 时才显示该项，
  其他源整项隐藏（此前是常驻项，点进去什么也没有）

书源体检
- **自检书名兜底**：`SourceSelfCheck` 判「详情成功」不再只看 `ruleBookInfo.name` ——
  部分源把书名塞进 intro 模板、详情书名规则本就为空，真实阅读靠搜索结果书名兜底。
  自检口径对齐真实链路，新增 `nameFrom` 标明来源；真机验证这类源详情通过率 0% → 100%
- **弹层空态修复**：BottomSheet / 替换规则页等使用 `contentSlot` 的弹层，内容由 slot 提供时
  不再错误显示「无数据」空态
- 对 4083 个书源做了本地三段式（详情/目录/正文）全量审计与真机分组实测，
  结论与失败归类见 `docs/BOOK-SOURCE-TRIAD-AUDIT-2026-12-09.md` / `BOOK-SOURCE-DEVICE-TEST-2026-12-09.md`

导航与发现页
- **左右滑动切页始终可用**：底栏显示与否都能横滑切页签（原来只在隐藏底栏时开启，
  底栏可见时手势被禁用）
- **发现页过滤无发现功能的书源**：`enabledExplore` 开着但 `exploreUrl` 为空的源不再列出
  （列出来点进去是空列表，等于假入口）；分组计数与可见行走同一判断，
  不会出现「分组写着 5 个源、点进去只有 3 个」

稳定性审查修复（P0/P1/P2，真机验收驱动）
- **搜索串台**：新一轮搜索不再吸收上一轮的延迟结果（`runId` 代际校验 + 结算点 `isStale`），
  页面在 `vm.search()` 之后才同步结果，避免先提交旧表
- **全量搜索收尾闪退**：同步 HTTP 居主线程导致 `THREAD_BLOCK_6S`，用绝对 deadline
  贯穿 connect/握手/读写/重定向并缩短超时；病态源 `@js` 失败风暴不再拖垮 App
- **书源列表改权重后行错位/重复**：先判结构再决定行级还是整表刷新
- **实况窗跨会话互拆**：两个 AVSession 用 `owner`/`epoch` 归属隔离，切播控先撤旧再建新
- **播放器错误态出口**：boot 失败时「下一章」不再被困（改 `switchChapter(delta, force)`）；
  目录令牌先取后删 + 一分钟时效；连点切章用意图号 + boot 单飞防跳错
- **播放意图与引擎状态分离**：`wantPlay` 与 `_playing` 分开，idle 下 toggle 不再
  「图标切了没声音」；异步错误不再被吞
- **@js 宿主对象与变量遮蔽**：`source`/`book`/`chapter` 作局部变量时方法调用命中自身；
  未注入宿主的属性读取有兜底；求值告警在结果行可见（0 结果 + 告警标 FAILED）
- **缓存正确性**：`cache.*` 加 `MAX_ENTRIES` 淘汰 + flush 失败退避重试；`touched` 水位
  防止磁盘旧值复活；刷新请求按章 Map 不再跨章串；预取命中刷新标记时不写旧缓存
- **P2 细节**：释放/媒体同步/自动下一章补 `.catch`；定时器句柄统一清理；浮动条拖动按
  屏幕钳制 + 封面自转前后台门控；备份加 8MB 总量上限；搜索 worker 批次号防 `resume` 后并发翻倍

有声书与书架（真机实测）
- **签名直链过期自动重解析**：部分音频源用带时效签名的直链，几小时后过期返回 403 → CONTAINER_ERR，
  现在用 `chapter.baseUrl` 重解析重播——修「昨天能播今天不能播」
- **起播前探测 Content-Type**：音频地址先探类型，修「Unsupported Format: CONTAINER_ERR」无法播放
- **有声书书源变量丢失与目录未落库**：播放地址按书源规则解析并持久化目录
- **音频书参与书架「最近阅读」排序**：播放进度写回 `books.durChapterTime`（此前只写本地偏好），
  高频写入不广播数据变更；真机验证听完后音频书排到书架第一格

阅读与正文（续）
- **占位章自愈不丢进度**：刷新目录会重置进度到 0，现在自愈前保存 `durChapterIndex/Pos`
  并在成功后还原（真机验证停在第 6/147 章而非回第 1 章）
- **搜索详情直接阅读**：搜索结果书是未上架候选，`books` 表无该行，点「开始阅读」报
  「无此书籍」；现在阅读前静默落库，直接进正文
- **漫画类型标错的运行时兜底**：书源 `bookSourceType` 标成文本导致漫画进文字阅读器、
  只显示图片 URL。不按规则字符串批量改源（实测 4000+ 源中大量误判），改为运行时按
  真实正文检测图片 URL 列表，给出「切换漫画模式」入口
- **JS 动态渲染站点 `webView:true` 正文取不到**：WebView 宿主靠响应式 `src` 切换不触发目标页
  `onPageEnd`，只在 `about:blank` 上取到空壳。改为主动 `loadUrl` + 校验目标页 URL +
  空壳延时重试；fallback 用去选项段的真实 URL；渲染超时缩到 4.5s 快速降级普通请求
  （真机验证《不灭妖尊》第 3、4 章正文正常）

---

## 1.0.7 更新

（2026-12-08 ~ 12-09）

**封面补全可关 + 朗读纯符号段不再卡死 + 搜索结果列表稳定性。**

封面
- 「更多 → 封面 → 封面来源」新增 **从第三方站点补全封面** 开关，默认打开。
  关掉后不再自动从第三方站点补全缺失封面：书籍详情页与搜索结果都不再回填，
  但评分 / 简介等资料照常显示，手动点刷新仍可单次补封面
- 关闭路径覆盖详情页 `loadDoubanMeta` 与搜索结果补封面；首页价格统计不受影响（它只取元数据不算封面）

朗读
- 修纯符号段落（「……」「——」「***」等）送进系统 TTS 合成失败、
  控制器落到 PAUSED 后点「下一段」也切不动的问题。分段器保留这些段落（不丢正文），
  朗读控制器按「是否有可朗读字符」跳过它们：播放、下一段、上一段、按偏移定位都会
  自动落到最近的可朗读段；整章全是符号时直接进下一章，不会把纯符号段送去合成
- 修上一条带来的回归：emoji 结尾会丢字（`a😀😀😀…` 只剩第一段）。
  纯符号 / 纯 emoji 段不再被分段器丢弃，`isBlank()` 判断改由播放层承担

界面
- 语音设置页右上角「TTS 缓存」音乐图标居中：原先直接给 HIcon 设 32×32
  覆盖了组件内部的 16×16 定框，SymbolGlyph 按基线排到左上角；改为外层
  Stack 撑触控区，图标本身保持定框居中

搜索（12-09 增量）
- **搜索范围可选分组或具体书源**：弹窗默认只列全部分组（无上限），过滤框输入时
  同时检索分组名与书源名/URL；书源全量加载，不再被前 80 条截断导致靠后的源搜不到。
  搜索中改范围会先暂停搜索，选完按新范围重搜；范围弹窗改条件挂载修复内容空白
- **进书籍详情暂停搜索而非取消**：搜索页 hide 时保留队列与已完成结果，只取消在飞请求；
  返回后延迟 600ms 自动继续，在飞源退回队列优先重跑，不漏源、不记「已取消」
- **结果列表改增量渲染**：原来每批结果都 `onDataReloaded()` 让 LazyForEach 整表重建，
  几千源全扫时主线程被连续占用导致卡顿/闪退。现在搜索中只 `onDataAdd` 追加新项，
  过滤/排序只在收尾和切换过滤条件这些低频场景生效
- **资源释放强化**：UI 提交改数量+时间双阈值节流、失败源名去重改 Set 消除 O(n²)、
  关闭逐源日志、结果上限 5000→3000、并发上限下调（保持 12/8/4 档位方案）、
  结果上限常量同步到测试断言

搜索（12-09 二次优化）
- **封面按显示尺寸解码**：书封组件原先不设 `sourceSize`，ArkUI 按原始像素解码，
  搜索结果几百上千张书源封面（常见 800×1200）滚动时内存冲到 500MB+ 直接闪退。
  现在按显示尺寸（vp）限死解码像素，书架 / 详情 / 搜索三处同时受益
- **修结果列表 key 重复**：去重按「书名+作者」，列表 key 却用「来源+详情地址」，
  多个结果共享同一详情地址（或源未返回地址时都为空）会产生重复 key，
  LazyForEach 复用错项、渲染错乱甚至崩。key 改为与去重一致的「书名+作者」
- **增量追加合帧**：同一帧内的多次新结果合并成一次追加（16ms 窗口），
  把几千次列表变更通知压到每帧最多一次
- **列表缓存 4 项**：每项都带封面，默认缓存太小会让刚露头的项反复销毁重建、
  重复解码，适度提高后滚动更稳

---

## 1.0.6 更新

（2026-12-07 ~ 12-08）

**鸿蒙 7 全量主题改造 + 手机/折叠/平板适配 + 漫画元数据链 + 换源重构 + 系统分享 +
隐藏底栏后的手势补全 + 一批真机缺陷修复。**

### 12-08 增量

漫画 / PDF 沉浸式阅读（工具栏浮动 + 越界翻章）
- **工具栏从常驻底栏改成浮动卡片**：点画面正中唤出、2.6s 后自动淡出、一滚动就收起。
  原来那一行六项工具永远压着画面下沿，条漫一屏本来就窄，底栏直接吃掉一条内容；
  现在图片区吃满整屏高度，工具只在需要时浮上来（放大态下整体透明度让位，不改布局）
- **越界翻章**：一章读到底再上推 → 下一章；章首再下拉 → 上一章（回到上一章时直接落在
  末页，接着往下读）。判定条件是「**按下时已经贴边**」+ 再推 280vp 两个门槛同时满足：
  只看位移的话，一次「从中间甩到底」的滑动收尾时已贴底，剩下的位移会立刻把章翻走 ——
  读者正想看最后一页反而被翻到下一章。现在「把你带到最后一页的那一下」永远不算翻章，
  必须松手后再推一下；280vp（约 1/3 屏）也比一次章内翻页滑动更长，蹭一点看末尾不会误触
- **矮横幅不再被放大**：超宽页撑满高度本来是为了折叠页 / 跨页分镜，但章节末尾那种
  800×389 的收尾图比视口宽、却只有一屏的 1/6 高，撑满等于放大近 6 倍，一屏只能看到
  一小块，看着像图坏了。现在按「撑满高度不能超过原始像素的 2 倍」卡一道，
  超过就退回按宽度适配（整张可见，想细看再双指放大）

漫画 / PDF 阅读页工具栏（与文字书对齐）
- 底栏从「只有上一章 / 下一章」补成一行六项：**返回 / 目录 / 书签 / 分享 / 设置 / 更多**，
  全部接真实能力（`TocPage` / `BookmarkDao` / Share Kit / `SettingsMangaPage`）
- 书签落的是**页序号**（当前屏顶部那页），书签页点回来能落回原页 ——
  原来 `MangaParams` 不读 `chapterPos`，漫画书签只能回到章首，等于没用
- 「更多」用自绘底部弹层（项目里 `bindSheet` 真机点不动）：重新解析本章 /
  书籍详情 / 全部书签 / 清理本章图片缓存（破坏性项标红）
- 书名与作者改为进页必查 `books` 表：此前只在「没带章节参数」时才查，
  从目录进漫画时书名为空，书签会存成空书名（书签按书名+作者关联，等于丢了）

赞助与反馈
- 「赞助作者」弹窗重做（参考 tvbox-harmony）：渠道改为**分段 Tab 就地切换**，
  不再「先二选一 → 想换再点换一个渠道」两步走；二维码恒放白底容器
  （扫码器依赖白底黑码，深色主题下铺在 surface 上会掉识别率）
- 新增「反馈与建议」入口：QQ 群 / 邮箱 / GitHub Issues（点一行即复制）、
  复制环境信息（版本 · 机型 · 系统，实时读安装包与 `deviceInfo`）、
  导出日志（`flush + logDir + DocumentViewPicker`，文件头自动带上环境信息）
- 顺手修掉一个共性缺陷：**Tab 内的页面是 `@Component`，框架不会调用它的 `onBackPress`**
  —— 反馈 / 赞助 / 退出确认浮层开着时按返回键会直接退到桌面。改为页面把「有浮层开着」
  写进 `dcb:backGuard`，由 `MainTabsPage.onBackPress` 吃一次返回键并广播
  `dcb:backRequest`，页面收到后关最上层

隐藏底栏后的手势补全

- **左右滑动切页**：底栏隐藏时六个页签可横滑切换。显示底栏时仍不可滑——书架分类条、
  各页横向卡片会与切页抢手势，导航一直可见时滑动也只是额外噪音。
  子组件（横向 Scroll / List）优先消费横向手势，局部横滑区不受影响
- **首尾循环**：首页继续右拉接到末页、末页继续左拉接到首页。
  `Tabs` 没有 `loop` 属性（那是 `Swiper` 的，SDK 里查不到），两端只会回弹，
  所以用 `onGestureSwipe` 的逐帧偏移自己兜：`currentOffset` 正常跟手落在
  `[0, (n-1)×宽]` 内，**只有拉到边界才越界**，看符号即可判方向；阈值取屏宽 16%
- 循环瞬切前先把切换动画置 0：5→0 若走默认 300ms 会「倒着」掠过中间 4 页，
  与手指方向相反。切完立刻恢复，并用锁挡住边界回弹的重复触发
- **页码指示器**：滑动时浮出 6 个点（当前页拉成胶囊），静置 1.1s 淡出。
  隐藏导航栏 + 循环滑动会让「滑到第几页」彻底失去参照，纯靠内容判断容易迷路；
  指示器 `HitTestMode.None`，任何时候都不拦内容手势

主题体系

- 11 套预设配色全部改为自生成的现代色阶（`tools/generate_color_schemes.js` 生成，
  对比度门槛由 `test/theme_contrast_test.js` 守）
- **全量颜色 token 化**，配色一处可统一调整；深色主题正文对比度提升
- 深色模式从「设置 → 外观」并入「主题」页，配色与深浅色一处调整
- 「配色方案」「更多」从设置页提级为一级入口（「主题」「更多」），
  当前配色名从设置页右上角移到主题页
- 强制深色时系统状态栏 / 导航条与毛玻璃材质跟随（`theme/SystemChrome.ets`），
  此前系统不知道应用选了深色，状态栏停在浅色、模糊材质按浅色算
- **界面材质终于看得见**：此前「启用沉浸材质 / 强度 / 深色烟熏玻璃 / 低算力也启用」
  四个开关在真机上没有任何反馈。原因是材质只挂在 `systemMaterial`（仅对
  Navigation 标题栏等系统作用域生效），而标题栏背后是窗口底色、没有内容可糊，
  档位调到极厚也跟纯色一样；档位文案还把枚举值直接写出来（`档位：0`，看着像没生效）。
  现在：材质区加实时预览条（色带 + 按当前档位渲染的玻璃层）、档位一律用中文名、
  底部导航的毛玻璃档跟随设置（`theme/MaterialBlur.ets` 做档位映射），
  并修掉「改强度只有芯片变色、文案与模糊不动」的依赖追踪问题
- 主题页深色模式标题块去掉一条横在副标题与分段控件之间的分隔线

详情页换源重构

- 搜索结果按源逐条透传，「可换 N 个源」打开弹层零等待列出已命中源，不再自动重搜；
  无命中时由用户点「搜索其他书源」触发，搜索中可停止
- 候选按章节标题 / 章节号估算进度（`utils/ChapterMatch.ets`），换源后迁移目录缓存
- 详情加载失败不再只给「重试」：页内失败态 +「当前源不可用，请换源试试」主按钮
  （本地书退化为只有「重试」），并保留原始错误
- 删掉「书源」行尾重复的「换源」入口（与底部按钮组重复，同屏两个入口反而犹豫）；
  「资料」「旁白」移入更多菜单（改名「角色资料」「朗读旁白」）

加书架冲突

- 书名归一 + 作者兼容 + 地址不同即判冲突，命中时不写库、不报错，弹面板让用户选
- 「两本都留」沿用已有分组共存（不搬阅读记录）；「替换旧的那本」克隆 → 迁移进度 →
  替换实体，目录为空拒绝迁移；同址同源场景改为认领原实体，进度原样保留

主页与设置

- 六个主 Tab 的顶栏标题改为「图标 + 标题」，补 16vp 左内边距，与正文左缘对齐
  （原先纯文字标题贴在屏幕最左，比正文还靠外）
- 隐藏底栏后底部中央给 56×30 悬浮小把手（命中区扩到 80×46），弹簧式唤出导航；
  点遮罩 / 选中任意 Tab / 返回键收起
- 底栏开关与透明度改 `@StorageLink`，改完即时生效（此前只在启动时读一次，要杀进程）

漫画元数据链收口
- 首页「累计阅读书籍价格」新增漫画价格来源：多站点字段级互补 → 失败退第三方站点，
  详情页 / 搜索页 / 首页三处统一走同一条链
- 阅读记录按 (书名, 作者) 去重回查书籍类型，漫画副本任一为图片书即计入
- `coverOnly` 模式不再因「定价为空」多发一次第三方请求

阅读器与 PDF（真机逐项验证）
- PDF 扫描页清晰度：改用可按尺寸指定的区域渲染，按 CropBox 取渲染区域、倍率自校准、
  出图宽高比自检；普通页 1240×1858 → 1839×2600
- **修复超宽 PDF 只渲染 1/3 页**：区域 bitmap 上限从 4096 提到 7000，
  6236pt 宽的折叠说明书不再被裁（原来 20 格只显示 7 格，右侧与底部全丢）；
  输出再由 finishPage 等比缩到纹理上限
- 超宽页（说明书/横向扫描件）撑满屏幕高度 + 横向滚动看全幅，翻章按钮固定底部、
  竖向滚动条改为 Auto；单指平移手势仅在放大后启用，不再拦截横滑
- 双击放大 / 双指缩放 / 放大后平移钳制，修掉「缩放后图片乱跳/消失」
- 漫画缺图自愈：PDF 页缓存被清掉时按源文件重建
- **修复资源耗尽**：漫画列表改 LazyForEach + 自定义 IDataSource + 缓存 1 页，
  不再一次性解码整本漫画（真机 RSS 滚完整章后回落到 177MB，反复进出无泄漏）
- 封面兜底进一步完善：图床 Referer 防盗链、按书隔离封面目录、
  「先落盘再落库」的 file:// 缓存，返回书架即时显示新封面

入口接线（762 个 onClick / 73 条路由 / 37 个设置项全量审查后收口）
- **阅读器底栏「分享」接系统分享面板**（原第三格「翻译」让位，翻译退到「更多 → 文本」）：
  用鸿蒙官方 Share Kit（`systemShare`），分享「书名 · 章节名 + 原文链接」；面板里自动列出
  微信 / QQ / 邮件 / 中转站等所有接收方，应用侧不维护目标列表、接收方无需逐个适配。
  无可用目标时自动降级为复制到剪贴板。
  **未引入任何第三方分享库**（选型与许可证结论见 `docs/SHARE-OPTIONS-2026-12-08.md`）
- 底栏与「更多」去重：底栏已有的（目录 / 书签 / 搜正文 / 设置 / 朗读 / 分享）不再出现在
  更多菜单里，更多只留底栏放不下的入口；分享排在底栏最后一个动作位（更多之前）
- 「更多 → 替换净化」的过期说明「DAO 已就绪，阅读器未接入」改成「替换规则已在正文生效」：
  正文净化链路其实一直在跑（点开还会提示本章命中了哪几条规则），旧文案会让人以为功能是空的
- 阅读器「更多 → 进度同步」摘除：与整库备份功能重叠且缺单书推/拉封装，不如不留常驻灰项；
  动作表现在不再有「标了未实现」的条目
- 「我的 → 设置」改为「阅读设置」，设置页标题同步（阅读器内半模态本来就叫这个名字），
  字号 / 行距 / 背景 / 翻页这些入口不再和 AI 设置、主题混在一起叫「设置」
- 设置内搜索从「跳回设置页顶部 + 提示分区名」改为**真定位**：设置主页改由 List 承载，
  搜索结果点击后滚到所属分区并把分区标题点亮
- 订阅页「规则 / 收藏」从竖排大卡片（96vp、52×52 图标块）改为横排胶囊，图标+文字整组居中，
  与上方操作行同高
- 推荐页搜索入口的 `›` 字形换成矢量图标（`chevron_right`），换肤与深色下与旁边图标同一套

测试基线
- 全量 **8174 通过 / 19 失败 → 9414 通过 / 0 失败**：修 `run-all.js` 的汇总行解析口径、
  环境依赖（硬编码 tsc 路径改仓库自带 `ohos-typescript`、Windows 路径分隔符、
  缺失的 10MB 外部测试文件改为自合成），以及一批与现实现脱节的过期断言
- `main_tabs_layout_test.js` 补 16 条（21 → 37 条）盯住滑动开关、循环判定、
  瞬切动画与指示器不拦手势

### 12-07 内容

主题（MD3 紫粉 → 鸿蒙语义 + 华为阅读国风）
- 主色改黄栌橙（#B25534）、辅助色宇宙蓝（#0B4CC4），亮/暗两套共 43 个语义色重新定义
- 阅读器五套背景改为「既白 / 黄栌 / 青苔 / 月黑 / 纯黑」，正文对比度 7.5–13.2:1（浅色底全部 ≥7:1）
- 品牌色资源、图标/按钮/弹窗的强调色同步；错误色统一到 error 语义

规范
- 补 hoverEffect(HoverEffect.Highlight) 覆盖控件层与页面层，与按压态叠加的重复项去重
- 按钮/输入框高度统一到 36vp，自绘弹窗宽度加 400vp 上限

多端（手机 / 折叠屏 / 平板）
- 断点补到五档（XS 320 / XL 1440），内容最大宽度 720 / 840 / 960
- 折叠屏：监听 foldStatusChange 进入半折，信息条不预留、菜单面板不超半屏
- 阅读器正文限宽 900 / 780 / 720，翻页几何零改动
- 订阅页列数 3 → 3/4/6 随断点

新功能
- 首页「累计阅读书籍价格」：已读书籍第三方站点定价之和，独立一行；先出缓存、后台逐本补齐并显示进度；只统计人民币定价（台币/港币/美元跳过）
- 设置 · 高级：「允许重计算书源」开关 —— 部分书源用纯 JS 算签名（需数千万步），默认步数上限会误判死循环，开启后放宽

修复
- 设置页滑条数值文案不刷新（通用列表项字段缺 @Prop，父组件重建时被复用旧值）
- 书源管理输入关键词后列表不刷新（计数变了、列表没动）
- 发现页置顶不生效（改 customOrder 但按名称排序）+ 新增「取消置顶」
- 发现页打开一片空白（补骨架屏；排序从每次重建改为加载时一次 + 分组解析缓存）
- JS 解释器缺 `&=` `|=` `^=` 三个复合赋值，含这类写法的书源 jsLib 整段解析失败
- 第三方定价混币种：台币被当人民币计入总额

本地书解析（4 个解析器补齐）
- MOBI HUFF/CDIC 解压（BigInt 移植 Kotlin 64 位码表），补齐 azw3 支持
- EPUB 正文图片抽取：`<img>`/`<image>` 按章复制到按书隔离的图片目录，路径写进章节
- UMD 漫画型不再报「不支持」：JPG 图片块原样落盘，整本一章连续显示
- PDF 扫描页兜底：抽内嵌 JPG/JP2 流走图片章节通道，有图不再报「没有文本层」
- 新增 **CBZ**（ZIP 漫画包）：按自然序排图、按子目录分章，直接接漫画阅读器
- 新增 **FB2**（FictionBook 2.0）：复用本工程 XML 树解析，章节 + 内嵌 base64 图片
- 上述图片统一接入 MangaReaderPage：章节带图片时直接 file:// 渲染，不抓书源、不联网预取
- 10MB 以上超长章按字节偏移拆成约 512KB 子章，打开旧目录即时拆分并迁移阅读进度（不再闪退/回章首）

AI 工具（7 → 22，对齐上游全部）
- 只读 14 个：章节窗口/正文搜索/AI 产物/人物搜索与详情/知识搜索/大纲/记忆回忆等
- 写入 8 个：人物设定·事件·关系/知识条目/大纲节点/记忆存删/AI 产物，统一确认后才落库
- 章节类工具只读缓存、不联网；所有查询有界（章数/条数/字数封顶）

解析能力调研（NOTICE.md §2.0 记录取舍）
- 本地书解析器全部自研，未引入任何第三方解析库；调研过的开源项目逐一记录结论
- 3 个 UMD 实现无 LICENSE 不采用；mupdf 是 AGPL 不采用；pdfium(BSD-3) 可引入但需交叉编译，暂缓

安全与稳定性
- 用户可配置正则统一走 ReDoS 安全闸门（CSS 选择器/标题替换/高亮/书源匹配等 7 处）
- 翻页扫页动画定时器可取消，离页/换章不再有残余帧

## 1.0.5 更新

**书源搜索提速 + 封面兜底 + 导入强化。**

书源搜索
- 并发按设备能力自适应（性能高/中/低 → 12/8/4 路，平板/PC 再加，夹在 3–24），不再把整机拖死
- 搜索专用 DB 投影 + 分片让出，消除点搜索的启动卡顿（点热词 300ms 内出搜索界面）
- 结果按与关键字的相关度排序（完全匹配 > 前缀 > 包含 > 子序列 > 作者命中）
- 搜索资源治理：任务队列限并发替代一次建 4000 Promise、取消时销毁在飞请求、超时收敛（10s/20s）、结果上限 5000，长搜不再闪退

书源导入
- 兼容紧凑型 JSON：单行压缩、一行一条 JSONL、`{...}{...}` 拼接、注释/尾逗号、BOM 零宽字符
- 本地导入弹窗显示解码后的完整文件路径；修复「要选两次文件才生效」

封面与书架
- 封面全链路兜底：无封面/占位图自动从第三方站点获取，破解图床防盗链（带 Referer），按书隔离缓存
- 新书加入书架后台补目录，网络书未读角标恢复；补完封面返回书架直接可见，无需重启

界面
- 修复大屏下底部导航胶囊右侧贴边、末项被压窄

## 1.0.4 更新

**推荐页 + 第三方封面兜底 + 全局 UI 统一。**

推荐页
- 底部导航新增「推荐」tab，多书站聚合首页
- QQ `__NUXT__` 解析器与四站解析器，分类聚合/热度排序/QQ 大图标横滑区
- 修封面空、角标遮挡、底栏遮挡、新书速递无法点击

第三方封面兜底
- 搜索按书名查第三方站点补封面；详情页加「书籍资料」卡片（评分/出版社/ISBN/装帧/定价等，无值显示「无」）
- 详情页无封面时从第三方站点回填；搜索封面带入详情，加入书架不丢封面

UI 统一
- 5 个主页面标题栏统一（字号/加粗/居中）
- 右上角按钮统一 36vp 圆形实心 + 20vp 图标 + 按压反馈，位置/间距/垂直居中对齐
- 主色降饱和（#0A59F7→#0B4CC4）；AI 对话气泡多轮修复

功能与修复
- 自动备份（24h 间隔 + 三开关）；备份时间戳修复
- 「我的」页移除 AI 服务商，改在 AI 设置里以「AI 预设」呈现
- 漫画阅读进度落盘、翻页手势修复、断点续读
- 书源全选/反选后列表不刷新；朗读段/章图标对调；搜索书源状态面板默认收起

## 1.0.3 更新

**朗读的后台播控与浮动胶囊。**

实况窗 / 锁屏

- 4 个按键落地：上一章 / 下一章 / 上一段 / 下一段。靠 `setMediaCenterControlType`
  主动声明（API 26）—— 光注册监听不够，系统不会替应用猜该放几个键
- 启用播放队列，让上一章/下一章真正可用；跨章边界有兜底
- 卡片补上封面与真实书名（封面下载解码成 `PixelMap`，系统不加载 http 地址）
- 按字数 ÷（4.5 字/秒 × 倍速）估算本章时长，位置经
  `position.elapsedTime` 交给系统推算当前时间
- 快进/快退按系统给的 `time` 折算成段（内含 ×4 放大，15 秒约 20 段）

浮动胶囊

- 弹簧收缩式：收起只有封面圆圈（56×52），点开是完整播控（276×52），
  过渡用 `curves.springMotion`。点封面展开/收起，双击回播放页
- 播放时封面自转（60°/秒，6 秒一圈），暂停即停、不复位角度
- 应用级全局浮层（`OverlayManager`），所有页面可见
- 拖动跟手，且拖完不会误触展开

朗读本身

- 跳段先通知位置再合成：以前连点会把每次合成作废，一段都播不出来
- 进度落盘并与阅读页实时联动；换书时先存完旧书进度再起播新书

已知限制

- 实况窗**不画总时长进度条**：朗读是 TTS 逐段合成，没有连续音频流，
  系统侧 `MediaSynchronousSink: Get duration failed` 一直报。总时长改写进
  副标题文本（`第 7 章 · 本章约 12:30`），当前时间正常走动
- 卡片按键的图标由系统按控件类型渲染，应用无法自定义（"下一章"显示成
  "下一首"的样式）
