/**
 * 液态玻璃（沉浸材质）接入覆盖率断言测试
 *
 * 运行：node test/liquid_glass_coverage_test.js
 *
 * 背景：用户反馈「启用液态玻璃效果」。排查发现总开关本来就是开的
 * （MaterialGlobalConfig.enabled 默认 true），真正的问题是**很多界面没接**：
 *   · 书架顶栏 —— 文件第 28 行就 import 了 ImmersiveMaterialConfig/GlassScene，
 *     却从未调用过，而书架是默认首屏
 *   · BottomSheet —— 同样 import 了从未使用，面板一直是纯色
 *   · DropDownMenu / 底部面板 —— 从没接过
 * 而二级页 57 处 APP_TOP_BAR 早就接了。所以「启用」= 把缺的补上。
 *
 * 本测试锁的是：
 *   1. 主要可见面都接上了对应场景
 *   2. 材质是挂在**正确的属性位置**上（Navigation 标题栏要靠
 *      NavigationTitleOptions.systemMaterial，不是普通组件的 CommonMethod）
 *   3. 材质不可用/用户关闭时必须安全降级（返回 undefined，等价于不设置），
 *      绝不能让页面崩或报错
 */
'use strict';

const __ROOT = require("path").join(__dirname, "..");
const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';
const cache = new Map();

// 模拟 AppStorage：用于验证 MaterialPrefs 走用户配置而非硬编码 defaults
const store = new Map();
globalThis.AppStorage = {
  get: (k) => store.get(k),
  setOrCreate: (k, v) => { store.set(k, v); return true; },
};

/**
 * @ohos.arkui.uiMaterial 的形状要照真实声明造：
 *   `import uiMaterial from '@ohos.arkui.uiMaterial'` 拿到的是 default，
 * 后面直接调 uiMaterial.isImmersiveMaterialSupported()。
 * 天真的 Proxy 桩会让 default 变成函数，一调方法就 TypeError。
 * 这里**故意**让 isImmersiveMaterialSupported() 返回 false，
 * 以便验证「设备不支持时必须安全降级」。
 */
function uiMaterialStub() {
  class Material {
    constructor(options) { this.options = options; }
    static get empty() { return new Material(undefined); }
  }
  class ImmersiveMaterial extends Material {
    constructor(style, level) { super(undefined); this.style = style; this.level = level; }
  }
  return {
    default: {
      ImmersiveStyle: { ULTRA_THIN: 0, THIN: 1, REGULAR: 2, THICK: 3, ULTRA_THICK: 4 },
      MaterialLevel: { EXQUISITE: 0, GENTLE: 1, SMOOTH: 2 },
      Material,
      ImmersiveMaterial,
      isImmersiveMaterialSupported: () => false,   // 不支持 → 验证降级路径
      getGlobalMaterialLevel: () => 0,
    }
  };
}

function makeSystemStub(spec) {
  if (spec === '@ohos.arkui.uiMaterial') {
    return uiMaterialStub();
  }
  return new Proxy({}, {
    get(t, k) {
      if (k === '__esModule') return true;
      return function () { return undefined; };
    }
  });
}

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

function loadEts(file) {
  if (cache.has(file)) return cache.get(file).exports;
  const mod = { exports: {} };
  cache.set(file, mod);
  const code = transpile(file);
  const fn = new Function('exports', 'module', 'require', code);
  const req = (spec) => {
    if (spec.startsWith('@')) return makeSystemStub(spec);
    if (!spec.startsWith('.')) return require(spec);
    const abs = path.resolve(path.dirname(file), spec);
    const target = abs.endsWith('.ets') ? abs : abs + '.ets';
    if (!fs.existsSync(target)) throw new Error('找不到模块: ' + spec);
    return loadEts(target);
  };
  fn(mod.exports, mod, req);
  return mod.exports;
}

let pass = 0;
let fail = 0;

function ok(cond, label, extra) {
  if (cond) {
    pass++;
  } else {
    fail++;
    console.log('  FAIL: ' + label + (extra === undefined ? '' : ' -> ' +
      (typeof extra === 'string' ? extra : JSON.stringify(extra))));
  }
}

function eq(actual, expected, label) {
  ok(actual === expected, label, `期望 ${JSON.stringify(expected)}，实际 ${JSON.stringify(actual)}`);
}

const read = (rel) => fs.readFileSync(path.join(ETS, rel), 'utf8');

/* ═══════════ 1. 配置层：默认开启 + 安全降级 ═══════════ */

{
  const M = loadEts(path.join(ETS, 'theme/ImmersiveMaterialConfig.ets'));
  const Cfg = M.ImmersiveMaterialConfig;
  const Scene = M.GlassScene;
  const Global = M.MaterialGlobalConfig;
  const Tone = M.MaterialTone;

  // defaults：总开关开、强度 0、深色烟熏开、低算力不启用
  const d = Cfg.defaults();
  eq(d.enabled, true, '总开关默认开启（所以「启用」不是去开总闸）');
  eq(d.intensityShift, 0, '强度偏移默认 0');
  eq(d.darkGlassEnabled, true, '深色烟熏玻璃默认开');
  eq(d.allowOnLowPower, false, '低算力设备默认不用材质（省电，可按需打开）');

  // 场景表齐全：13 个部位
  const scenes = Cfg.scenes();
  eq(scenes.length, 13, '场景配置表 13 个部位');
  const names = scenes.map((s) => s.key);
  for (const k of ['bookshelf_top_bar', 'bookshelf_bottom_nav', 'reader_top_bar',
    'reader_bottom_menu', 'chapter_list_sheet', 'book_detail_header', 'search_bar',
    'popup_menu', 'tts_player_bar', 'settings_dialog', 'bottom_sheet', 'snack_bar',
    'app_top_bar']) {
    ok(names.indexOf(k) >= 0, `场景表包含 ${k}`);
  }
  // key 必须稳定（会写进备份 JSON / 用户设置）
  for (const s of scenes) {
    ok(s.key.length > 0 && s.key.indexOf(' ') < 0, `${s.key} 是稳定字符串键`);
  }

  // 各场景默认都启用（关的时候由用户单独关）
  let allEnabled = true;
  for (const s of scenes) {
    if (!s.enabled) allEnabled = false;
  }
  ok(allEnabled, '所有场景默认 enabled = true');

  // 顶部悬浮规范：ULTRA_THIN；底部悬浮：THIN
  const byKey = new Map(scenes.map((s) => [s.key, s]));
  eq(byKey.get('bookshelf_top_bar').tone, Tone.ULTRA_THIN, '书架顶栏按规范用 ULTRA_THIN');
  eq(byKey.get('app_top_bar').tone, Tone.ULTRA_THIN, '二级页顶栏按规范用 ULTRA_THIN');
  eq(byKey.get('bookshelf_bottom_nav').tone, Tone.THIN, '底部导航按规范用 THIN');

  // 降级：本环境 isImmersiveMaterialSupported() 被打桩为 undefined（不支持），
  // 此时 materialFor 必须返回 undefined 而不是抛异常 ——
  // 页面里写成 .systemMaterial(materialFor(...))，undefined 等价于不设置，自动走纯色
  let threw = false;
  let m1;
  try {
    m1 = Cfg.materialFor(Scene.BOOKSHELF_TOP_BAR);
  } catch (raw) {
    threw = true;
  }
  ok(!threw, '设备不支持时 materialFor 不抛异常');
  eq(m1, undefined, '设备不支持时返回 undefined（等价不设置 → 退回纯色）');
  eq(Cfg.enabled(Scene.BOOKSHELF_TOP_BAR), false, '设备不支持时 enabled() 为 false');

  // 用户手动关掉总闸 → 也返回 undefined
  const off = new Global(false, 0, true, true);
  store.set('materialGlobalConfig', off);
  const M2 = loadEts(path.join(ETS, 'theme/ImmersiveMaterialConfig.ets'));
  eq(M2.ImmersiveMaterialConfig.materialFor(Scene.READER_BOTTOM_MENU), undefined,
    '用户关闭总闸后返回 undefined（设置页开关真的生效）');
  store.delete('materialGlobalConfig');
}

/* ═══════════ 2. 书架顶栏：必须挂在 Navigation 的标题选项上 ═══════════ */

{
  const s = read('pages/BookshelfPage.ets');

  ok(s.indexOf('ImmersiveMaterialConfig') >= 0, '书架引入了材质配置');
  ok(s.indexOf('systemMaterial') >= 0, '书架调用了 systemMaterial');

  // 关键：Navigation 的标题栏材质在 NavigationTitleOptions.systemMaterial，
  // 不是普通 CommonMethod（在 Navigation 上直接调 .systemMaterial() 编译能过但不作用于标题栏）
  const titleCall = s.substring(s.indexOf('.title(this.navTitle'), s.indexOf('.title(this.navTitle') + 260);
  ok(titleCall.indexOf('systemMaterial') >= 0,
    '材质挂在 .title(builder, { systemMaterial }) 的选项里');
  ok(titleCall.indexOf('GlassScene.BOOKSHELF_TOP_BAR') >= 0, '用的是 BOOKSHELF_TOP_BAR 场景');

  // 场景枚举必须真的存在（防止拼错成未定义成员）
  const cfg = read('theme/ImmersiveMaterialConfig.ets');
  ok(cfg.indexOf('BOOKSHELF_TOP_BAR') >= 0, 'BOOKSHELF_TOP_BAR 在枚举里');
}

/* ═══════════ 3. 底部面板 / 下拉菜单：挂在弹层选项里 ═══════════ */

{
  const sheet = read('ui/BottomSheet.ets');
  ok(sheet.indexOf('bindSheet(') >= 0, 'BottomSheet 用 bindSheet');
  const opts = sheet.substring(sheet.indexOf('bindSheet('), sheet.indexOf('bindSheet(') + 700);
  ok(opts.indexOf('systemMaterial') >= 0, 'bindSheet 的 SheetOptions 里设了 systemMaterial');
  ok(opts.indexOf('GlassScene.BOTTOM_SHEET') >= 0, '用的是 BOTTOM_SHEET 场景');

  const menu = read('ui/DropDownMenu.ets');
  ok(menu.indexOf('ImmersiveMaterialConfig') >= 0, 'DropDownMenu 引入了材质配置');
  const popts = menu.substring(menu.indexOf('bindMenu('), menu.indexOf('bindMenu(') + 500);
  ok(popts.indexOf('systemMaterial') >= 0, 'bindMenu 的选项里设了 systemMaterial');
  ok(popts.indexOf('GlassScene.POPUP_MENU') >= 0, '用的是 POPUP_MENU 场景');
}

/* ═══════════ 4. 覆盖率：主要可见面逐个核对 ═══════════ */

{
  // 场景 → 应在哪些文件里被引用（至少一处）
  //
  // ⚠ 2026-12-06 复核后修正：沉浸光感的普通组件只在 Navigation/NavDestination
  //   标题栏、或 barPosition=BarPosition.End 的 Tabs 底部页签栏里生效
  //   （系统日志 Material inactive: out of scope）。因此
  //     · BOOKSHELF_BOTTOM_NAV（自绘 BottomNav，挂在页面 Stack 里）→ 拿不到材质，
  //       改走通用属性 backgroundBlurStyle，不再引用该场景；
  //     · READER_BOTTOM_MENU（阅读器浮条，内容区）→ 同样拿不到，已摘除引用；
  //   这两条挪到下面的「不在生效范围」清单里断言，别再按「必须引用」来测。
  const expected = {
    BOOKSHELF_TOP_BAR: ['pages/BookshelfPage.ets'],
    BOTTOM_SHEET: ['ui/BottomSheet.ets'],
    POPUP_MENU: ['ui/DropDownMenu.ets'],
    APP_TOP_BAR: ['pages/HomePage.ets', 'pages/MyPage.ets', 'pages/DiscoveryPage.ets', 'pages/RssPage.ets'],
  };

  // 位置不合法 → 必须**不**引用材质场景（否则只是看起来接了、永远不生效）
  //
  // ⚠ 2026-12-08 修正：BottomNav 现在**允许**引用 BOOKSHELF_BOTTOM_NAV，
  //   但只用来取「档位」（blurStyleFor → backgroundBlurStyle），
  //   绝不能挂 .systemMaterial()。原因是用户报「材质看不出效果」：
  //   系统材质只认 Navigation 标题栏等作用域，而标题栏背后是窗口底色、
  //   没有内容可糊，档位调到多厚都一样。真正能体现档位差异的是自绘玻璃，
  //   所以把用户设置接到这里，档位才真的「看得见」。
  const outOfScope = {
    READER_BOTTOM_MENU: ['pages/ReaderPage.ets'],
  };
  for (const scene of Object.keys(outOfScope)) {
    for (const file of outOfScope[scene]) {
      const s = read(file);
      ok(s.indexOf(`GlassScene.${scene}`) < 0,
        `${file} 不再引用 ${scene}（该位置不在沉浸光感生效范围内）`);
    }
  }
  // BottomNav 走通用背景模糊，且档位来自用户配置（不再是写死的 COMPONENT_THICK）
  const bottomNavSrc = read('ui/BottomNav.ets');
  ok(bottomNavSrc.indexOf('backgroundBlurStyle') >= 0,
    'BottomNav 用 backgroundBlurStyle 做玻璃（任何位置都生效）');
  ok(!/^\s*\.systemMaterial\(/m.test(bottomNavSrc),
    'BottomNav 不挂 systemMaterial（位置不在生效范围）');
  ok(/blurStyleFor\(GlassScene\.BOOKSHELF_BOTTOM_NAV/.test(bottomNavSrc),
    'BottomNav 的模糊档跟随「界面材质 → 强度」（否则那组开关看不出任何变化）');

  for (const scene of Object.keys(expected)) {
    for (const file of expected[scene]) {
      const s = read(file);
      ok(s.indexOf(`GlassScene.${scene}`) >= 0, `${file} 引用了 ${scene}`);
    }
  }

  // 全项目 systemMaterial 使用点不能低于这个量级（防被整体回退掉）
  const all = [];
  const walk = (dir) => {
    for (const f of fs.readdirSync(dir)) {
      const p = path.join(dir, f);
      if (fs.statSync(p).isDirectory()) { walk(p); continue; }
      if (!f.endsWith('.ets')) continue;
      if (fs.readFileSync(p, 'utf8').indexOf('systemMaterial') >= 0) all.push(p);
    }
  };
  walk(ETS);
  ok(all.length >= 60, `全项目 systemMaterial 使用点数量不退化（实际 ${all.length} 个文件）`);
}

/* ═══════════ 5. 反面：不要用 Material.empty 误关材质 ═══════════ */

{
  const hits = [];
  const walk = (dir) => {
    for (const f of fs.readdirSync(dir)) {
      const p = path.join(dir, f);
      if (fs.statSync(p).isDirectory()) { walk(p); continue; }
      if (!f.endsWith('.ets')) continue;
      const s = fs.readFileSync(p, 'utf8');
      if (/Material\.empty/.test(s)) hits.push(path.relative(ETS, p));
    }
  };
  walk(ETS);
  // Material.empty 是「单独关掉某个组件」的开关，业务代码里出现基本是误用
  eq(hits.length, 0, '业务代码里没有误用 Material.empty 关材质');
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
