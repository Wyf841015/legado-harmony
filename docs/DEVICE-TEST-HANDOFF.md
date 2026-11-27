# 真机闭环测试交接文档（DEVICE-TEST-HANDOFF）

> 交付基线：`fbad5e8`（**真编译 BUILD SUCCESSFUL / 0 ERROR，产出 `entry-default-unsigned.hap` 6.7MB**）。
> 交接对象：有 DevEco Studio / 真机 / 完整 HarmonyOS SDK 的闭环测试 agent。
> 工程根：`/vol3/1000/hermes/legado-harmony`，包名 `com.hermes.legado`，API 26。
> 编译环境：`/vol2/1000/DevEco`（华为官方 Command Line Tools 26.0.0.865 / hvigor 6.26.9 / JDK 21），详见其 `SETUP.md`。

## 0. 一句话背景

Android 开源阅读 legado（GPL-3.0）→ HarmonyOS ArkTS 全量重写。
**本机（开发环境）已能真编译出 HAP，但没有真机，所有 UI 的运行时行为从未验证过**——
静态层面已做到：真 ArkTS 编译器 `assembleHap` 0 ERROR、全部业务逻辑进 ViewModel 并有 Node 转译断言、
自制检查器 0 错误、25 个测试脚本全绿。真机侧要做的就是把「能编译」变成「能运行」。

> 历史：首次真编译曾暴露 63 个 ArkTS 语义错误（自制检查器抓不到），已全部修复于 `fbad5e8`，
> 完整诊断与修法见 `/vol2/1000/DevEco/COMPILE-ERRORS.md`。

## 1. 环境与验证命令（在开发机 / 真机侧各跑一次）

```bash
# 真编译（本机可用）：BUILD SUCCESSFUL / 0 ERROR，产出未签名 HAP
bash /vol2/1000/DevEco/scripts/build.sh

# 静态全量（本机可用）：0 错误 / 195 诊断 / 22 文件为基线
cd /vol3/1000/hermes/legado-harmony/.compiler && ./run.sh

# 逻辑回归（本机可用，全部应 0 失败）：
node test/cache_download_viewmodel_test.js   # 90
node test/backup_viewmodel_test.js           # 64
bash test/run_comic_tests.sh                 # 292
bash test/run_settings_tests.sh              # 266
node test/local_book_loader_test.js          # 50
node test/font_anti_crawler_test.js          # 35
# …以及 test/ 下其余 *_test.js / run_*.sh（合计 ~4,400 断言）
```

真机侧只需 DevEco 打开工程 → 真机运行。遇到行为与预期不符，先对照
`docs/UI-layer-verification-limits.md`（build() 体被检查器清空的机制说明）。

## 2. 页面清单与每页验收点（路由 pages/*，共 11 个）

| 页面 | 入口 | 验收点 |
|---|---|---|
| BookshelfPage | 桌面 | 书架增删/分组/排序/搜索；长按多选；确认弹窗为 **Stack 遮罩 @Builder**（非系统 Dialog），点遮罩关闭 |
| ReaderPage | 书详情→开始阅读 | 翻页/菜单/进度保存；TXT/EPUB/MOBI/PDF/UMD/MD 六格式经 `LocalBookLoader` 分发 |
| BookInfoPage | 书架点书 | **「缓存整本/缓存未读」发起后跳 DownloadPage**；换源 BottomSheet；封面缓存 |
| SearchPage | 书架搜索 | 搜索/多源并发结果；点结果进 BookInfo |
| BookSourcePage | 设置入口 | 书源导入（JSON 单个/数组）/校验/启停 |
| SettingsPage | 设置 | 10 套配色写入 `appColorScheme`（注意 EntryAbility 写的是 string，页面 resolveColors 有兜底——真机若首帧配色不对，根因在 ability 侧） |
| ReadAloudPage | 阅读菜单 | 朗读播放/暂停/换源；页面与 TtsEngineStore 装配层为最后一批产出，**运行时零验证** |
| TtsEnginePage | 朗读设置 | TTS 引擎配置 |
| CacheManagePage | 设置→更多→缓存管理 | 总览/按天数清理/配额清理/全部清理（遮罩确认）/保护名单（保护后「清理」按钮置灰并拒绝） |
| DownloadPage | BookInfo 发起 | 进度条/暂停/继续/取消（遮罩确认）/失败续传/并发滑杆；与 BookInfo 共享 **sharedDownloader() 单例** |
| BackupPage | 设置→更多→备份与恢复 | 本地备份落盘 / 解析预览 / 三种书源冲突策略 / 恢复（遮罩确认）/ WebDAV 连接·上传·列表·拉取预览 |

**入口接线（已完成）**：SettingsPage「更多」分组 → 书源管理 / 缓存管理 /
备份与恢复（`otherSection`，router.pushUrl）；下载入口在 BookInfoPage「缓存整本/未读」。

## 3. UNVERIFIED 清单（优先打这些）

1. **ArkWeb 同步 proxy 能否同步返回 `java.ajax()` 响应体**——书源 JS 引擎核心路径，
   若不能同步，`rule/` 的 js 翻译层要改异步（影响面大，最先验证）。
2. **FontAntiCrawler 真书源效果**——合成样本全过，真字体跨映射还原未实测（正文乱码书源）。
3. **ReadAloudPage / TtsEnginePage 运行时**——页面是 429 限流期产出，无任何运行时验证。
4. **漫画进度映射**——「进度页 0-1000」↔ `durChapterPos` 换算、RTL、p001 > p2 自然排序怪癖。
5. **Stack 遮罩确认弹窗**——三层确认弹窗（删书/取消下载/恢复备份）的触摸穿透与 scrim 颜色。
6. **下载并发**——并发 > 4 时书源限流/重试栈（`retryBackoffMs`）表现。
7. **本地书 6 格式**——`LocalBookLoader` 分发链（TXT 需 >1000 字节章节间隔才识别多章，见 MIN_MATCH_GAP）。

## 4. 真机坑清单（历史验证过的，直接对照）

- `@CustomDialog` 必须 `customStyle: true` 才按组件样式画（本项目已改用页面内 Stack 遮罩，无此问题）。
- ArkWeb 加载失败错误码 `17100001` = 代理/网络层问题。
- `relationalStore` **没有** PRAGMA foreign_keys——外键逻辑在 DAO 层。
- LazyForEach 刷新：改数据源必须配合键值生成器，直接改数组内容不刷新。
- CEF/WebView 下 `<script defer>` 可能不执行（若后续加 Web 帮助页）。
- `entryability/EntryAbility.ets` 把 `appColorScheme` 写成 **string** 而组件按 `Md3ColorScheme` 读——
  SettingsPage 已兜底；若真机首帧主题闪烁，从这里修根因。

## 5. 设计取舍（不是 bug，验收时按此口径）

- 分组恢复**不落库**（P1 无 book_groups DAO），备份/恢复界面都如实标注数量。
- 书源冲突策略默认「覆盖」，可选跳过/副本；书籍按 bookUrl 覆盖。
- WebDAV 凭据只存进程内（MemoryBackupFilePort / 内存表单），重启需重填——
  真机阶段如需持久化，把两个 Memory 端口换成 preferences 实现即可，接口不变。
- 下载页是「控制台」，发起入口在书详情页（与 legado 上游一致）。
- Crypto 模块保留未接线（TD-7）；`analyzeRule` 的 `textDecoder` 钩子默认关闭，由书源 `queryTTF` 触发。

## 6. 回归纪律

- 每修一个真机问题 → `./run.sh` 保持 0 错误 + 跑对应 `test/*_test.js`。
- 改 ViewModel 逻辑必须同步改断言（多个套件有源码 regex 断言，改源码会挂测试）。
- ArkTS 硬规则见 `CONVENTIONS.md` §0（禁 any/@ts-ignore/裸对象字面量/重载/交叉类型）。

—— 交付即此文档 + git 仓库当前 HEAD。祝顺利。
