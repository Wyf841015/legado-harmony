/**
 * 朗读控制条样式与收纳行为断言测试
 *
 * 运行：node test/reader_aloud_bar_test.js
 *
 * 背景：
 *   用户要求把播报控制条对齐到底部菜单的标准，并支持拖拽收纳。
 *   参考的 HarmonyOS 文档 `闪控球和闪控窗` 是**系统级跨应用悬浮窗**，
 *   需要 system_basic 级权限（USE_FLOAT_BALL / FLOAT_VIEW），普通三方应用拿不到，
 *   所以这里做的是「在应用内按同一套视觉规格实现可拖拽 + 可收纳」。
 *
 * 本测试是静态断言 —— 控制条的状态（拖拽偏移 / 收纳）与 UI 强耦合，
 * 无法在 Node 里真跑，但以下几类改回去就会坏的东西必须锁住：
 *   1. 图标不能退回 emoji 字符（字号/基线跟系统字体走，深浅色不一致）
 *   2. 五个新图标必须映射到 SDK 中**确实存在**的 HarmonyOS 原生 sys.symbol
 *      （真机 12-02 证实 Path 兜底会小到看不清；Material 命名不存在，要用原生命名）
 *   3. 容器必须保留沉浸材质 + 胶囊圆角 + 半透明底（去掉任一项就退回「实色板」）
 *   4. 拖拽必须保留 clamp 与「拖完忽略补发的 click」这两道保护
 *   5. 收纳态必须真的把中间控件整段隐藏，且停止朗读时复位
 */
'use strict';

const __ROOT = require("path").join(__dirname, "..");
const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';
const cache = new Map();

function makeSystemStub() {
  return new Proxy({}, {
    get(t, k) {
      if (k === '__esModule') return true;
      // $r('sys.symbol.xxx') 在 Node 里没有资源系统，返回标记对象
      return function (v) { return { __res: v }; };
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
  if (cache.has(file)) {
    return cache.get(file).exports;
  }
  const mod = { exports: {} };
  cache.set(file, mod);
  const code = transpile(file);
  const fn = new Function('exports', 'module', 'require', code);
  const req = (spec) => {
    if (spec.startsWith('@')) {
      return makeSystemStub(spec);
    }
    if (!spec.startsWith('.')) {
      // 系统库/native 模块（@kit.*、libentry.so）在 Node 里加载不到：
      // 给空对象，让被测模块能加载（用到具体 API 时由它自己的 try/catch 兜住）
      try {
        return require(spec);
      } catch (e) {
        return {};
      }
    }
    const abs = path.resolve(path.dirname(file), spec);
    const target = abs.endsWith('.ets') ? abs : abs + '.ets';
    if (!fs.existsSync(target)) {
      throw new Error('找不到模块: ' + spec + ' (from ' + file + ')');
    }
    return loadEts(target);
  };
  fn(mod.exports, mod, req);
  return mod.exports;
}

globalThis.Observed = (target) => target;
globalThis.AppStorage = { get: () => undefined, set: () => true };
// HarmonyIcon 顶部就调 $r('sys.symbol.*')，Node 里没有资源系统，按值打桩
globalThis.$r = (v) => ({ __res: v });
// ArkUI 装饰器在纯 transpileModule 下都是普通函数调用
globalThis.struct = (target) => target;
globalThis.Component = (target) => target;
globalThis.Prop = (target) => target;
globalThis.State = (target) => target;
globalThis.Builder = (target) => target;
globalThis.Watch = (target) => target;
globalThis.Entry = (target) => target;
globalThis.Style = (target) => target;
globalThis.Extend = (target) => target;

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

/* ═══════════ 载入 ═══════════ */

/**
 * 不能用 loadEts 加载 HarmonyIcon.ets：
 *   `@Component export struct HIcon { ... }` 经 transpileModule 后是
 *     struct;  HIcon;  { name: string = ''; ... build() { ... } }
 *   —— 一个裸块里放类成员，是**非法 JS**，eval 直接抛 `HIcon is not defined`。
 *   所以这里改为直接从源码解析 ICON_PATHS / SYMBOL_MAP 两张表。
 */
const iconSrc = fs.readFileSync(path.join(ETS, 'ui/HarmonyIcon.ets'), 'utf8');
const rpSrc = fs.readFileSync(path.join(ETS, 'pages/ReaderPage.ets'), 'utf8');

/** 从源码里抽 `ICON_PATHS.set('k', 'v')` → Map */
function parseIconPaths(src) {
  const out = new Map();
  const re = /ICON_PATHS\.set\('([^']+)'/g;
  let m;
  while ((m = re.exec(src)) !== null) out.set(m[1], true);
  return out;
}
/** 从源码里抽 `SYMBOL_MAP.set('k', ...)` → Set */
function parseSymbolNames(src) {
  const out = new Set();
  const re = /SYMBOL_MAP\.set\('([^']+)'/g;
  let m;
  while ((m = re.exec(src)) !== null) out.add(m[1]);
  return out;
}
const ICON_NAMES = parseIconPaths(iconSrc);
const SYMBOL_NAMES = parseSymbolNames(iconSrc);

/* ═══════════ 1. 朗读图标：路径保留兜底，但必须映射到真实 sys.symbol ═══════════ */

{
  const needed = ['skip_previous', 'skip_next', 'expand_more', 'expand_less',
    'drag_handle', 'play', 'pause', 'settings', 'close'];
  for (const name of needed) {
    ok(ICON_NAMES.has(name), `图标 ${name} 在 ICON_PATHS 里有定义`);
  }
  // 路径内容必须是真的几何数据（长度足够），不能只写了名字没写 path。
  // 用字符串定位而不是正则 —— 反斜杠转义在模板里极易写错（第一版就踩了）
  for (const name of needed) {
    const key = "ICON_PATHS.set('" + name + "', '";
    const at = iconSrc.indexOf(key);
    let len = -1;
    if (at >= 0) {
      const start = at + key.length;
      const end = iconSrc.indexOf("'", start);
      len = end > start ? end - start : -1;
    }
    ok(len > 10, `图标 ${name} 的路径长度足够`, String(len));
  }

  // 真机 12-02：Path 分支按 24×24 绝对坐标绘制，组件宽高却只有 16~20vp，
  // skip_next 缩成几个 vp 的小点、expand_less 变成横杠。改为映射到 SDK
  // 清单里确实存在的 HarmonyOS 原生符号名（不是 Material 命名）。
  const SYMBOL_TARGETS = {
    skip_previous: 'backward_end_fill',
    skip_next: 'forward_end_fill',
    expand_more: 'chevron_down',
    expand_less: 'chevron_up',
    drag_handle: 'line_3_horizontal',
  };
  for (const name of Object.keys(SYMBOL_TARGETS)) {
    const target = SYMBOL_TARGETS[name];
    ok(SYMBOL_NAMES.has(name), `${name} 已映射 sys.symbol（不再走 Path）`);
    ok(iconSrc.indexOf("SYMBOL_MAP.set('" + name + "', $r('sys.symbol." + target + "'))") >= 0,
      `${name} 映射到 sys.symbol.${target}`);
  }

  // 映射目标必须在 DevEco SDK 符号清单中真实存在，否则构建期就会失败。
  // SDK 装在别的盘时跳过这一层（源码映射断言仍在）。
  const sdkCatalog = 'D:/HarmonyOS/DevEcoStudio/sdk/default/openharmony/toolchains/id_defined.json';
  if (fs.existsSync(sdkCatalog)) {
    const catalog = JSON.parse(fs.readFileSync(sdkCatalog, 'utf8'));
    const sdkSymbols = new Set(catalog.record.filter(r => r.type === 'symbol').map(r => r.name));
    for (const name of Object.keys(SYMBOL_TARGETS)) {
      ok(sdkSymbols.has(SYMBOL_TARGETS[name]),
        `sys.symbol.${SYMBOL_TARGETS[name]} 在 SDK 符号清单中存在`);
    }
  }

  // 已在用的系统符号保持映射
  ok(SYMBOL_NAMES.has('play'), 'play 仍走 sys.symbol');
  ok(SYMBOL_NAMES.has('pause'), 'pause 仍走 sys.symbol');
  ok(SYMBOL_NAMES.has('close'), 'close 仍走 sys.symbol');

  // 兜底逻辑存在：未映射走 Path
  ok(iconSrc.indexOf('iconPath(this.name)') >= 0, '未映射图标走 Path 兜底');
  ok(iconSrc.indexOf("return p !== undefined ? p : ''") >= 0,
    '未知图标返回空串（Path 空 commands 不绘制、不抛异常）');
}

/* ═══════════ 2. emoji 必须已经清干净 ═══════════ */

{
  // 控制条与浮动按钮原本用的这几个字形
  const emojis = ['❙❙', '⏮', '⏭'];
  for (const e of emojis) {
    ok(rpSrc.indexOf(e) < 0, `ReaderPage 不得残留 emoji「${e}」`);
  }

  // 抓 aloudBarButton / aloudFab 两个 builder 的函数体，确认里面没有裸字形
  const fnBody = (marker) => {
    const i = rpSrc.indexOf(marker);
    if (i < 0) return '';
    return rpSrc.substring(i, i + 900);
  };
  const barBtn = fnBody('aloudBarButton(kind: string');
  const fab = fnBody('aloudFab() {');
  ok(barBtn.length > 100, '取到 aloudBarButton 函数体');
  ok(fab.length > 50, '取到 aloudFab 函数体');
  ok(barBtn.indexOf('HIcon(') >= 0, 'aloudBarButton 用 HIcon');
  ok(fab.indexOf('HIcon(') >= 0, 'aloudFab 用 HIcon');
  ok(barBtn.indexOf("'skip_previous'") >= 0, '上一段按钮用 skip_previous 图标');
  ok(barBtn.indexOf("'skip_next'") >= 0, '下一段按钮用 skip_next 图标');
  ok(barBtn.indexOf("'settings'") >= 0, '设置按钮用 settings 图标');
  ok(barBtn.indexOf('this.aloudPlaying') >= 0, '播放/暂停在 builder 内读状态（值参数不刷新）');
}

/* ═══════════ 3. 容器视觉规格：与底部菜单同一套 ═══════════ */

{
  // 容器宽度已抽到 ReaderBarAnchor.barWidth()（贴底栏 + 让位改造），
  // 用 .position({ x: this.aloudBarX() 反查容器起点，比匹配 width 字符串稳。
  const i = rpSrc.indexOf('.position({ x: this.aloudBarX(), y: this.aloudBarY() })');
  ok(i >= 0, '找到控制条容器');
  // 属性链写在 position 之前，往前取一段覆盖 width / 材质 / 底色 / 投影
  const container = rpSrc.substring(Math.max(0, i - 1200), i + 120);
  // 2026-12-06 复核：阅读器控制条在页面内容区，普通组件的 systemMaterial 在这里
  // 不生效（Material inactive: out of scope），必须**不**再挂材质，只保留半透明底色。
  ok(!/^\s*\.systemMaterial\(/m.test(container),
    '容器没有挂无效的 systemMaterial（内容区不在生效范围）');
  ok(container.indexOf('READER_BOTTOM_MENU') < 0, '不再引用 READER_BOTTOM_MENU 场景');
  ok(container.indexOf('HMOS_RADIUS_BUTTON') >= 0, '胶囊圆角与底栏一致');
  ok(container.indexOf('0.97') >= 0, '底色 0.97 半透明（低于 0.9 会透字重影）');
  ok(container.indexOf('radius: 20') >= 0, '投影规格与底栏一致');
  // x/y 已抽到 barAnchor().barX/barY，拖拽偏移在锚点方法里叠加
  ok(rpSrc.indexOf('return this.barAnchor().barX(this.menuVisible, this.aloudBarCollapsed, this.aloudBarOffsetX)') >= 0,
    '位置接入拖拽偏移');
}

/* ═══════════ 4. 拖拽：clamp + 补发 click 保护 ═══════════ */

{
  ok(rpSrc.indexOf('private clampAloudBar()') >= 0, '有 clampAloudBar 边界夹取');
  ok(rpSrc.indexOf('this.clampAloudBar()') >= 0, '拖拽结束时调用 clamp');

  const i = rpSrc.indexOf('aloudControlBar() {');
  const bar = rpSrc.substring(i, i + 2500); // 标题栏在最前面，2500 足够
  ok(bar.indexOf('PanGesture(') >= 0, '标题栏挂了拖拽手势');
  ok(bar.indexOf('onActionStart') >= 0 && bar.indexOf('onActionUpdate') >= 0
    && bar.indexOf('onActionEnd') >= 0 && bar.indexOf('onActionCancel') >= 0,
    '拖拽四个回调齐全（含 cancel，否则拖到一半被打断会丢位置）');
  ok(bar.indexOf('aloudBarDragEndAt') >= 0, '拖完忽略补发的 click');
  ok(bar.indexOf('drag_handle') >= 0, '标题栏有拖拽把手图标');
}

/* ═══════════ 5. 收纳：真的把中间控件藏掉 + 停止时复位 ═══════════ */

{
  ok(rpSrc.indexOf('@State private aloudBarCollapsed') >= 0, '有收纳状态');

  // 实测：收纳块开始 +948、定时面板 +5371、收口 +7518（相对函数起点）。
  // 2026-12-07 全站补 hoverEffect 后整体后移约 800 字符，窗口给到 9000，
  // 否则收口标记落在窗外会假报失败（这是断言窗口问题，不是代码回归）。
  const i = rpSrc.indexOf('aloudControlBar() {');
  const bar = rpSrc.substring(i, i + 9000);
  ok(bar.indexOf('if (!this.aloudBarCollapsed) {') >= 0, '收纳时整段隐藏中部控件');
  ok(bar.indexOf('} // end if (!aloudBarCollapsed)') >= 0, '收纳块有明确收口注释');

  // 收口必须在定时面板之后 —— 否则定时面板打开时收起控制条它还挂在外面
  const idxOpen = bar.indexOf('if (!this.aloudBarCollapsed) {');
  const idxSleep = bar.indexOf('if (this.sleepPanelVisible) {');
  const idxClose = bar.indexOf('} // end if (!aloudBarCollapsed)');
  ok(idxOpen >= 0 && idxSleep > idxOpen && idxClose > idxSleep,
    '收纳块范围必须覆盖到定时面板之后');

  ok(bar.indexOf("'expand_more'") >= 0 && bar.indexOf("'expand_less'") >= 0,
    '标题栏有收起/展开图标（随状态切换）');

  // 停止朗读复位
  const stop = rpSrc.substring(rpSrc.indexOf('private stopReadAloud()'),
    rpSrc.indexOf('private stopReadAloud()') + 900);
  ok(stop.indexOf('this.aloudBarCollapsed = false') >= 0, '停止朗读时复位收纳态');
  ok(stop.indexOf('this.aloudBarOffsetX = 0') >= 0, '停止朗读时复位横向偏移');
  ok(stop.indexOf('this.aloudBarOffsetY = 0') >= 0, '停止朗读时复位纵向偏移');
}

/* ═══════════ 6. 位置计算要考虑收纳态与拖拽偏移 ═══════════ */

{
  const i = rpSrc.indexOf('private aloudBarY(): number {');
  ok(i >= 0, '找到 aloudBarY');
  const y = rpSrc.substring(i, i + 700);
  ok(y.indexOf('aloudBarOffsetY') >= 0, 'y 计算叠加拖拽偏移');
  ok(y.indexOf('aloudBarCollapsed') >= 0, 'y 计算区分收纳态（高度不同）');

  const st = rpSrc.substring(rpSrc.indexOf('private aloudStatusText()'),
    rpSrc.indexOf('private aloudStatusText()') + 500);
  ok(st.indexOf('已暂停') >= 0, '暂停时状态文案不是「正在朗读」');
  ok(st.indexOf('toFixed(1)') >= 0, '收纳态显示倍速，便于确认在朗读');
}

/* ═══════════ 7. 尺寸常量集中管理 ═══════════ */

{
  ok(rpSrc.indexOf('const ALOUD_BTN_SIZE: number = 44;') >= 0, '按钮尺寸常量存在');
  ok(rpSrc.indexOf('const ALOUD_HEADER_BTN_SIZE: number = 32;') >= 0, '标题栏按钮尺寸常量存在');
  const i = rpSrc.indexOf('aloudBarButton(kind: string');
  const body = rpSrc.substring(i, i + 700);
  ok(body.indexOf('ALOUD_BTN_SIZE') >= 0, '按钮用常量而不是魔法数字');
}

/* ═══════════ 8. 点 FAB 必须三态切换：关→开、收缩→展开、展开→收缩 ═══════════ */

{
  // 收缩态下 aloudPanelOpen 仍为 true，只是 aloudBarCollapsed=true。
  // 不能对 panelOpen 取反（真机实测会把控制条整个关掉），
  // 但上一版「无条件展开」又丢掉了用户要的收起能力 —— 必须按三态分别处理。
  const fabClickStart = rpSrc.indexOf('.position({ x: this.fabX(), y: this.fabY() })');
  ok(fabClickStart >= 0, '找到 FAB 定位');
  const fabClick = rpSrc.substring(fabClickStart, fabClickStart + 1400);
  ok(fabClick.indexOf('if (!this.aloudPanelOpen)') >= 0, '关闭态分支存在');
  ok(fabClick.indexOf('else if (this.aloudBarCollapsed)') >= 0, '收缩态分支存在');
  ok(fabClick.indexOf('this.setAloudCollapsed(true)') >= 0, '展开态点 FAB 收成一条（走弹簧统一入口）');
  ok(fabClick.indexOf('this.setAloudCollapsed(false)') >= 0, '收缩态/关闭态点 FAB 展开（走弹簧统一入口）');
  ok(fabClick.indexOf('this.aloudPanelOpen = true') >= 0, '关闭态点 FAB 打开控制条');
  ok(fabClick.indexOf('this.shrinkDecision.reset()') >= 0, '点 FAB 清连翻计数');
  ok(fabClick.indexOf('this.aloudPanelOpen = !this.aloudPanelOpen') < 0,
    '不能退回取反式切换（收缩态会把控制条关掉）');
  ok(fabClick.indexOf('this.aloudPanelOpen = false') < 0,
    'FAB 不能直接关闭控制条（否则没有入口再打开）');
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
