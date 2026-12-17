/**
 * SettingsViewModel 断言测试 —— 用 ohos-typescript 把 .ets 转成 CommonJS 后真的跑一遍
 *
 * 运行：
 *   node test/settings_viewmodel_test.js
 *
 * 为什么这样测（见 docs/UI-layer-verification-limits.md）：
 *   `.compiler` 会清空 build() / @Builder 体，UI 树零类型检查；但 ViewModel 是普通 class，
 *   既能被 .compiler 真检查，也能像这样转译后在 Node 里跑断言。
 *
 * 依赖处理：
 *   · viewmodel/SettingsViewModel、theme/ReaderTheme、theme/ColorScheme、theme/ThemeTokens、
 *     utils/CjkConvert、core/ReadConfig、core/BookChapter 全部用**真实源码**转译
 *     （clamp 边界、繁简表、配色表都是真的，不许用假数据掩盖）；
 *   · 只有 UI 框架全局（AppStorage / @Observed 装饰器）用最小 stub 顶：
 *     AppStorage 是可观测的 Map，正好用来断言「主题写进 appColorScheme」这条要求。
 */
'use strict';
const __ROOT = require("path").join(__dirname, "..");


const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';

/* ═══════════ 1. 迷你模块加载器（.ets → CommonJS） ═══════════ */

const cache = new Map();

function transpile(file) {
  const src = fs.readFileSync(file, 'utf8');
  return ts.transpileModule(src, {
    compilerOptions: {
      target: ts.ScriptTarget.ES2020,
      module: ts.ModuleKind.CommonJS,
      experimentalDecorators: true,
    },
  }).outputText;
}

/** 把相对 spec 解析成 .ets 绝对路径 */
function resolveEts(fromFile, spec) {
  if (!spec.startsWith('.')) {
    return null;
  }
  const abs = path.resolve(path.dirname(fromFile), spec);
  return abs.endsWith('.ets') ? abs : abs + '.ets';
}

const STUBS = {};

function loadEts(file) {
  if (cache.has(file)) {
    return cache.get(file).exports;
  }
  const mod = { exports: {} };
  cache.set(file, mod);
  const code = transpile(file);
  const fn = new Function('exports', 'module', 'require', code);
  const req = (spec) => {
    const target = resolveEts(file, spec);
    if (target === null) {
      // 系统库/native 模块（@kit.*、libentry.so）在 Node 里加载不到：
      // 给空对象，让被测模块能加载（用到具体 API 时由它自己的 try/catch 兜住）
      try {
        return require(spec);
      } catch (e) {
        return {};
      }
    }
    if (STUBS[target] !== undefined) {
      return STUBS[target];
    }
    if (!fs.existsSync(target)) {
      throw new Error('找不到模块: ' + spec + ' (from ' + file + ')');
    }
    return loadEts(target);
  };
  fn(mod.exports, mod, req);
  return mod.exports;
}

/* ═══════════ 2. UI 框架全局的 stub ═══════════ */

/** @Observed 在真机是 ArkUI 的装饰器，Node 里直通即可 */
globalThis.Observed = (target) => target;

/** AppStorage：用 Map 落地，顺便断言主题发布真的写进去了 */
const storage = new Map();
globalThis.AppStorage = {
  setOrCreate: (key, value) => {
    storage.set(key, value);
    return true;
  },
  set: (key, value) => {
    storage.set(key, value);
    return true;
  },
  get: (key) => storage.get(key),
  has: (key) => storage.has(key),
  delete: (key) => storage.delete(key),
};

/* ═══════════ 3. 载入被测模块（真源码） ═══════════ */

const VM = loadEts(path.join(ETS, 'viewmodel/SettingsViewModel.ets'));
const ReaderTheme = loadEts(path.join(ETS, 'theme/ReaderTheme.ets'));
const ColorScheme = loadEts(path.join(ETS, 'theme/ColorScheme.ets'));
const ThemeTokens = loadEts(path.join(ETS, 'theme/ThemeTokens.ets'));
const ReadConfigMod = loadEts(path.join(ETS, 'core/ReadConfig.ets'));
const BookChapter = loadEts(path.join(ETS, 'core/BookChapter.ets'));
const Cjk = loadEts(path.join(ETS, 'utils/CjkConvert.ets'));

/* ═══════════ 4. 断言小工具 ═══════════ */

let passed = 0;
let failed = 0;
const failures = [];

function check(group, name, actual, expected) {
  const ok = Object.is(actual, expected);
  if (ok) {
    passed += 1;
  } else {
    failed += 1;
    failures.push(`[${group}] ${name}\n      期望: ${JSON.stringify(expected)}\n      实际: ${JSON.stringify(actual)}`);
  }
}

function ok(group, name, cond) {
  if (cond) {
    passed += 1;
  } else {
    failed += 1;
    failures.push(`[${group}] ${name}\n      期望为真，实际为假`);
  }
}

function near(group, name, actual, expected, delta) {
  const okv = Math.abs(actual - expected) <= delta;
  if (okv) {
    passed += 1;
  } else {
    failed += 1;
    failures.push(`[${group}] ${name}\n      期望: ${expected} ±${delta}\n      实际: ${actual}`);
  }
}

/** 新建一个干净 VM（独立 store / 记录发布的内存 publisher） */
function makeVm(withPublisher) {
  const store = new VM.MemorySettingsStore();
  const publisher = new VM.MemoryThemePublisher();
  const vm = withPublisher === true
    ? new VM.SettingsViewModel(store, publisher)
    : new VM.SettingsViewModel(store, publisher);
  return { vm, store, publisher };
}

/* ═══════════ 5. 断言 ═══════════ */

/* ── 5.1 常量与默认值 ── */
{
  const G = '默认值';
  check(G, 'STORE_KEY', VM.SETTINGS_STORE_KEY, 'readingSettings');
  check(G, 'APP_COLOR_SCHEME_KEY', VM.APP_COLOR_SCHEME_KEY, 'appColorScheme');
  check(G, 'APP_COLOR_SCHEME_NAME_KEY', VM.APP_COLOR_SCHEME_NAME_KEY, 'appColorSchemeName');
  check(G, 'APP_DARK_MODE_KEY', VM.APP_DARK_MODE_KEY, 'appDarkMode');

  const d = new VM.AppSettings();
  check(G, 'fontSize', d.fontSize, ReaderTheme.READER_FONT_SIZE_DEFAULT);
  check(G, 'lineSpacing', d.lineSpacing, ReaderTheme.READER_LINE_SPACING_DEFAULT);
  check(G, 'paragraphSpacing', d.paragraphSpacing, ReaderTheme.READER_PARAGRAPH_SPACING_DEFAULT);
  check(G, 'letterSpacing', d.letterSpacing, 0);
  check(G, 'pagePadding', d.pagePadding, ReaderTheme.READER_PAGE_PADDING_DEFAULT);
  check(G, 'firstLineIndent', d.firstLineIndent, 2);
  check(G, 'fontId', d.fontId, 'system');
  check(G, 'colorSchemeName', d.colorSchemeName, 'HMOS');
  check(G, 'darkMode', d.darkMode, VM.DarkModeSetting.FOLLOW_SYSTEM);
  check(G, 'readerThemeMode', d.readerThemeMode, ReaderTheme.ReaderThemeMode.FOLLOW_APP);
  check(G, 'pageFlipMode', d.pageFlipMode, VM.PageFlipMode.COVER);
  check(G, 'chineseConvert', d.chineseConvert, BookChapter.CHINESE_CONVERT_NONE);
  check(G, 'useCustomBackground', d.useCustomBackground, false);
  check(G, 'backgroundImageUri', d.backgroundImageUri, '');

  check(G, 'DARK_MODE_LABELS 条数', VM.DARK_MODE_LABELS.length, 3);
  check(G, 'PAGE_FLIP_LABELS 条数', VM.PAGE_FLIP_LABELS.length, 9);
  check(G, 'CHINESE_CONVERT_LABELS 条数', VM.SETTINGS_CHINESE_CONVERT_LABELS.length, 3);
  check(G, 'BACKGROUND_LABELS 条数', VM.SETTINGS_BACKGROUND_LABELS.length, 6);
  check(G, 'FONT_CHOICES 条数', VM.SETTINGS_FONT_CHOICES.length, 4);
  check(G, '翻页文案首项', VM.PAGE_FLIP_LABELS[0], '覆盖');
  check(G, '深色文案首项', VM.DARK_MODE_LABELS[0], '跟随系统');
  check(G, '繁简文案', VM.SETTINGS_CHINESE_CONVERT_LABELS.join('|'), '不转换|繁转简|简转繁');

  // VM 初始字段 === 快照默认值
  const { vm } = makeVm();
  const snap = vm.snapshot();
  check(G, 'VM.fontSize', vm.fontSize, d.fontSize);
  check(G, 'VM.lineSpacing', vm.lineSpacing, d.lineSpacing);
  check(G, 'VM.pageFlipMode', vm.pageFlipMode, d.pageFlipMode);
  check(G, 'VM.snapshot.fontSize', snap.fontSize, d.fontSize);
  check(G, 'VM.loaded 初始', vm.loaded, false);
  check(G, 'VM.dirty 初始', vm.dirty, false);
  check(G, 'saveStateText 未加载', vm.saveStateText(), '未加载');
}

/* ── 5.2 字号 clamp ── */
{
  const G = 'clamp:字号';
  const { vm } = makeVm();
  vm.setFontSize(5);
  check(G, '下限', vm.fontSize, ReaderTheme.READER_FONT_SIZE_MIN);
  vm.setFontSize(999);
  check(G, '上限', vm.fontSize, ReaderTheme.READER_FONT_SIZE_MAX);
  vm.setFontSize(20.4);
  check(G, '取整', vm.fontSize, 20);
  vm.setFontSize(20.6);
  check(G, '四舍五入', vm.fontSize, 21);
  vm.setFontSize(Number.NaN);
  check(G, 'NaN → 下限', vm.fontSize, ReaderTheme.READER_FONT_SIZE_MIN);
  vm.setFontSize(30);
  vm.stepFontSize(1);
  check(G, '步进 +1', vm.fontSize, 32);
  vm.stepFontSize(-1);
  check(G, '步进 -1', vm.fontSize, 30);
  vm.stepFontSize(0);
  check(G, '步进 0 不动', vm.fontSize, 30);
  vm.setFontSize(40);
  vm.stepFontSize(1);
  check(G, '上限处步进不越界', vm.fontSize, 40);
  vm.setFontSize(12);
  vm.stepFontSize(-1);
  check(G, '下限处步进不越界', vm.fontSize, 12);
  check(G, '字号文案', vm.fontSizeText(), '12 fp');
  // AppSettings.normalize 同口径
  const s = new VM.AppSettings();
  s.fontSize = 100;
  s.normalize();
  check(G, 'normalize 上限', s.fontSize, ReaderTheme.READER_FONT_SIZE_MAX);
  s.fontSize = -7;
  s.normalize();
  check(G, 'normalize 下限', s.fontSize, ReaderTheme.READER_FONT_SIZE_MIN);
}

/* ── 5.3 行距 / 段距 / 字间距 / 页边距 / 缩进 clamp ── */
{
  const G = 'clamp:其它';
  const { vm } = makeVm();
  vm.setLineSpacing(0.2);
  check(G, '行距下限', vm.lineSpacing, ReaderTheme.READER_LINE_SPACING_MIN);
  vm.setLineSpacing(9);
  check(G, '行距上限', vm.lineSpacing, ReaderTheme.READER_LINE_SPACING_MAX);
  vm.setLineSpacing(1.567);
  check(G, '行距 1 位小数', vm.lineSpacing, 1.6);
  check(G, '行距文案', vm.lineSpacingText(), '1.6 倍');

  vm.setParagraphSpacing(-5);
  check(G, '段距下限', vm.paragraphSpacing, ReaderTheme.READER_PARAGRAPH_SPACING_MIN);
  vm.setParagraphSpacing(999);
  check(G, '段距上限', vm.paragraphSpacing, ReaderTheme.READER_PARAGRAPH_SPACING_MAX);
  vm.setParagraphSpacing(7.6);
  check(G, '段距取整', vm.paragraphSpacing, 8);
  check(G, '段距文案', vm.paragraphSpacingText(), '8 vp');

  vm.setLetterSpacing(-99);
  check(G, '字间距下限', vm.letterSpacing, VM.SETTINGS_LETTER_SPACING_MIN);
  vm.setLetterSpacing(99);
  check(G, '字间距上限', vm.letterSpacing, VM.SETTINGS_LETTER_SPACING_MAX);
  vm.setLetterSpacing(1.25);
  check(G, '字间距 1 位小数', vm.letterSpacing, 1.3);
  check(G, '字间距文案', vm.letterSpacingText(), '1.3 fp');
  vm.setLetterSpacing(Number.NaN);
  check(G, '字间距 NaN → 下限', vm.letterSpacing, VM.SETTINGS_LETTER_SPACING_MIN);

  vm.setPagePadding(0);
  check(G, '页边距下限', vm.pagePadding, ReaderTheme.READER_PAGE_PADDING_MIN);
  vm.setPagePadding(999);
  check(G, '页边距上限', vm.pagePadding, ReaderTheme.READER_PAGE_PADDING_MAX);
  vm.setPagePadding(20);
  check(G, '页边距文案', vm.pagePaddingText(), '20 vp');

  vm.setFirstLineIndent(-3);
  check(G, '缩进下限', vm.firstLineIndent, VM.SETTINGS_FIRST_LINE_INDENT_MIN);
  vm.setFirstLineIndent(99);
  check(G, '缩进上限', vm.firstLineIndent, VM.SETTINGS_FIRST_LINE_INDENT_MAX);
  vm.setFirstLineIndent(2.6);
  check(G, '缩进取整', vm.firstLineIndent, 3);
  check(G, '缩进文案', vm.firstLineIndentText(), '缩进 3 字');

  // 归一函数单独对拍
  check(G, 'normalizeLetterSpacing', VM.normalizeLetterSpacing(-50), VM.SETTINGS_LETTER_SPACING_MIN);
  check(G, 'normalizeFirstLineIndent', VM.normalizeFirstLineIndent(9), VM.SETTINGS_FIRST_LINE_INDENT_MAX);
  check(G, 'clampNumber NaN', VM.clampNumber(Number.NaN, 3, 9), 3);
  check(G, 'clampNumber 上界', VM.clampNumber(100, 3, 9), 9);
  check(G, 'roundTo', VM.roundTo(1.23456, 2), 1.23);
}

/* ── 5.4 持久化往返 ── */
{
  const G = '持久化';
  const store = new VM.MemorySettingsStore();
  const publisher = new VM.MemoryThemePublisher();
  const vm1 = new VM.SettingsViewModel(store, publisher);
  vm1.load();
  ok(G, '空 store 载入后 loaded', vm1.loaded === true);
  check(G, '空 store 载入为默认字号', vm1.fontSize, ReaderTheme.READER_FONT_SIZE_DEFAULT);

  vm1.setFontSize(28);
  vm1.setLineSpacing(1.9);
  vm1.setParagraphSpacing(14);
  vm1.setLetterSpacing(1.5);
  vm1.setPagePadding(36);
  vm1.setFirstLineIndent(1);
  vm1.setFontId('serif');
  vm1.setColorScheme('Sora');
  vm1.setDarkMode(VM.DarkModeSetting.DARK);
  vm1.setReaderThemeMode(ReaderTheme.ReaderThemeMode.PARCHMENT);
  vm1.setPageFlipMode(VM.PageFlipMode.SCROLL);
  vm1.setChineseConvert(BookChapter.CHINESE_CONVERT_T2S);
  vm1.pickCustomBackground(0xFF102030);
  vm1.setBackgroundImage('file:///data/a/bg.png');
  check(G, 'setter 后 dirty', vm1.dirty, true);
  check(G, 'setter 后 saveStateText', vm1.saveStateText(), '有未保存的改动');

  vm1.save();
  check(G, 'save 后 dirty', vm1.dirty, false);
  check(G, 'save 后 saveStateText', vm1.saveStateText(), '已保存');
  ok(G, 'store 里有存档', store.has(VM.SETTINGS_STORE_KEY));

  const vm2 = new VM.SettingsViewModel(store, new VM.MemoryThemePublisher());
  vm2.load();
  check(G, '往返 fontSize', vm2.fontSize, 28);
  check(G, '往返 lineSpacing', vm2.lineSpacing, 1.9);
  check(G, '往返 paragraphSpacing', vm2.paragraphSpacing, 14);
  check(G, '往返 letterSpacing', vm2.letterSpacing, 1.5);
  check(G, '往返 pagePadding', vm2.pagePadding, 36);
  check(G, '往返 firstLineIndent', vm2.firstLineIndent, 1);
  check(G, '往返 fontId', vm2.fontId, 'serif');
  check(G, '往返 colorSchemeName', vm2.colorSchemeName, 'Sora');
  check(G, '往返 darkMode', vm2.darkMode, VM.DarkModeSetting.DARK);
  check(G, '往返 readerThemeMode', vm2.readerThemeMode, ReaderTheme.ReaderThemeMode.PARCHMENT);
  check(G, '往返 pageFlipMode', vm2.pageFlipMode, VM.PageFlipMode.SCROLL);
  check(G, '往返 chineseConvert', vm2.chineseConvert, BookChapter.CHINESE_CONVERT_T2S);
  check(G, '往返 useCustomBackground', vm2.useCustomBackground, true);
  check(G, '往返 customBackgroundColor', vm2.customBackgroundColor, 0xFF102030);
  check(G, '往返 backgroundImageUri', vm2.backgroundImageUri, 'file:///data/a/bg.png');
  check(G, '往返 recents[0]', vm2.recentBackgroundColors[0], 0xFF102030);
  check(G, '往返 loaded', vm2.loaded, true);

  // saveIfDirty：干净时不该再写一次
  let writes = 0;
  const counting = {
    readString: () => '',
    writeString: () => {
      writes += 1;
    },
  };
  const vm3 = new VM.SettingsViewModel(counting, new VM.MemoryThemePublisher());
  vm3.load();
  vm3.saveIfDirty();
  check(G, 'saveIfDirty 干净时不写', writes, 0);
  vm3.setFontSize(24);
  vm3.saveIfDirty();
  check(G, 'saveIfDirty 脏时写一次', writes, 1);

  // 恢复默认
  vm2.resetToDefaults();
  check(G, 'reset 字号', vm2.fontSize, ReaderTheme.READER_FONT_SIZE_DEFAULT);
  check(G, 'reset 配色', vm2.colorSchemeName, 'HMOS');
  check(G, 'reset 翻页', vm2.pageFlipMode, VM.PageFlipMode.COVER);
  check(G, 'reset 繁简', vm2.chineseConvert, BookChapter.CHINESE_CONVERT_NONE);
  check(G, 'reset 后 dirty', vm2.dirty, false);
  const vm4 = new VM.SettingsViewModel(store, new VM.MemoryThemePublisher());
  vm4.load();
  check(G, 'reset 已落盘', vm4.fontSize, ReaderTheme.READER_FONT_SIZE_DEFAULT);

  // 脏 JSON / 半截 JSON / 越界值
  const fromGarbage = VM.AppSettings.fromJson('{ not json');
  check(G, '脏 JSON → 默认', fromGarbage.fontSize, ReaderTheme.READER_FONT_SIZE_DEFAULT);
  const partial = VM.AppSettings.fromJson('{"fontSize":30}');
  check(G, '半截 JSON 保留给定值', partial.fontSize, 30);
  check(G, '半截 JSON 其余默认', partial.lineSpacing, ReaderTheme.READER_LINE_SPACING_DEFAULT);
  const vm5 = new VM.SettingsViewModel(new VM.MemorySettingsStore(), new VM.MemoryThemePublisher());
  vm5.loadFromText('{"fontSize":999,"lineSpacing":-1,"pageFlipMode":99,"colorSchemeName":"不存在"}');
  check(G, '载入越界字号被夹', vm5.fontSize, ReaderTheme.READER_FONT_SIZE_MAX);
  check(G, '载入越界行距被夹', vm5.lineSpacing, ReaderTheme.READER_LINE_SPACING_MIN);
  check(G, '载入越界翻页回落', vm5.pageFlipMode, VM.PageFlipMode.COVER);
  check(G, '载入未分配色回落 HMOS', vm5.colorSchemeName, 'HMOS');
  const jsonRound = VM.AppSettings.fromJson(partial.toJson());
  check(G, 'JSON 往返 fontSize', jsonRound.fontSize, 30);
  ok(G, 'toJson 可解析', typeof JSON.parse(jsonRound.toJson()) === 'object');
}

/* ── 5.5 繁简转换 ── */
{
  const G = '繁简';
  const { vm } = makeVm();
  check(G, '默认档位', vm.chineseConvertIndex(), 0);
  check(G, '默认文案', vm.chineseConvertLabel(), '不转换');
  check(G, '常量 NONE', BookChapter.CHINESE_CONVERT_NONE, 0);
  check(G, '常量 T2S', BookChapter.CHINESE_CONVERT_T2S, 1);
  check(G, '常量 S2T', BookChapter.CHINESE_CONVERT_S2T, 2);

  // 繁 → 简
  vm.setChineseConvertAt(1);
  check(G, 'T2S 下标', vm.chineseConvertIndex(), 1);
  check(G, 'T2S 文案', vm.chineseConvertLabel(), '繁转简');
  check(G, 'T2S 转换', vm.convertText('這時候'), '这时候');
  // 简 → 繁
  vm.setChineseConvertAt(2);
  check(G, 'S2T 下标', vm.chineseConvertIndex(), 2);
  check(G, 'S2T 文案', vm.chineseConvertLabel(), '简转繁');
  check(G, 'S2T 转换', vm.convertText('这时候'), '這時候');
  // 不转换
  vm.setChineseConvert(0);
  check(G, '不转换原样', vm.convertText('這時候'), '這時候');
  check(G, '空串安全', vm.convertText(''), '');
  // 越界档位
  vm.setChineseConvert(9);
  check(G, '越界档位回落', vm.chineseConvert, BookChapter.CHINESE_CONVERT_NONE);
  check(G, 'normalizeChineseConvert', VM.normalizeChineseConvert(7), 0);

  // 预览文本跟着繁简走
  const { vm: pv } = makeVm();
  const plain = pv.previewPlainText();
  const noneText = pv.convertText(plain);
  check(G, '预览原文未变', noneText, plain);
  pv.setChineseConvertAt(2);
  const traditional = pv.convertText(plain);
  ok(G, 'S2T 后含「燈」', traditional.indexOf('燈') >= 0);
  ok(G, 'S2T 后含「這」', traditional.indexOf('這') >= 0);
  ok(G, 'S2T 后含「書」', traditional.indexOf('書') >= 0);
  const back = Cjk.chineseToSimplified(traditional);
  check(G, '繁简往返回到原文', back, plain);
  check(G, '预览标题跟随繁简', pv.previewTitle(), Cjk.chineseToTraditional(VM.SETTINGS_PREVIEW_TITLE));

  // 段落缩进
  const paras = pv.previewParagraphs();
  check(G, '预览段落数', paras.length, VM.SETTINGS_PREVIEW_PARAGRAPHS.length);
  ok(G, '段首缩进 2 个全角空格', paras[0].startsWith('\u3000\u3000'));
  pv.setFirstLineIndent(0);
  ok(G, '缩进 0 时无前缀', !pv.previewParagraphs()[0].startsWith('\u3000'));
  // 逐段取值的接口（页面用固定下标，不走 ForEach）
  check(G, '预览段落数接口', pv.previewParagraphCount(), VM.SETTINGS_PREVIEW_PARAGRAPHS.length);
  check(G, '按下标取第 0 段', pv.previewParagraphAt(0), pv.previewParagraphs()[0]);
  check(G, '按下标取第 1 段', pv.previewParagraphAt(1), pv.previewParagraphs()[1]);
  check(G, '下标越界返回空串', pv.previewParagraphAt(99), '');
  check(G, '负下标返回空串', pv.previewParagraphAt(-1), '');
  check(G, '缩进前缀长度', pv.indentPrefix().length, 0);
  pv.setFirstLineIndent(3);
  check(G, '缩进前缀长度 3', pv.indentPrefix().length, 3);
}

/* ── 5.6 主题：10 套预设 + 深浅色 + AppStorage ── */
{
  const G = '主题';
  const { vm, publisher } = makeVm();
  check(G, '预设名条数', vm.colorSchemeNames().length, 11);
  check(G, '预设展示名条数', vm.colorSchemeLabels().length, 11);
  check(G, '预设计数', vm.presetCount(), 11);
  check(G, '首套预设名', vm.presetNameAt(0), 'HMOS');
  check(G, '末套预设名', vm.presetNameAt(10), 'Transparent');
  check(G, '首套色块主色', vm.presetSwatchColor(0), ColorScheme.HmosColorScheme.light.primary);
  check(G, '默认配色下标', vm.colorSchemeIndex(), 0); // HMOS 是第 1 个
  ok(G, '默认命中预设', vm.isCurrentSchemeAt(0));
  ok(G, '默认展示名含鸿蒙7', vm.colorSchemeDisplayName().indexOf('鸿蒙7') >= 0);

  // 大小写不敏感 + 未知名回落
  vm.setColorScheme('sora');
  check(G, '大小写不敏感', vm.colorSchemeName, 'Sora');
  check(G, 'publisher 收到名', publisher.lastName, 'Sora');
  vm.setColorScheme('不存在的配色');
  check(G, '未知名回落 HMOS', vm.colorSchemeName, 'HMOS');
  vm.setColorScheme('Transparent');
  check(G, '透明预设可选', vm.colorSchemeName, 'Transparent');
  check(G, 'Transparent resolve(forceOpaque)', ColorScheme.ColorSchemes.resolveName('Transparent', true), 'HMOS');
  vm.setColorSchemeAt(4);
  check(G, '按下标选配色', vm.colorSchemeName, 'GR');

  // 深浅色
  vm.setDarkModeAt(VM.DarkModeSetting.DARK);
  check(G, '强制深色 isDark', vm.isDark(), true);
  check(G, '强制深色文案', vm.darkModeLabel(), '强制深色');
  vm.setDarkModeAt(VM.DarkModeSetting.LIGHT);
  check(G, '强制浅色 isDark', vm.isDark(), false);
  vm.setDarkModeAt(VM.DarkModeSetting.FOLLOW_SYSTEM);
  check(G, '跟随系统默认浅色', vm.isDark(), false);
  vm.setSystemDark(true);
  check(G, '跟随系统 → 深色', vm.isDark(), true);
  check(G, '跟随系统文案含深色', vm.darkModeDetailText(), '跟随系统 · 当前深色');
  vm.setSystemDark(false);
  check(G, '跟随系统 → 浅色', vm.isDark(), false);
  check(G, '深浅下标', vm.darkModeIndex(), VM.DarkModeSetting.FOLLOW_SYSTEM);
  check(G, 'normalizeDarkMode 越界', VM.normalizeDarkMode(7), VM.DarkModeSetting.FOLLOW_SYSTEM);

  // 色板解析与 publisher
  vm.setColorScheme('Sora');
  vm.setDarkMode(VM.DarkModeSetting.DARK);
  const scheme = vm.currentScheme();
  check(G, 'currentScheme 取暗色', scheme.surface, ColorScheme.SoraColorScheme.dark.surface);
  check(G, 'publisher 深色标记', publisher.lastDark, true);
  check(G, 'publisher 色板一致', publisher.lastScheme.surface, scheme.surface);
  ok(G, 'publish 次数 > 0', publisher.publishCount > 0);

  // applyTheme 幂等：同一套「配色名 + 深浅 + 档位」重复广播 = 全应用白重绘一轮。
  // 主题页点色块时 setColorSchemeAt 与 save() 各调一次 applyTheme，这条路径原来必然重绘两遍。
  const publishBefore = publisher.publishCount;
  vm.applyTheme();
  check(G, 'applyTheme 幂等：同主题重复调用不再 publish', publisher.publishCount, publishBefore);
  vm.applyTheme();
  check(G, 'applyTheme 幂等：连续两次仍不 publish', publisher.publishCount, publishBefore);
  vm.setColorScheme('Mujika');
  ok(G, '换配色名会 publish', publisher.publishCount > publishBefore);
  const publishAfterScheme = publisher.publishCount;
  vm.setDarkMode(VM.DarkModeSetting.LIGHT);
  ok(G, '换深浅会 publish', publisher.publishCount > publishAfterScheme);
  // 档位本身也进指纹：强制深色 → 跟随系统（系统当前浅色）解析结果相同，
  // 但窗口层要按新档位设色模式，所以仍应广播一次
  const publishAfterDark = publisher.publishCount;
  vm.setDarkMode(VM.DarkModeSetting.FOLLOW_SYSTEM);
  ok(G, '档位变化也进指纹', publisher.publishCount > publishAfterDark);

  // 默认 publisher 真的写 AppStorage（全局生效）
  storage.clear();
  const store = new VM.MemorySettingsStore();
  const appVm = new VM.SettingsViewModel(store); // 不传 publisher → AppStorageThemePublisher
  appVm.setColorScheme('Lemon');
  appVm.setDarkMode(VM.DarkModeSetting.DARK);
  const written = storage.get(VM.APP_COLOR_SCHEME_KEY);
  const expected = ColorScheme.ColorSchemes.resolve(true, 'Lemon', false, false);
  ok(G, 'AppStorage 写入色板对象', written !== undefined && written !== null);
  check(G, 'AppStorage 色板 surface', written.surface, expected.surface);
  check(G, 'AppStorage 色板 onSurface', written.onSurface, expected.onSurface);
  check(G, 'AppStorage 配色名', storage.get(VM.APP_COLOR_SCHEME_NAME_KEY), 'Lemon');
  check(G, 'AppStorage 深浅标记', storage.get(VM.APP_DARK_MODE_KEY), true);
  appVm.setSystemDark(true);
  appVm.setDarkMode(VM.DarkModeSetting.FOLLOW_SYSTEM);
  check(G, 'AppStorage 跟随系统后仍为深色', storage.get(VM.APP_DARK_MODE_KEY), true);

  // 配色 ColorPicker 的展示色板：10 个色块必须两两不同（否则选中态会串）
  const swatchPalette = vm.schemeSwatchPalette();
  check(G, '展示色板条数', swatchPalette.length, 11);
  let distinct = true;
  for (let i = 0; i < swatchPalette.length; i++) {
    for (let j = i + 1; j < swatchPalette.length; j++) {
      if (VM.sameColorIgnoringAlpha(swatchPalette[i], swatchPalette[j])) {
        distinct = false;
      }
    }
  }
  ok(G, '展示色板两两不同', distinct);
  check(G, 'Elink 与 Transparent 主色撞色（去重的必要性）',
    ColorScheme.ElinkColorScheme.light.primary, ColorScheme.TransparentColorScheme.light.primary);
  check(G, '去重后 Transparent 代表色非纯黑',
    VM.sameColorIgnoringAlpha(swatchPalette[10], 0xFF000000), false);
  check(G, '首套取主色', swatchPalette[0], ColorScheme.HmosColorScheme.light.primary);
  vm.setColorSchemeAt(9);
  check(G, '当前配色展示色', vm.currentSchemeSwatchColor(), swatchPalette[9]);
  check(G, '展示色与预设同序', vm.currentSchemeSwatchColor(),
    vm.schemeSwatchPalette()[vm.colorSchemeIndex()]);
}

/* ── 5.7 阅读背景色 ── */
{
  const G = '背景';
  const { vm } = makeVm();
  const palette = vm.backgroundPalette();
  check(G, '色板条数', palette.length, 6);
  check(G, '首项跟随主题', palette[0], vm.currentScheme().surface);
  check(G, '次项纸张', palette[1], ReaderTheme.ReaderTheme.PAPER.background);
  check(G, '护眼项', palette[3], ReaderTheme.ReaderTheme.EYE_CARE.background);
  check(G, '夜间项', palette[4], ReaderTheme.ReaderTheme.NIGHT.background);
  check(G, '深黑项', palette[5], ReaderTheme.ReaderTheme.PURE_BLACK.background);
  check(G, '反解预设下标', vm.backgroundPresetIndexOf(palette[2]), 2);
  check(G, '反解自定义返回 -1', vm.backgroundPresetIndexOf(0xFF123456), -1);

  vm.selectBackgroundAt(3);
  check(G, '选预设护眼 → 档位', vm.readerThemeMode, ReaderTheme.ReaderThemeMode.EYE_CARE);
  check(G, '选预设后关闭自定义', vm.useCustomBackground, false);
  check(G, '选预设后 hasCustomBackground', vm.hasCustomBackground(), false);
  check(G, '背景文案', vm.backgroundLabel(), '青苔');
  vm.selectBackgroundAt(0);
  check(G, '选跟随主题 → 档位', vm.readerThemeMode, ReaderTheme.ReaderThemeMode.FOLLOW_APP);
  check(G, 'normalizeReaderThemeMode 越界', VM.normalizeReaderThemeMode(99),
    ReaderTheme.ReaderThemeMode.FOLLOW_APP);

  // 自定义色（走 ColorPicker）
  vm.pickCustomBackground(0xFF102030);
  check(G, '自定义开启', vm.useCustomBackground, true);
  check(G, '自定义色值', vm.customBackgroundColor, 0xFF102030);
  check(G, '最近使用记一条', vm.recentBackgroundColors.length, 1);
  check(G, '最近使用首项', vm.recentBackgroundColors[0], 0xFF102030);
  ok(G, '背景文案含十六进制', vm.backgroundLabel().indexOf('#') > 0);
  // 透明色不算可选背景
  vm.pickCustomBackground(0x00123456);
  check(G, '透明色被忽略', vm.customBackgroundColor, 0xFF102030);
  // 去重 + 上限
  vm.pickCustomBackground(0xFF102030);
  check(G, '重复色不重复记', vm.recentBackgroundColors.length, 1);
  for (let i = 0; i < 12; i++) {
    vm.pickCustomBackground(0xFF000000 + i * 0x010101);
  }
  check(G, '最近使用封顶', vm.recentBackgroundColors.length, VM.SETTINGS_RECENT_BACKGROUND_MAX);
  // 清掉自定义
  vm.clearCustomBackground();
  check(G, '清自定义后关闭', vm.useCustomBackground, false);
  check(G, '清自定义后色值归零', vm.customBackgroundColor, 0);

  // 选预设档会覆盖自定义背景
  vm.pickCustomBackground(0xFF203040);
  vm.setReaderThemeMode(ReaderTheme.ReaderThemeMode.NIGHT);
  check(G, '选预设主题关自定义', vm.useCustomBackground, false);
  check(G, '选预设主题生效', vm.readerThemeMode, ReaderTheme.ReaderThemeMode.NIGHT);
  check(G, '主题文案', vm.readerThemeLabel(), '月黑');

  // 预览配色与对比度
  const dark = vm.previewPalette();
  check(G, '夜间底色', dark.background, ReaderTheme.ReaderTheme.NIGHT.background);
  check(G, '夜间 isDark', dark.isDark, true);
  vm.pickCustomBackground(0xFFFFFFFF);
  const lightPalette = vm.previewPalette();
  check(G, '自定义底色生效', lightPalette.background, 0xFFFFFFFF);
  ok(G, '浅底配深字', VM.colorLuminance(lightPalette.text) < 0.5);
  ok(G, '浅底标记为不深色', lightPalette.isDark === false);
  vm.pickCustomBackground(0xFF101010);
  const darkCustom = vm.previewPalette();
  ok(G, '深底配亮字', VM.colorLuminance(darkCustom.text) > 0.5);
  check(G, '深底标记为深色', darkCustom.isDark, true);
  ok(G, 'resolvedTextColor 与调色板一致', vm.resolvedTextColor() === darkCustom.text);
  ok(G, 'resolvedBackgroundColor 与调色板一致', vm.resolvedBackgroundColor() === darkCustom.background);

  // 背景图
  vm.setBackgroundImage('  file:///data/x/bg.png  ');
  check(G, '背景图去空格', vm.backgroundImageUri, 'file:///data/x/bg.png');
  check(G, '背景图标记', vm.hasBackgroundImage(), true);
  check(G, '背景图文案取文件名', vm.backgroundImageLabel(), 'bg.png');
  vm.clearBackgroundImage();
  check(G, '清背景图', vm.backgroundImageUri, '');
  check(G, '清背景图文案', vm.backgroundImageLabel(), '未设置');

  // normalize 对 alpha=0 的自定义色纠偏
  const s = new VM.AppSettings();
  s.useCustomBackground = true;
  s.customBackgroundColor = 0x00ABCDEF;
  s.normalize();
  check(G, 'normalize 关掉透明自定义色', s.useCustomBackground, false);
  const recents = VM.AppSettings.normalizeRecent([0xFF000001, 0xFF000001, 0x00FFFFFF, 0xFF000002]);
  check(G, 'normalizeRecent 去重去透明', recents.length, 2);
  const pushed = VM.AppSettings.pushRecent([0xFF000001, 0xFF000002], 0xFF000002);
  check(G, 'pushRecent 提到最前', pushed[0], 0xFF000002);
}

/* ── 5.8 翻页方式映射 ── */
{
  const G = '翻页';
  const { vm } = makeVm();
  check(G, '默认覆盖', vm.pageFlipMode, VM.PageFlipMode.COVER);
  check(G, '默认文案', vm.pageFlipLabel(), '覆盖');
  check(G, '覆盖 → PAGE_ANIM_COVER', vm.pageAnimValue(), ReadConfigMod.PAGE_ANIM_COVER);
  vm.setPageFlipAt(1);
  check(G, '滑动 → PAGE_ANIM_SLIDE', vm.pageAnimValue(), ReadConfigMod.PAGE_ANIM_SLIDE);
  check(G, '滑动文案', vm.pageFlipLabel(), '滑动');
  // 档位顺序 = PageFlipMode 枚举（COVER/SLIDE/PARALLAX/FADE/SCROLL/SIMULATION/IOS_CURL/GOOGLE_CURL）
  vm.setPageFlipAt(2);
  check(G, '视差 → PAGE_ANIM_PARALLAX', vm.pageAnimValue(), ReadConfigMod.PAGE_ANIM_PARALLAX);
  check(G, '视差文案', vm.pageFlipLabel(), '视差');
  vm.setPageFlipAt(3);
  check(G, '淡入淡出 → PAGE_ANIM_FADE', vm.pageAnimValue(), ReadConfigMod.PAGE_ANIM_FADE);
  check(G, '淡入淡出文案', vm.pageFlipLabel(), '淡入淡出');
  vm.setPageFlipAt(4);
  check(G, '滚动 → PAGE_ANIM_SCROLL', vm.pageAnimValue(), ReadConfigMod.PAGE_ANIM_SCROLL);
  check(G, '滚动文案', vm.pageFlipLabel(), '滚动');
  vm.setPageFlipAt(5);
  check(G, '仿真 → PAGE_ANIM_SIMULATION', vm.pageAnimValue(), ReadConfigMod.PAGE_ANIM_SIMULATION);
  check(G, '仿真文案（枚举值 6 ≠ 下标 5，别混用）', vm.pageFlipLabel(), '仿真');
  vm.setPageFlipAt(6);
  check(G, 'iOS 卷曲 → PAGE_ANIM_IOS_CURL', vm.pageAnimValue(), ReadConfigMod.PAGE_ANIM_IOS_CURL);
  check(G, 'iOS 卷曲文案', vm.pageFlipLabel(), 'iOS 卷曲');
  vm.setPageFlipAt(7);
  check(G, '谷歌卷曲 → PAGE_ANIM_GOOGLE_CURL', vm.pageAnimValue(),
    ReadConfigMod.PAGE_ANIM_GOOGLE_CURL);
  check(G, '谷歌卷曲文案', vm.pageFlipLabel(), '谷歌卷曲');
  check(G, '选项表与文案表等长', VM.PAGE_FLIP_MODES.length, VM.PAGE_FLIP_LABELS.length);
  // 双接口口径：给 AppStorage/ReaderPage 的必须是枚举值，给 Select 的必须是下标
  check(G, 'pageFlipIndex 给枚举值(谷歌卷曲=8)', vm.pageFlipIndex(), VM.PageFlipMode.GOOGLE_CURL);
  check(G, 'pageFlipOptionIndex 给下标(谷歌卷曲=7)', vm.pageFlipOptionIndex(), 7);
  vm.setPageFlipAt(8);
  check(G, '仿真2 → PAGE_ANIM_SIMULATION2', vm.pageAnimValue(),
    ReadConfigMod.PAGE_ANIM_SIMULATION2);
  check(G, '仿真2文案', vm.pageFlipLabel(), '仿真2');
  check(G, 'pageFlipIndex 给枚举值(仿真2=9)', vm.pageFlipIndex(), VM.PageFlipMode.SIMULATION2);
  check(G, 'pageFlipOptionIndex 给下标(仿真2=8)', vm.pageFlipOptionIndex(), 8);
  vm.setPageFlipAt(5);
  check(G, '仿真的枚举值 = 6', vm.pageFlipIndex(), VM.PageFlipMode.SIMULATION);
  check(G, '仿真的选项下标 = 5', vm.pageFlipOptionIndex(), 5);
  vm.setPageFlipAt(99);
  check(G, '下标越界回落覆盖', vm.pageFlipMode, VM.PageFlipMode.COVER);
  check(G, 'normalizePageFlipMode', VM.normalizePageFlipMode(-1), VM.PageFlipMode.COVER);
  check(G, '反解 COVER', VM.SettingsViewModel.pageFlipFromPageAnim(ReadConfigMod.PAGE_ANIM_COVER),
    VM.PageFlipMode.COVER);
  check(G, '反解 SLIDE', VM.SettingsViewModel.pageFlipFromPageAnim(ReadConfigMod.PAGE_ANIM_SLIDE),
    VM.PageFlipMode.SLIDE);
  check(G, '反解 SCROLL', VM.SettingsViewModel.pageFlipFromPageAnim(ReadConfigMod.PAGE_ANIM_SCROLL),
    VM.PageFlipMode.SCROLL);
  check(G, '反解 SIMULATION', VM.SettingsViewModel.pageFlipFromPageAnim(
    ReadConfigMod.PAGE_ANIM_SIMULATION), VM.PageFlipMode.SIMULATION);
  check(G, '反解 SIMULATION2', VM.SettingsViewModel.pageFlipFromPageAnim(
    ReadConfigMod.PAGE_ANIM_SIMULATION2), VM.PageFlipMode.SIMULATION2);
  // 「无动画」已从设置页撤档，历史配置统一落到滚动（观感最接近）
  check(G, '反解历史 NONE → 滚动', VM.SettingsViewModel.pageFlipFromPageAnim(
    ReadConfigMod.PAGE_ANIM_NONE), VM.PageFlipMode.SCROLL);
  check(G, '反解 IOS_CURL', VM.SettingsViewModel.pageFlipFromPageAnim(
    ReadConfigMod.PAGE_ANIM_IOS_CURL), VM.PageFlipMode.IOS_CURL);
  check(G, '反解 GOOGLE_CURL', VM.SettingsViewModel.pageFlipFromPageAnim(
    ReadConfigMod.PAGE_ANIM_GOOGLE_CURL), VM.PageFlipMode.GOOGLE_CURL);
  check(G, '反解 PARALLAX', VM.SettingsViewModel.pageFlipFromPageAnim(
    ReadConfigMod.PAGE_ANIM_PARALLAX), VM.PageFlipMode.PARALLAX);
  check(G, '反解未知值(99) → 覆盖',
    VM.SettingsViewModel.pageFlipFromPageAnim(99), VM.PageFlipMode.COVER);

  // 上游 PageAnim.kt 的数值必须逐字对上，且 9 个值互不相同
  check(G, 'PAGE_ANIM_COVER = 0（上游 coverPageAnim）', ReadConfigMod.PAGE_ANIM_COVER, 0);
  check(G, 'PAGE_ANIM_SLIDE = 1', ReadConfigMod.PAGE_ANIM_SLIDE, 1);
  check(G, 'PAGE_ANIM_SIMULATION = 2', ReadConfigMod.PAGE_ANIM_SIMULATION, 2);
  check(G, 'PAGE_ANIM_SCROLL = 3', ReadConfigMod.PAGE_ANIM_SCROLL, 3);
  check(G, 'PAGE_ANIM_FADE = 4', ReadConfigMod.PAGE_ANIM_FADE, 4);
  check(G, 'PAGE_ANIM_NONE = 5', ReadConfigMod.PAGE_ANIM_NONE, 5);
  check(G, 'PAGE_ANIM_IOS_CURL = 6', ReadConfigMod.PAGE_ANIM_IOS_CURL, 6);
  check(G, 'PAGE_ANIM_GOOGLE_CURL = 7', ReadConfigMod.PAGE_ANIM_GOOGLE_CURL, 7);
  check(G, 'PAGE_ANIM_PARALLAX = 8（不能与 IOS_CURL 撞值）',
    ReadConfigMod.PAGE_ANIM_PARALLAX, 8);
  check(G, '9 个翻页值互不相同',
    new Set(ReadConfigMod.ALL_PAGE_ANIMS).size, ReadConfigMod.ALL_PAGE_ANIMS.length);
  // 写进某本书的 ReadConfig（入参不被改）
  const cfg = new ReadConfigMod.ReadConfig();
  const before = cfg.pageAnim;
  vm.setPageFlipMode(VM.PageFlipMode.SCROLL);
  const next = vm.applyToReadConfig(cfg);
  check(G, 'ReadConfig 入参未改', cfg.pageAnim, before);
  check(G, 'ReadConfig 写入滚动', next.pageAnim, ReadConfigMod.PAGE_ANIM_SCROLL);
  ok(G, 'ReadConfig 是新实例', next !== cfg);
}

/* ── 5.9 预览排版参数 ── */
{
  const G = '预览';
  const { vm } = makeVm();
  vm.setFontSize(24);
  vm.setLineSpacing(2);
  vm.setParagraphSpacing(12);
  vm.setPagePadding(28);
  vm.setFirstLineIndent(2);
  const t = vm.typography();
  check(G, '排版字号', t.fontSize, 24);
  check(G, '排版行距', t.lineSpacing, 2);
  check(G, '排版段距', t.paragraphSpacing, 12);
  check(G, '排版页边距', t.pagePadding, 28);
  check(G, '排版缩进', t.firstLineIndent, 2);
  check(G, '预览行高 24×2', vm.previewLineHeight(), 48);
  check(G, '预览缩进宽 2×24', vm.previewIndentWidth(), 48);
  check(G, '标题字号 1.3×', t.titleFontSize, 31);
  ok(G, '页脚字号不小于 10', t.footerFontSize >= 10);
  ok(G, '参数摘要含字号', vm.previewMetricsText().indexOf('24 fp') >= 0);
  ok(G, '参数摘要含行距', vm.previewMetricsText().indexOf('2 倍') >= 0);
  check(G, '预览段落不空', vm.previewParagraphs().length > 0, true);
  ok(G, '预览标题非空', vm.previewTitle().length > 0);

  // 字体
  vm.setFontId('serif');
  check(G, '字体文案', vm.fontLabel(), '宋体');
  check(G, '字体家族', vm.previewFontFamily(), 'serif');
  vm.setFontAt(2);
  check(G, '按下标选字体', vm.fontId, 'serif');
  vm.setFontId('不存在的字体');
  check(G, '未知字体回落 system', vm.fontId, 'system');
  check(G, '系统字体家族为空', vm.previewFontFamily(), '');
  check(G, 'fontIdAt 越界', VM.fontIdAt(-5), 'system');
  check(G, 'fontIdAt 上限', VM.fontIdAt(99), VM.SETTINGS_FONT_CHOICES[3].id);
  check(G, 'fontIndexOf 未知', VM.fontIndexOf('xxx'), 0);
}

/* ═══════════ 5.9 翻页方式轮转（nextPageFlipMode） ═══════════ */

/**
 * 这里守的是曾经的真实 bug：ReaderPage 原先写 `(pageFlip + 1) % 8`，
 * 把 **枚举值** 当成 **选项下标**。两者在 SIMULATION 之后错位
 * （枚举 6/7/8 ↔ 下标 5/6/7），结果 iOS 卷曲永远切不到，
 * 而且脏值被写回配置。
 */
function testPageFlipCycle() {
  const G = '翻页轮转';

  /* 从覆盖开始，完整轮转一圈必须恰好回到覆盖 */
  const ring = [];
  let cur = VM.PageFlipMode.COVER;
  for (let i = 0; i < VM.PAGE_FLIP_MODES.length; i++) {
    ring.push(cur);
    cur = VM.nextPageFlipMode(cur);
  }
  check(G, '轮转一圈后回到起点', cur, VM.PageFlipMode.COVER);
  check(G, '一圈正好走满所有可选档位', ring.length, VM.PAGE_FLIP_MODES.length);
  check(G, '一圈内无重复档位', new Set(ring).size, ring.length);

  /* 关键回归：iOS 卷曲必须能被切到 */
  ok(G, '轮转结果里包含 iOS 卷曲',
    ring.indexOf(VM.PageFlipMode.IOS_CURL) >= 0);
  ok(G, '轮转结果里包含谷歌卷曲',
    ring.indexOf(VM.PageFlipMode.GOOGLE_CURL) >= 0);
  ok(G, '轮转结果里包含仿真2',
    ring.indexOf(VM.PageFlipMode.SIMULATION2) >= 0);

  /* 逐档验证：路径必须与选项表顺序一致 */
  const expectedOrder = [
    VM.PageFlipMode.SLIDE, VM.PageFlipMode.PARALLAX, VM.PageFlipMode.FADE,
    VM.PageFlipMode.SCROLL, VM.PageFlipMode.SIMULATION,
    VM.PageFlipMode.IOS_CURL, VM.PageFlipMode.GOOGLE_CURL, VM.PageFlipMode.SIMULATION2,
    VM.PageFlipMode.COVER
  ];
  let c2 = VM.PageFlipMode.COVER;
  for (let i = 0; i < expectedOrder.length; i++) {
    c2 = VM.nextPageFlipMode(c2);
    check(G, `第 ${i + 1} 步`, c2, expectedOrder[i]);
  }

  /* 旧实现的错误路径：从仿真(6) 若按枚举+1 当下标，会跳到谷歌卷曲、跳过 iOS 卷曲 */
  const fromSim = VM.nextPageFlipMode(VM.PageFlipMode.SIMULATION);
  check(G, '仿真之后是 iOS 卷曲（旧实现会跳到谷歌卷曲）', fromSim, VM.PageFlipMode.IOS_CURL);

  /* 谷歌卷曲(8) 之后是仿真2(9)，仿真2 之后回覆盖 */
  check(G, '谷歌卷曲之后是仿真2', VM.nextPageFlipMode(VM.PageFlipMode.GOOGLE_CURL),
    VM.PageFlipMode.SIMULATION2);
  check(G, '仿真2之后回到覆盖', VM.nextPageFlipMode(VM.PageFlipMode.SIMULATION2),
    VM.PageFlipMode.COVER);

  /* 不在可选表里的值：历史 NONE(5) 已不再提供，应回到第一档 */
  check(G, '历史 NONE 回落覆盖', VM.nextPageFlipMode(VM.PageFlipMode.NONE),
    VM.PageFlipMode.COVER);
  check(G, '脏数据（-1）回落覆盖', VM.nextPageFlipMode(-1), VM.PageFlipMode.COVER);
  check(G, '脏数据（99）回落覆盖', VM.nextPageFlipMode(99), VM.PageFlipMode.COVER);

  /* pageFlipOptionOf：枚举值 → 下标 */
  check(G, 'COVER 的下标', VM.pageFlipOptionOf(VM.PageFlipMode.COVER), 0);
  check(G, 'SIMULATION 的下标是 5（枚举值是 6）',
    VM.pageFlipOptionOf(VM.PageFlipMode.SIMULATION), 5);
  check(G, 'IOS_CURL 的下标是 6（枚举值是 7）',
    VM.pageFlipOptionOf(VM.PageFlipMode.IOS_CURL), 6);
  check(G, 'GOOGLE_CURL 的下标是 7（枚举值是 8）',
    VM.pageFlipOptionOf(VM.PageFlipMode.GOOGLE_CURL), 7);
  check(G, 'NONE 不在可选表里', VM.pageFlipOptionOf(VM.PageFlipMode.NONE), -1);

  /* 标签表与选项表必须同长同序（设置页的 Select 靠下标对应） */
  check(G, '标签数与选项数一致', VM.PAGE_FLIP_LABELS.length, VM.PAGE_FLIP_MODES.length);

  /* setPageFlipAt 走的是下标，验证下标→枚举的映射没有错位 */
  const vm = makeVm(false).vm;
  vm.setPageFlipAt(VM.pageFlipOptionOf(VM.PageFlipMode.IOS_CURL));
  check(G, '按下标选 iOS 卷曲', vm.pageFlipMode, VM.PageFlipMode.IOS_CURL);
  vm.setPageFlipAt(VM.pageFlipOptionOf(VM.PageFlipMode.GOOGLE_CURL));
  check(G, '按下标选谷歌卷曲', vm.pageFlipMode, VM.PageFlipMode.GOOGLE_CURL);
}

testPageFlipCycle();

/* ═══════════ 6. 结果 ═══════════ */

const total = passed + failed;
if (failed > 0) {
  console.log('失败项：');
  for (const f of failures) {
    console.log('  ✗ ' + f);
  }
  console.log('');
}
console.log(`SettingsViewModel 断言：${passed} 通过 / ${failed} 失败（共 ${total} 条）`);
process.exit(failed === 0 ? 0 : 1);
