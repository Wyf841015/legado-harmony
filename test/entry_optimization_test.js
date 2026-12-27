/**
 * 2026-12-24 入口与设置优化综合守卫（对应 5 项修改）。
 *
 * 覆盖：
 *  ① BookReadConfigPage 普通 @State 对象整体替换刷新 + TTS 引擎/图片样式可点击编辑
 *  ② 全局入口优化：阅读概览常驻、书源质量统计、导出/导入触控区
 *  ③ 连续阅读休息提醒开关 + 时长设置（10–180 分钟，默认 40）
 *  ④ 阅读尺全局开关入口与阅读页开关双向同步
 *  ⑤ 应用图标设置：18 枚 alternateIcons、启动恢复、选中态标记
 *
 * 运行：node test/entry_optimization_test.js
 */
'use strict';
const __ROOT = require('path').join(__dirname, '..');
const fs = require('fs');
const path = require('path');

const read = (rel) => fs.readFileSync(path.join(__ROOT, rel), 'utf8');
const ETS = 'entry/src/main/ets/';

let pass = 0, fail = 0;
function ok(cond, label, extra) {
  if (cond) { pass++; } else {
    fail++;
    console.log('  FAIL: ' + label + (extra === undefined ? '' :
      ' -> ' + (typeof extra === 'string' ? extra : JSON.stringify(extra))));
  }
}
function contains(haystack, needle, label) {
  ok(haystack.indexOf(needle) >= 0, label, '找不到: ' + needle);
}
function countMatches(haystack, re) {
  return (haystack.match(re) || []).length;
}

function main() {
  const cfgPage = read(ETS + 'pages/BookReadConfigPage.ets');
  const settingsDefs = read(ETS + 'settings/SettingsPageDefs.ets');
  const settingsBridge = read(ETS + 'utils/SettingsBridge.ets');
  const readerPage = read(ETS + 'pages/ReaderPage.ets');
  const appIconMgr = read(ETS + 'utils/AppIconManager.ets');
  const appIconPage = read(ETS + 'pages/AppIconPage.ets');
  const mainTabs = read(ETS + 'pages/MainTabsPage.ets');
  const appJson5 = read('AppScope/app.json5');
  const moduleJson5 = read('entry/src/main/module.json5');
  const mainPages = read('entry/src/main/resources/base/profile/main_pages.json');
  const qualityStore = read(ETS + 'service/SourceQualityStore.ets');
  const qualityPage = read(ETS + 'pages/SourceQualityPage.ets');
  const readRecordPage = read(ETS + 'pages/ReadRecordPage.ets');
  const readRecordOverview = read(ETS + 'pages/ReadRecordOverviewPage.ets');
  const markingList = read(ETS + 'pages/MarkingListPage.ets');
  const customTheme = read(ETS + 'pages/CustomThemePage.ets');
  const dictRule = read(ETS + 'pages/DictRulePage.ets');
  const readerActions = read(ETS + 'core/ReaderActions.ets');

  /* ═══ ① BookReadConfigPage 刷新与可编辑 ═══ */
  console.log('\n[1] BookReadConfigPage 点击刷新与可编辑项');
  contains(cfgPage, 'private commitCfg(): void {', '存在整体替换刷新方法');
  contains(cfgPage, 'this.cfg = this.cfg.clone();',
    '通过整体替换触发 @State 重绘');
  const cfgModel = read(ETS + 'core/ReadConfig.ets');
  contains(cfgModel, 'clone(): ReadConfig {', 'ReadConfig 提供显式 clone（ArkTS 禁用 Object.assign）');
  ok(countMatches(cfgPage, /this\.commitCfg\(\)/g) >= 4,
    '各配置写入点均调用 commitCfg', countMatches(cfgPage, /this\.commitCfg\(\)/g));
  // 四个写入分支（编辑弹层 / switchRow / chipRow / Slider）都要整体替换刷新
  for (const field of ['this.cfg.playMode = PLAY_MODES[i]', 'this.cfg.pageAnim = PAGE_ANIMS[i]',
    'this.cfg.ttsEngine = value', 'this.cfg.imageStyle = value',
    'this.cfg.audioGain = Math.round(v)']) {
    contains(cfgPage, field, '写入 ' + field);
  }
  // @Builder 按值传参不刷新：chipRow/switchRow 必须只传 which、在 Builder 内直接读 this.cfg
  contains(cfgPage, 'chipRow(label: string, which: number)', 'chipRow 只传 which');
  contains(cfgPage, 'switchRow(label: string, hint: string, which: number)', 'switchRow 只传 which');
  contains(cfgPage, 'which === 1 ? this.cfg.playMode : this.cfg.pageAnim',
    'chipRow 内直接读 @State cfg');
  contains(cfgPage, "this.chipRow('翻页动画', 2)", '翻页动画调用不按值传 current');
  contains(cfgPage, "this.chipRow('自动播放模式', 1)", '自动播放模式调用不按值传 current');
  contains(cfgPage, "this.switchRow('拆分长章节', '超长章节按段落切开，避免单页过长', 4)",
    '开关行调用不按值传 value');
  const cfgBody = cfgPage.slice(cfgPage.indexOf('private commitCfg(): void {'));
  for (const field of ['this.cfg.reverseToc = on', 'this.cfg.useReplaceRule = on',
    'this.cfg.reSegment = on', 'this.cfg.splitLongChapter = on']) {
    contains(cfgBody, field, '写入 ' + field);
  }
  contains(cfgPage, "import { TtsEngineStore }", '接入 TTS 引擎仓库');
  contains(cfgPage, 'await TtsEngineStore.shared().load()', '加载 TTS 引擎列表');
  contains(cfgPage, 'listEnabled()', '读取可用引擎');
  contains(cfgPage, 'this.editorVisible', '存在编辑弹层状态');
  contains(cfgPage, '.bindSheet($$this.editorVisible, this.editorSheet()', '编辑弹层已挂载');
  contains(cfgPage, 'this.openTextEditor(1)', 'TTS 引擎行可点击');
  contains(cfgPage, 'this.openTextEditor(2)', '图片样式行可点击');
  contains(cfgPage, 'HMOS_TOUCH_TARGET_MIN', 'chipRow 触控热区已提升');
  contains(cfgPage, 'ClickEffectLevel.LIGHT', 'chipRow 具备鸿蒙 7 点击反馈');
  // 不允许再有「未实现」的头部注释误导
  ok(cfgPage.indexOf('TTS 引擎参数透传') < 0, '头部注释不再标注未实现');

  /* ═══ ② 设置入口与开关常量 ═══ */
  console.log('\n[2] 设置页入口与 SettingsBridge 常量');
  contains(settingsBridge, "KEY_READER_RULER: string = 'reader.ruler'", '阅读尺键常量');
  contains(settingsBridge, "KEY_REST_REMINDER_ENABLED: string = 'reader.restReminder.enabled'",
    '休息提醒开关键常量');
  contains(settingsBridge, "KEY_REST_REMINDER_MINUTES: string = 'reader.restReminder.minutes'",
    '休息提醒间隔键常量');
  const myPage = read(ETS + 'pages/MyPage.ets');
  contains(myPage, "this.mk('应用图标'", '我的页有应用图标入口');
  contains(myPage, "'pages/AppIconPage'", '应用图标路由指向 AppIconPage');
  ok(myPage.indexOf("this.mk('应用图标'") < myPage.indexOf("this.mk('AI 对话'"),
    '应用图标位于 AI 对话上方');
  ok(settingsDefs.indexOf("nav('应用图标'") < 0, '设置页不再重复放应用图标入口');
  contains(settingsDefs, "new SettingGroup('阅读舒适度'", '新增阅读舒适度分组');
  contains(settingsDefs, "sw('reader.ruler'", '阅读尺全局开关');
  contains(settingsDefs, "sw('reader.restReminder.enabled'", '休息提醒开关');
  contains(settingsDefs, "txt('reader.restReminder.minutes'", '休息提醒分钟数设置');
  contains(settingsDefs, "nav('书源搜索质量统计'", '书源质量统计入口');
  contains(settingsDefs, "'pages/SourceQualityPage'", '书源质量统计路由');
  contains(mainPages, '"pages/SourceQualityPage"', '路由表含 SourceQualityPage');
  contains(mainPages, '"pages/AppIconPage"', '路由表含 AppIconPage');

  /* ═══ ③ 休息提醒开关与动态时长 ═══ */
  console.log('\n[3] 连续阅读休息提醒动态化');
  contains(readerPage, 'private restReminderEnabled: boolean = true;', '休息提醒开关状态');
  contains(readerPage, 'private restReminderMinutes: number = 40;', '休息提醒时长状态');
  contains(readerPage, 'loadReaderExtras()', '阅读页重新可见时重载设置');
  contains(readerPage, "'reader.restReminder.enabled.b'", '读取休息提醒开关持久化');
  contains(readerPage, "'reader.restReminder.minutes'", '读取休息提醒时长持久化');
  contains(readerPage, 'Math.max(10, Math.min(180, this.restReminderMinutes))',
    '时长 clamp 到 10–180');
  const resumeBody = readerPage.slice(readerPage.indexOf('private resumeRestReminder('),
    readerPage.indexOf('private pauseRestReminder('));
  ok(resumeBody > '', '找到 resumeRestReminder');
  contains(resumeBody, 'if (!this.restReminderEnabled)', '关闭时不启动提醒定时器');
  const checkBody = readerPage.slice(readerPage.indexOf('private checkRestReminder('),
    readerPage.indexOf('private applyKeepScreenOn('));
  contains(checkBody, 'minutes * 60 * 1000', '按设定时长计算阈值');
  contains(checkBody, '已连续阅读 ${minutes} 分钟', '提示文案显示实际分钟数');
  contains(readerPage, 'SettingsBridge.notify(\'reader.ruler.b\'', '阅读尺开关同步设置页');
  // 阅读页设置面板「休息提醒」跳全局设置
  contains(readerPage, 'pages/SettingsOtherPage', '休息提醒行跳转其它设置页（阅读舒适度分组所在页）');

  /* ═══ ④ 入口优化 ═══ */
  console.log('\n[4] 入口可达性与触控尺寸');
  contains(readRecordPage, "router.pushUrl({ url: 'pages/ReadRecordOverviewPage' })",
    '阅读记录页常驻「概览」入口');
  contains(readRecordPage, "'阅读概览：月报年报与阅读习惯'", '概览按钮无障碍描述');
  contains(readRecordOverview, 'HMOS_TOUCH_TARGET_MIN', '月报/年报 chip 触控热区');
  contains(readRecordOverview, "'上一时间段'", '上一时间段无障碍描述');
  contains(readRecordOverview, "'下一时间段'", '下一时间段无障碍描述');
  contains(markingList, "'导出 Markdown'", 'MD 导出无障碍描述');
  contains(markingList, "'导出 JSON'", 'JSON 导出无障碍描述');
  contains(customTheme, "'导入主题包'", '主题包导入入口');
  contains(customTheme, "'导出主题包'", '主题包导出入口');
  contains(dictRule, "'导入本地 StarDict 词典 ZIP'", '本地词典导入无障碍描述');
  contains(readerActions, '打开划线列表，可选导出 Markdown / JSON', '划线导出动作描述一致');
  contains(readerPage, "id === 'list_marks' || id === 'export_marks'",
    '查看/导出划线统一走划线列表页');
  contains(qualityStore, 'allRecords(): SourceQualityRecord[]', '质量统计可读取全部记录');
  contains(qualityStore, 'clear(): void', '质量统计可重置');
  contains(qualityPage, 'this.store.clear()', '重置按钮接线到 clear');

  /* ═══ ⑤ 应用图标设置 ═══ */
  console.log('\n[5] 应用图标库、选中标记与启动恢复');
  const iconCount = countMatches(appIconMgr, /res: \$r\('app\.media\.app_icon_/g);
  ok(iconCount === 18, 'AppIconManager 声明 18 枚图标', iconCount);
  const altCount = countMatches(appJson5, /"name": "[abc]_/g);
  ok(altCount === 18, 'app.json5 声明 18 枚 alternateIcons', altCount);
  const idsInMgr = (appIconMgr.match(/id: '([abc]_[a-z_]+)'/g) || [])
    .map((s) => s.slice(5, -1));
  const idsInJson = (appJson5.match(/"name": "([abc]_[a-z_]+)"/g) || [])
    .map((s) => s.slice(9, -1));
  ok(idsInMgr.length === idsInJson.length && idsInMgr.every((id, i) => id === idsInJson[i]),
    '图标库 ID 顺序与 alternateIcons 完全一致', { mgr: idsInMgr.length, json: idsInJson.length });
  contains(appIconMgr, 'bundleManager.setAlternateIcon(icon.id)', '运行时切换桌面图标');
  contains(appIconMgr, 'AppPrefs.setString(ctx, PREF_APP_ICON_ID, icon.id)', '持久化图标选择');
  contains(appIconMgr, 'AppStorage.setOrCreate<string>(APP_ICON_STORAGE_KEY, icon.id)',
    'AppStorage 驱动界面即时刷新');
  contains(appIconMgr, 'initAppIcon(ctx: common.Context)', '启动恢复函数');
  contains(mainTabs, 'import { initAppIcon }', '主框架导入图标初始化');
  contains(mainTabs, 'initAppIcon(getContext(this))', '主框架 aboutToAppear 恢复图标');
  contains(appIconPage, '@StorageLink(APP_ICON_STORAGE_KEY)', '图标页订阅当前图标');
  contains(appIconPage, 'private isSelected(item: AppIconItem): boolean {',
    '选中态判定放在方法内（@Builder 不允许局部变量声明）');
  contains(appIconPage, 'return item.id === this.appIconId;', '逐项计算选中态');
  contains(appIconPage, "Text('当前')", '选中项显示「当前」文字');
  contains(appIconPage, "HIcon({ name: 'check'", '选中项显示对勾角标');
  contains(appIconPage, 'width: this.isSelected(item) ? 2 : 0', '选中项高亮边框');
  contains(appIconPage, "'，当前已选中'", '选中项无障碍描述');
  contains(appIconPage, 'applyAppIcon(getContext(this), id)', '点击应用图标');
  contains(appJson5, '"icon": "$media:app_icon_a_pine_gold"', '默认图标为松墨鎏金');
  contains(moduleJson5, '"icon": "$media:app_icon_a_pine_gold"', 'EntryAbility 图标同步');

  // 18 枚 PNG 资源都存在
  let missing = 0;
  for (const id of idsInMgr) {
    const p = path.join(__ROOT, 'entry/src/main/resources/base/media/app_icon_' + id + '.png');
    if (!fs.existsSync(p) || fs.statSync(p).size < 1024) { missing++; }
  }
  ok(missing === 0, '18 枚图标 PNG 资源均存在且非空', 'missing=' + missing);

  // ── ⑥ 启动闪屏：显示用户选中图标（参照 tvbox-harmony） ──
  console.log('\n[6] 启动闪屏显示选中图标');
  const splash = read(ETS + 'components/SplashOverlay.ets');
  const entryAbility = read(ETS + 'entryability/EntryAbility.ets');
  const launchNotice = read(ETS + 'utils/LaunchNotice.ets');
  const transparentPng = path.join(__ROOT,
    'entry/src/main/resources/base/media/start_window_transparent.png');
  ok(fs.existsSync(transparentPng) && fs.statSync(transparentPng).size > 1024,
    '存在透明启动窗口图标资源');
  contains(moduleJson5, '"startWindowIcon": "$media:start_window_transparent"',
    '系统 startWindowIcon 改透明，避免冷启动先闪默认图标');
  contains(entryAbility, 'initAppIcon(this.context)', 'EntryAbility 启动即恢复选中图标');
  contains(splash, '@Prop iconId: string = DEFAULT_APP_ICON_ID',
    '闪屏接收选中图标 ID（@StorageLink 由主框架持有并传入）');
  contains(mainTabs, '@StorageLink(APP_ICON_STORAGE_KEY) appIconId: string',
    '主框架订阅选中图标 ID');
  contains(splash, 'getAppIconById(this.iconId).res', '闪屏显示选中图标资源');
  contains(splash, 'ProgressType.Ring', '闪屏画环动画');
  contains(splash, 'this.colors.primary', '闪屏配色走 MD3 token');
  contains(mainTabs, 'SplashOverlay({', '主框架挂载启动闪屏');
  contains(mainTabs, 'iconId: this.appIconId', '闪屏传入选中图标');
  contains(mainTabs, '.zIndex(3000)', '闪屏位于主框架最高层级');
  contains(mainTabs, 'releaseLaunchNotices();', '闪屏结束放行版本首弹');
  contains(launchNotice, 'export function releaseLaunchNotices(): void',
    '版本首弹等待闪屏结束，不互相遮挡');

  console.log(`\n通过 ${pass}，失败 ${fail}`);
  if (fail > 0) { process.exitCode = 1; }
}

main();
