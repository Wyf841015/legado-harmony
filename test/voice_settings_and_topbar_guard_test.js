/*
 * 本轮 5 项需求的定向守卫：
 *   1. 朗读设置归口（阅读页 / 朗读播放页 / 语音设置页统一入口）
 *   2. 语音设置升级为设置一级菜单，位于「阅读设置」与「书签」之间
 *   3. @Builder 芯片选中态不得由按值传入的形参驱动（请求方法按钮点不动的根因）及同类页面
 *   4. 沉浸页 onPageHide 复位系统条，避免跳子页时顶部栏压盖正文
 *
 * 只跑本文件：node test/voice_settings_and_topbar_guard_test.js
 */
'use strict';
const fs = require('fs');
const path = require('path');
const U = require('./rule_test_util');
const { ok, report } = U;

const ETS = path.join(U.ROOT, 'entry/src/main/ets');
const read = (rel) => fs.readFileSync(path.join(ETS, rel), 'utf8').replace(/\r\n/g, '\n');
const pagesDir = path.join(ETS, 'pages');
const allPages = fs.readdirSync(pagesDir).filter((n) => n.endsWith('.ets'));

console.log('\n[1] 朗读设置归口到语音设置页');
const reader = read('pages/ReaderPage.ets');
const readAloud = read('pages/ReadAloudPage.ets');
const voice = read('pages/VoiceSettingsPage.ets');
ok(/private openAloudSettings\(\): void \{\s*router\.pushUrl\(\{ url: 'pages\/VoiceSettingsPage' \}\)/.test(reader),
  'ReaderPage 朗读设置入口指向 VoiceSettingsPage');
ok(/private openEngineSettings\(\): void \{\s*router\.pushUrl\(\{ url: 'pages\/VoiceSettingsPage' \}\)/.test(readAloud),
  'ReadAloudPage 引擎设置入口指向 VoiceSettingsPage');
ok(!/router\.pushUrl\(\{ url: 'pages\/TtsEnginePage' \}\)[\s\S]{0,120}朗读/.test(reader),
  'ReaderPage 不再各自直跳 TtsEnginePage');
ok(voice.includes('showMoreMenu') && voice.includes("'pages/TtsEnginePage'")
  && voice.includes("'pages/CloudTtsEnginesPage'") && voice.includes("'pages/TtsCachePage'"),
  'VoiceSettingsPage 统一承载到朗读引擎页 / 云引擎 / 缓存的跳转（顶栏更多菜单）');
ok(voice.includes("router.pushUrl({ url: 'pages/CastCapsuleStylePage' })")
  && voice.includes("router.pushUrl({ url: 'pages/MultiRoleRecognitionPage' })"),
  '多角色相关设置集中在语音设置页');
ok((voice.match(/Divider\(\)\.color\(Md3ColorScheme\.withAlpha\(this\.colors\.onSurface, 0\.08\)\)/g) || []).length === 1,
  'limitsCard 连续两条重复 Divider 已清理');

console.log('\n[2] 语音设置升级为设置一级菜单');
const my = read('pages/MyPage.ets');
const more = read('pages/MorePage.ets');
const searchIdx = read('settings/SettingsSearchIndex.ets');
const iRead = my.indexOf("this.mk('阅读设置'");
const iVoice = my.indexOf("this.mk('语音设置'");
const iBookmark = my.indexOf("this.mk('书签'");
ok(iRead > 0 && iVoice > iRead && iBookmark > iVoice,
  'MyPage 一级菜单顺序：阅读设置 → 语音设置 → 书签');
ok(my.slice(iVoice, iVoice + 160).includes('pages/VoiceSettingsPage'),
  '一级菜单语音设置指向 VoiceSettingsPage');
ok(!more.includes('pages/VoiceSettingsPage'),
  'MorePage 不再重复保留语音设置入口');
ok(searchIdx.includes("new SearchEntry('语音设置', '其它'")
  && searchIdx.includes('pages/VoiceSettingsPage'),
  '设置搜索索引分组与一级菜单「其它」一致');

console.log('\n[3] @Builder 芯片选中态必须读 @State，不得由形参按值冻结');
const tts = read('pages/TtsEnginePage.ets');
const hl = read('pages/HighlightGroupRulePage.ets');
const ttsBuilder = tts.slice(tts.indexOf('@Builder\n  chipRow('));
ok(ttsBuilder.includes('this.isChipSelected(which, index)'),
  'TtsEnginePage.chipRow 在 builder 内直接读 @State 判定选中态');
ok(!/chipRow\([^)]*\[this\.draft\w+Index\]/.test(tts),
  'TtsEnginePage 不再传入 [this.draft*Index] 数组形参');
ok(tts.includes('CHIP_METHOD') && tts.includes('CHIP_FORMAT') && tts.includes('CHIP_PROVIDER'),
  '请求方法 / 响应格式 / 云厂商三类芯片全部改为 which 分派');
ok(tts.includes('HMOS_TOUCH_TARGET_MIN') || tts.includes('clickEffect('),
  'TtsEnginePage 芯片补按压反馈与可点热区');
ok(hl.includes('private chipCurrent(which: number): number')
  && hl.includes('private colorCurrent(which: number): number'),
  'HighlightGroupRulePage 同类 chipRow / colorRow 同样改为 @State 判定');
ok(!/this\.(chipRow|colorRow)\([^)]*\(.*\): void =>/.test(hl),
  'HighlightGroupRulePage 不再向 @Builder 传函数回调');

console.log('\n[4] 沉浸页 onPageHide 复位系统条，防止子页顶栏压盖正文');
const immersive = read('theme/WindowImmersive.ets');
ok(!/setWindowLayoutFullScreen\(true\)\s*\.then/.test(immersive)
  && !/setWindowSystemBarEnable\(shownBars\)\s*\.then/.test(immersive),
  'WindowImmersive.apply 两条窗口调用独立发出，避免链式拒绝导致半沉浸');
const immersivePages = [
  ['pages/ReaderPage.ets', 'applyWindowImmersive(false)'],
  ['pages/MangaReaderPage.ets', 'applyWindowImmersive(false)'],
  ['pages/AudioPlayPage.ets', 'WindowImmersive.apply(getContext(this) as common.Context, false)'],
  ['pages/ReadAloudPage.ets', 'WindowImmersive.apply(getContext(this) as common.Context, false)'],
];
for (const [file, restore] of immersivePages) {
  const src = read(file);
  const hide = src.indexOf('onPageHide(): void {');
  ok(hide > 0, `${file} 声明 onPageHide`);
  if (hide > 0) {
    const body = src.slice(hide, hide + 420);
    ok(body.includes(restore), `${file} onPageHide 中恢复系统条`);
  }
  ok(!/setWindowLayoutFullScreen\(true\)\s*\.then/.test(src),
    `${file} 沉浸进入不依赖链式 .then`);
}
const otherImmersive = allPages.filter((n) =>
  n !== 'ReaderPage.ets' && n !== 'MangaReaderPage.ets'
  && n !== 'AudioPlayPage.ets' && n !== 'ReadAloudPage.ets'
  && read('pages/' + n).includes('setWindowLayoutFullScreen('));
ok(otherImmersive.length === 0,
  '不存在遗漏的自行操作沉浸窗口页面：' + JSON.stringify(otherImmersive));

console.log('\n[5] 书架 HDS 标题栏含 bottomBuilder 分类条的顶部避让');
const shelf = read('pages/BookshelfPage.ets');
ok(/const TITLE_BAR_EXTRA_RESERVE: number = \d+;/.test(shelf),
  '书架定义分类条额外占位常量');
ok((shelf.match(/top: USE_HDS_TOP_BAR \? HMOS_TITLE_BAR_HEIGHT \+ TAB_HEIGHT \+ TITLE_BAR_EXTRA_RESERVE : 0/g) || []).length === 2,
  '网格与列表主体均按 HDS 标题栏 + 分类条实际高度避让');

report();
