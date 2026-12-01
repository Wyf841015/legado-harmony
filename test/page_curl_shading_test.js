/**
 * 仿真翻页着色模型断言测试
 *
 * 运行：node test/page_curl_shading_test.js
 *
 * 背景：
 *   仿真翻页「不理想」的根因不在几何（几何是照参考项目移植的），而在着色 ——
 *   原来折缝是 3px 硬描边、折起区是手拍 4 档亮度的平色块。
 *   改造后着色参数集中到 core/PageCurlShading.ets，标定值取自
 *   Peyilo/PageCurl-Core（MIT，legado 上游在用）的 MeshConstants / PenumbraBuilder。
 *
 * 这个测试守住三件容易改回去的事：
 *   1. 半影带的权重/位置就是库里的标定值，不能随手改数字；
 *   2. 柱面亮度必须「折缝最暗 → 滚轴顶点最亮 → 页角回中间」，方向不能反；
 *   3. 折线是 corner↔touch 的垂直平分线 —— corner 关于它的镜像点必须正好是 touch
 *      （柱面渐变的两个端点依赖这个性质）。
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
      return require(spec);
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

function near(actual, expected, tol, label) {
  ok(Math.abs(actual - expected) <= tol, label, `期望≈${expected}(±${tol})，实际 ${actual}`);
}

/* ═══════════ 载入被测模块 ═══════════ */

const S = loadEts(path.join(ETS, 'core/PageCurlShading.ets'));
const Shading = S.PageCurlShading;

/* ═══════════ 1. 标定值必须与 PageCurl-Core 一致 ═══════════ */

{
  eq(JSON.stringify(S.CURL_FADE_WEIGHTS), '[0.5,0.135,0]', 'FADE_WEIGHTS 与库一致');
  eq(JSON.stringify(S.CURL_FADE_STEPS), '[0.33,0.66,1]', 'FADE_STEPS 与库一致');
  near(S.CURL_SHADOW_MIN_RATIO, 0.4, 1e-9, 'SAMPLE_LIMIT_RATIO = 0.4');
  near(S.CURL_SHADOW_RAMP, 1.35, 1e-9, '强度放大幅度 = 1.35');
}

/* ═══════════ 2. clamp ═══════════ */

{
  eq(Shading.clamp(5, 0, 1), 1, 'clamp 上界');
  eq(Shading.clamp(-5, 0, 1), 0, 'clamp 下界');
  eq(Shading.clamp(0.5, 0, 1), 0.5, 'clamp 中间');
  eq(Shading.clamp(NaN, 0, 1), 0, 'clamp(NaN) 落到 lo，不返回 NaN');
  eq(Shading.clamp(Infinity, 0, 1), 1, 'clamp(Infinity) 落到 hi');
}

/* ═══════════ 3. 卷曲半径与扩散半径 ═══════════ */

{
  near(Shading.rollRadius(200), 100, 1e-9, '半径 = |corner−touch|/2');
  eq(Shading.rollRadius(0), S.CURL_MIN_ROLL_RADIUS, '距离 0 → 取下限');
  eq(Shading.rollRadius(-10), S.CURL_MIN_ROLL_RADIUS, '负距离 → 取下限');
  eq(Shading.rollRadius(NaN), S.CURL_MIN_ROLL_RADIUS, 'NaN → 取下限');

  // R*(0.3R+30)/(R+50)：R=100 → 100*60/150 = 40
  near(Shading.spreadRadius(100), 40, 1e-9, '扩散半径 R=100 → 40');
  // R=50 → 50*(15+30)/100 = 22.5
  near(Shading.spreadRadius(50), 22.5, 1e-9, '扩散半径 R=50 → 22.5');
  // 半径越大，扩散占半径的比例越接近 0.3
  // 比值随 R 增大收敛到 0.3：R=1000 时是 0.314，R=100000 才到 0.3002
  near(Shading.spreadRadius(100000) / 100000, 0.3, 0.001, '极大半径时扩散趋近 0.3R');
  ok(Shading.spreadRadius(100000) / 100000 < Shading.spreadRadius(1000) / 1000,
    '半径越大，扩散占半径的比例越接近 0.3');
  ok(Shading.spreadRadius(200) > Shading.spreadRadius(100), '扩散半径随卷曲半径单调增');
}

/* ═══════════ 4. 阴影强度按进度渐强（0.4 → 1.0） ═══════════ */

{
  eq(Shading.shadowIntensity(0), 0.4, '进度 0 → 下限 0.4');
  eq(Shading.shadowIntensity(1), 1, '进度 1 → 1.0');
  near(Shading.shadowIntensity(0.5), 0.675, 1e-9, '进度 0.5 → 0.675');
  eq(Shading.shadowIntensity(-1), 0.4, '负进度钳到 0.4');
  eq(Shading.shadowIntensity(2), 1, '超界进度钳到 1');
  // 进度 0.6 → shade=0.81，仍在渐变段；0.8 → 1.08 已饱和
  near(Shading.shadowIntensity(0.6), 0.81, 1e-9, '进度 0.6 → 0.81');
  eq(Shading.shadowIntensity(0.8), 1, '进度 0.8 已饱和到 1.0');
  ok(Shading.shadowIntensity(0.3) < Shading.shadowIntensity(0.9), '强度随进度单调增');
}

/* ═══════════ 5. 半影带 ═══════════ */

{
  const bands = Shading.shadowBands(200, 1);
  eq(bands.length, 2, '只返回权重>0 的两条带（第三条权重 0 是外边界）');
  const spread = Shading.spreadRadius(100); // 40
  near(bands[0].offset, 0.33 * spread, 1e-9, '第一带位置 = 0.33×扩散半径');
  near(bands[1].offset, 0.66 * spread, 1e-9, '第二带位置 = 0.66×扩散半径');
  near(bands[0].alpha, 0.5, 1e-9, '进度 1 时第一带不透明度 = 0.5');
  near(bands[1].alpha, 0.135, 1e-9, '进度 1 时第二带不透明度 = 0.135');
  ok(bands[0].alpha > bands[1].alpha, '近折线的一带更实');
  ok(bands[0].offset < bands[1].offset, '近折线的一带更窄');

  // 进度 0：整体更淡（0.4 倍）
  const faint = Shading.shadowBands(200, 0);
  near(faint[0].alpha, 0.5 * 0.4, 1e-9, '进度 0 时第一带 = 0.5×0.4');
  ok(faint[0].offset === bands[0].offset, '位置与进度无关，只有浓度变');

  // 收尾淡出把浓度压到 0
  const gone = Shading.shadowBands(200, 1, 0);
  eq(gone[0].alpha, 0, '淡出系数 0 → 不透明度 0');
  const half = Shading.shadowBands(200, 1, 0.5);
  near(half[0].alpha, 0.25, 1e-9, '淡出 0.5 → 不透明度减半');

  // 退化输入不炸
  const degenerate = Shading.shadowBands(0, 0.5);
  ok(degenerate.length === 2, '距离 0 也返回 2 条带（不崩）');
  ok(degenerate[0].offset >= 0, '距离 0 时位置非负');
}

/* ═══════════ 6. 柱面光照：方向不能反 ═══════════ */

{
  const luma0 = Shading.cylinderLuma(0);      // 折缝
  const lumaMid = Shading.cylinderLuma(0.5);  // 滚轴顶点
  const luma1 = Shading.cylinderLuma(1);      // 页角

  near(luma0, -0.40, 1e-6, '折缝 t=0 → −0.40（最暗）');
  // 0.55 - 0.30*cos(π/4) - 0.10 = 0.55 - 0.212132 - 0.10
  near(lumaMid, 0.237868, 1e-6, '滚轴顶点 t=0.5 → 约 +0.238（最亮）');
  near(luma1, -0.10, 1e-6, '页角 t=1 → −0.10（略暗回中性）');

  ok(luma0 < lumaMid, '折缝必须比滚轴顶点暗（方向反了就是「平板色块」）');
  ok(luma1 < lumaMid, '页角也略暗于顶点');
  ok(luma0 < luma1, '折缝是整条曲线的最暗处');
  ok(luma0 < 0 && luma1 < 0 && lumaMid > 0, '折缝压暗、顶点提亮、页角微暗');

  // 越界钳制
  near(Shading.cylinderLuma(-1), luma0, 1e-9, 't<0 钳到 t=0');
  near(Shading.cylinderLuma(2), luma1, 1e-9, 't>1 钳到 t=1');

  // 全部取值落在 [-1, 1]
  let inRange = true;
  for (let i = 0; i <= 100; i++) {
    const v = Shading.cylinderLuma(i / 100);
    if (!(v >= -1 && v <= 1)) {
      inRange = false;
      break;
    }
  }
  ok(inRange, '所有采样值都在 −1..1');

  // 顶点位置在 t≈0.6 附近（sin(2θ) 主导）
  let bestT = 0;
  let bestV = -2;
  for (let i = 0; i <= 100; i++) {
    const v = Shading.cylinderLuma(i / 100);
    if (v > bestV) {
      bestV = v;
      bestT = i / 100;
    }
  }
  ok(bestT > 0.45 && bestT < 0.75, '最亮处落在滚轴顶点区段（0.45..0.75）', String(bestT));
}

/* ═══════════ 7. 渐变采样档 ═══════════ */

{
  const stops = Shading.cylinderStops(6);
  eq(stops.length, 6, '默认 6 档');
  eq(stops[0].offset, 0, '首档 offset=0');
  eq(stops[5].offset, 1, '末档 offset=1');
  ok(stops.every((s) => Number.isFinite(s.luma)), '所有档位亮度有限');
  // count 太小时至少 2 档（渐变的两个端点）
  eq(Shading.cylinderStops(0).length, 2, 'count=0 也保底 2 档');
  eq(Shading.cylinderStops(1).length, 2, 'count=1 也保底 2 档');
  // 单调递增 offset
  const increasing = stops.every((s, i) => i === 0 || s.offset > stops[i - 1].offset);
  ok(increasing, 'offset 单调递增（Canvas 渐变要求）');
}

/* ═══════════ 8. 折线基：垂直平分线的性质 ═══════════ */

{
  // corner=(0,0) touch=(100,0) → 折线是 x=50 的竖线，法向 (1,0)
  const b = Shading.foldBasis(0, 0, 100, 0);
  ok(b !== null, 'foldBasis 非空');
  near(b.normalX, 1, 1e-9, '法向 x=1');
  near(b.normalY, 0, 1e-9, '法向 y=0');
  near(b.pivotX, 50, 1e-9, '折线中点 x=50');
  near(b.pivotY, 0, 1e-9, '折线中点 y=0');

  // 有符号距离：touch 侧为正，corner 侧为负
  const atTouch = Shading.foldSignedDistance(b, 100, 0);
  const atCorner = Shading.foldSignedDistance(b, 0, 0);
  const onFold = Shading.foldSignedDistance(b, 50, 37);
  near(atTouch, 50, 1e-9, 'touch 侧距离 +50');
  near(atCorner, -50, 1e-9, 'corner 侧距离 −50');
  near(onFold, 0, 1e-9, '折线上任意点距离为 0');

  // **关键性质**：corner 关于折线的镜像点必须正好是 touch
  // （柱面渐变的两个端点就是这个性质推出来的）
  const mirrorX = 2 * b.pivotX - 0;
  const mirrorY = 2 * b.pivotY - 0;
  near(mirrorX, 100, 1e-9, 'corner 的镜像 x = touch x');
  near(mirrorY, 0, 1e-9, 'corner 的镜像 y = touch y');
  near(Shading.foldSignedDistance(b, mirrorX, mirrorY), atTouch, 1e-9,
    '镜像点与 touch 在折线同侧同距');

  // 退化：两点重合
  eq(Shading.foldBasis(10, 10, 10, 10), null, 'corner 与 touch 重合 → null');
  eq(Shading.foldBasis(10, 10, 10.0005, 10), null, '距离过近 → null');
  eq(Shading.foldSignedDistance(null, 5, 5), 0, 'basis=null 时距离为 0（不崩）');

  // 斜向也成立
  const b2 = Shading.foldBasis(0, 0, 30, 40); // 长度 50
  near(b2.normalX, 0.6, 1e-9, '斜向法向 x=0.6');
  near(b2.normalY, 0.8, 1e-9, '斜向法向 y=0.8');
  near(Shading.foldSignedDistance(b2, 30, 40), 25, 1e-9, '斜向 touch 侧距离 = 半长');
  near(Shading.foldSignedDistance(b2, 0, 0), -25, 1e-9, '斜向 corner 侧距离 = −半长');
}

/* ═══════════ 9. 进度与收尾淡出 ═══════════ */

{
  eq(Shading.turnProgress(100, 100, 100, 100, 300), 0, '刚起步（跨度 0）→ 进度 0');
  near(Shading.turnProgress(0, 0, 300, 0, 300), 1, 1e-9, '跨度 = 页宽 → 进度 1');
  near(Shading.turnProgress(150, 0, 300, 0, 300), 0.5, 1e-9, '跨度 = 半页宽 → 进度 0.5');
  eq(Shading.turnProgress(0, 0, 300, 0, 0), 0, '页宽 0 → 进度 0（不崩）');
  near(Shading.turnProgress(-300, 0, 300, 0, 300), 1, 1e-9, '超界钳到 1');

  // 淡出：前 88% 行程完全不淡出，最后 12% 线性到 0
  eq(Shading.edgeFade(0, 300), 1, '跨度 0 → 不淡出');
  eq(Shading.edgeFade(264, 300), 1, '跨度 0.88 页宽 → 刚开始淡出');
  near(Shading.edgeFade(282, 300), 0.5, 1e-9, '跨度 0.94 页宽 → 淡出一半');
  eq(Shading.edgeFade(300, 300), 0, '跨度 = 页宽 → 完全淡出');
  eq(Shading.edgeFade(400, 300), 0, '超出页宽 → 完全淡出');
  eq(Shading.edgeFade(100, 0), 0, '页宽 0 → 0（不崩）');
  ok(Shading.edgeFade(290, 300) < Shading.edgeFade(280, 300), '淡出单调递减');
}

/* ═══════════ 10. 静态核对：渲染层真的用上了这些函数 ═══════════ */

{
  const ov = fs.readFileSync(path.join(ETS, 'ui/PageCurlOverlay.ets'), 'utf8');
  ok(ov.indexOf('PageCurlShading.shadowBands') >= 0, '渲染层调用 shadowBands');
  ok(ov.indexOf('PageCurlShading.cylinderStops') >= 0, '渲染层调用 cylinderStops');
  ok(ov.indexOf('PageCurlShading.edgeFade') >= 0, '渲染层调用 edgeFade');
  ok(ov.indexOf('PageCurlShading.turnProgress') >= 0, '渲染层调用 turnProgress');
  // 旧的硬切守卫必须消失（那是「折到头整层啪地消失」的根因）
  ok(ov.indexOf('>= w - 2') < 0, '旧的硬切守卫已移除');
  // 旧的单根 3px 硬描边必须消失
  ok(ov.indexOf('lineWidth = 3') < 0, '旧的 3px 硬描边已移除');
  // 柱面渐变端点必须用「折线中点 → corner」这条轴
  ok(ov.indexOf('(f.corner.x + f.touch.x) / 2') >= 0, '柱面轴取折线中点');
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
