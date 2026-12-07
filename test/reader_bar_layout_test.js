/**
 * 阅读页底部栏收缩与朗读条锚点测试
 *
 * 运行：node test/reader_bar_layout_test.js
 *
 * 背景：
 *   对齐 lxmusic-harmony 的「滚动 → 两排↔单排 + 左右跟手」，但本项目手写等价：
 *   · lxmusic 用 onScrollFrameBegin 的增量（阈值 2vp），本项目真分页下
 *     onScroll 已不是可靠位置信号，改用 pageIndex 连续变化。
 *   · lxmusic 用 HDS adaptToHandedness 调整位置，本项目没有 @kit.UIDesignKit，
 *     改为「朗读条贴底栏 + 菜单展开让位」，保留用户拖拽与 clamp。
 *
 *   这两块逻辑都抽在 core/ReaderBarLayout.ets，Node 可直接跑，不需要真机。
 */
'use strict';

const __ROOT = require('path').join(__dirname, '..');
const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';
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
      return new Proxy({}, { get: () => (v) => ({ __res: v }) });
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

const L = loadEts(path.join(ETS, 'core/ReaderBarLayout.ets'));

/* ═══════════ 1. 翻页收缩决策 ═══════════ */

{
  const d = new L.ReaderShrinkDecision();
  eq(d.onPageChanged(0, false), false, '首次喂页不触发收缩（无基准）');
  eq(d.onPageChanged(1, false), false, '向后翻 1 页未达阈值');
  eq(d.runLength, 1, '连翻计数为 1');
  eq(d.onPageChanged(2, false), true, '向后连翻 2 页触发收缩');
  eq(d.runLength, 2, '连翻计数为 2');
}

{
  const d = new L.ReaderShrinkDecision();
  d.onPageChanged(5, false);
  eq(d.onPageChanged(6, false), false, '向后 1 页');
  eq(d.onPageChanged(5, false), false, '反向翻页重置计数，不触发');
  eq(d.runLength, 1, '反向后计数重置为 1');
  eq(d.direction, -1, '方向变为向前');
  eq(d.onPageChanged(4, false), true, '同向再翻 1 页累计到 2，触发');
}

{
  const d = new L.ReaderShrinkDecision();
  d.onPageChanged(0, true);
  eq(d.onPageChanged(1, true), false, '宽屏不联动收缩');
  eq(d.onPageChanged(2, true), false, '宽屏连续翻页也不收缩');
  eq(d.runLength, 0, '宽屏下计数保持清零');
}

{
  const d = new L.ReaderShrinkDecision();
  d.onPageChanged(10, false);
  d.onPageChanged(11, false);
  d.reset();
  eq(d.runLength, 0, 'reset 清零连翻计数');
  eq(d.onPageChanged(12, false), false, 'reset 后重新从 1 开始');
  eq(d.onPageChanged(13, false), true, 'reset 后再连翻 2 页触发');
}

{
  const d = new L.ReaderShrinkDecision();
  d.onPageChanged(3, false);
  eq(d.onPageChanged(3, false), false, '同页（无变化）不计数');
  eq(d.runLength, 0, '同页不改变计数');
}

/* ═══════════ 2. 朗读条锚点 ═══════════ */

const a = new L.ReaderBarAnchor(1260, 2844, 8, 24, 84);

eq(a.fabX(0), 1260 - 16 - 56, 'FAB 贴右边');
eq(a.fabX(20), 1260 - 16 - 56 + 20, 'FAB x 叠加拖拽偏移');

{
  // 菜单收起：底栏只留信息条 24 + navInset 8
  const base = 2844 - 8 - 24 - 56 - 12;
  eq(a.fabY(false, 0), base, 'FAB 贴信息条上沿');
  eq(a.fabY(false, -100), base - 100, 'FAB y 叠加拖拽偏移');
  // 菜单展开：让出整个面板（84 + 8）
  const baseMenu = 2844 - 8 - 84 - 56 - 12;
  ok(a.fabY(true, 0) < a.fabY(false, 0), '菜单展开时 FAB 上移让位');
  eq(a.fabY(true, 0), baseMenu, '菜单展开让出完整面板高度');
}

eq(a.barWidth(), 1260 - 32, '朗读条宽度两侧留边');
eq(a.barHeight(true, false), 56, '收纳态高度 56');
eq(a.barHeight(false, false), 250, '展开态高度 250');
eq(a.barHeight(false, true), 300, '展开 + 定时面板高度 300');

eq(a.barX(false, false, 0), 16, '菜单收起时贴左');
eq(a.barX(true, true, 0), 16, '菜单展开但控制条收纳时不让位');
eq(a.barX(true, false, 0), 16 + 16, '菜单展开且控制条展开时右移让位');
eq(a.barX(true, false, 5), 16 + 16 + 5, '让位叠加拖拽偏移');

{
  const fab = a.fabY(false, 0);
  const bar = a.barY(false, false, false, 0, 0);
  ok(bar < fab, '默认放 FAB 上方');
  eq(bar, fab - 250 - 12, '朗读条 y = FAB - 高度 - 间距');
  eq(a.barY(false, false, false, 0, 20), bar + 20, '朗读条 y 叠加拖拽偏移');
}

{
  // FAB 被拖到接近顶部：上方空间不足（< 250+24），改放下方
  const farUp = -(a.fabY(false, 0) - 100);
  const y = a.barY(false, false, false, farUp, 0);
  const fab = a.fabY(false, farUp);
  ok(fab === 100, 'FAB 已拖到接近顶部');
  ok(y > fab, '上方空间不够时挪到 FAB 下方');
}

{
  // 窄屏：菜单展开让位后 FAB 仍在屏内
  const narrow = new L.ReaderBarAnchor(360, 800, 6, 24, 84);
  ok(narrow.fabY(true, 0) > 0, '窄屏菜单展开时 FAB 不出屏');
  ok(narrow.barY(true, true, false, 0, 0) > 0, '窄屏收纳条不出屏');
}

/* ═══════════ 2.5 折叠屏半折：上内容 / 下操作 ═══════════ */

{
  // 半折窗口：高度腰斩（典型 ~400vp），信息条不再留给正文
  const half = new L.ReaderBarAnchor(700, 400, 0, 24, 84, true);
  const normal = new L.ReaderBarAnchor(700, 400, 0, 24, 84, false);

  ok(normal.fabY(false, 0) < half.fabY(false, 0),
    '半折时 FAB 比常规更贴底（信息条不再占位）');
  ok(half.fabY(false, 0) + 56 <= 400,
    '半折 FAB 仍在窗口内');

  // 菜单展开：半折面板不得超过窗口一半，否则正文被吃光
  const halfFabOpen = half.fabY(true, 0);
  ok(halfFabOpen > 400 * 0.35,
    `半折菜单展开后正文仍有空间（FAB y=${halfFabOpen}）`);

  // 极矮窗口：面板压缩后 FAB 不能跑出屏幕
  const tiny = new L.ReaderBarAnchor(700, 240, 0, 24, 200, true);
  ok(tiny.fabY(true, 0) > 0, '极矮半折窗口菜单展开时 FAB 不出屏');
}

/* ═══════════ 3. 与 ReaderPage 接线一致性（静态断言） ═══════════ */

{
  const rp = fs.readFileSync(path.join(ETS, 'pages/ReaderPage.ets'), 'utf8');
  ok(rp.includes("@Watch('onPageIndexChanged') private pageIndex"), 'pageIndex 挂了 @Watch 收缩监听');
  ok(rp.includes('shrinkDecision.onPageChanged(this.pageIndex, wide)'), '翻页喂给收缩决策');
  ok(rp.includes('this.barAnchor().fabY(this.menuVisible, this.fabOffsetY)'), 'FAB 锚点走新类');
  ok(rp.includes('this.barAnchor().barY('), '朗读条锚点走新类');
  ok(rp.includes('private isHalfFolded(): boolean'), 'ReaderPage 有半折判定');
  ok(rp.includes('this.isHalfFolded());'), '锚点构造传入半折标志');
  ok(rp.includes("BP_FOLD, BpFold"), '折叠态订阅已接入');
  ok(rp.includes('position({ x: this.aloudBarX(), y: this.aloudBarY() })'), '控制条 position 用新锚点');
  ok(rp.includes('const minY: number = 60 - baseY;'), 'clampFab 改为相对贴底栏初始位置');
  ok(!rp.includes('height * 0.62 + this.fabOffsetY'), '旧的 height*0.62 锚点已移除');
  ok(!rp.includes('position({ x: 16 + this.aloudBarOffsetX'), '旧的固定 x=16 已移除');
}

console.log(`\n═════ ${pass} 通过 / ${fail} 失败 ═════`);
process.exit(fail > 0 ? 1 : 0);
