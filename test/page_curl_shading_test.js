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
  // 归一化基准是对角线 hypot(w,h)，不是页宽
  near(Shading.maxSpan(300, 400), 500, 1e-9, 'maxSpan = 对角线长度');
  eq(Shading.maxSpan(0, 0), 0, 'maxSpan(0,0) = 0');
  eq(Shading.maxSpan(NaN, 100), 100, 'maxSpan 对 NaN 维度按 0 处理');

  eq(Shading.turnProgress(100, 100, 100, 100, 500), 0, '刚起步（跨度 0）→ 进度 0');
  near(Shading.turnProgress(0, 0, 500, 500, 500), 1, 1e-9, '跨度 = maxSpan → 进度 1');
  near(Shading.turnProgress(500, 250, 500, 500, 500), 0.5, 1e-9, '跨度 = 半 maxSpan → 进度 0.5');
  eq(Shading.turnProgress(0, 0, 300, 0, 0), 0, 'maxSpan=0 → 进度 0（不崩）');
  near(Shading.turnProgress(-500, -500, 500, 500, 500), 1, 1e-9, '超界钳到 1');

  // 淡出：前 88% 对角线行程完全不淡出，最后 12% 线性到 0
  const D = Shading.maxSpan(300, 400); // 500
  eq(Shading.edgeFade(0, D), 1, '跨度 0 → 不淡出');
  eq(Shading.edgeFade(0.88 * D, D), 1, '跨度 0.88 maxSpan → 刚开始淡出');
  near(Shading.edgeFade(0.94 * D, D), 0.5, 1e-9, '跨度 0.94 maxSpan → 淡出一半');
  eq(Shading.edgeFade(D, D), 0, '跨度 = maxSpan → 完全淡出');
  eq(Shading.edgeFade(D * 1.2, D), 0, '超出 maxSpan → 完全淡出');
  eq(Shading.edgeFade(100, 0), 0, 'maxSpan=0 → 0（不崩）');
  ok(Shading.edgeFade(0.96 * D, D) < Shading.edgeFade(0.93 * D, D), '淡出单调递减');

  // **回归**：横向拖到页边（跨度 = 页宽 300）时绝不能淡出 ——
  // 最早那版用页宽归一，跨度一到页宽就 fade=0，折页在拖拽中途直接消失
  eq(Shading.edgeFade(300, D), 1, '跨度 = 页宽时仍不淡出（用页宽归一会在此淡没）');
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

/* ═══════════ 11. 收尾终点：折线必须是「右上 ↔ 左下」对角线 ═══════════ */

{
  const Geo = loadEts(path.join(ETS, 'core/PageCurlGeometry.ets')).PageCurlGeometry;
  const W = 400;
  const H = 800;

  // 取消 → 触点退回页角本身（corner 与 touch 重合，折页收没）
  const cancelF = Geo.settledTouch(true, false, W, H);
  eq(cancelF.x, W, '取消（前翻）：触点 x 回到页角');
  eq(cancelF.y, H, '取消（前翻）：触点 y 回到页角');
  const cancelB = Geo.settledTouch(false, false, W, H);
  eq(cancelB.x, 0, '取消（回翻）：触点 x 回到页角');

  // 提交 → 触点 = 页角关于「右上↔左下」对角线的镜像，落在页面左侧外
  // 折线上端从右上角再向左收进 inset = W × 0.15
  const INSET = W * 0.15; // 60
  const end = Geo.settledTouch(true, true, W, H);
  near(end.x, -277.6072, 1e-3, '提交终点 x = 关于 (W−inset,0)-(0,H) 的镜像 x');
  near(end.y, 512.0170, 1e-3, '提交终点 y = 镜像 y');
  ok(end.x < 0, '提交终点 x 落在页面外（几何支持页外触点）');

  // 回翻对称：页角 (0,H) 关于 (inset,0)-(W,H) 的镜像
  const endB = Geo.settledTouch(false, true, W, H);
  near(endB.x, 677.6072, 1e-3, '回翻提交终点 x = 关于 (inset,0)-(W,H) 的镜像 x');
  near(endB.y, 512.0170, 1e-3, '回翻提交终点 y = 镜像 y');

  // mirrorAboutLine 本身
  // 镜像轴 x+y=1；线上点 (1,0) 镜像后不动，(0,0) 镜像到 (1,1)
  const m1 = Geo.mirrorAboutLine(1, 0, 1, 0, 0, 1);
  near(m1.x, 1, 1e-9, '镜像：线**上**的点不动 x');
  near(m1.y, 0, 1e-9, '镜像：线**上**的点不动 y');
  const m0 = Geo.mirrorAboutLine(0, 0, 1, 0, 0, 1);
  near(m0.x, 1, 1e-9, '镜像：(0,0) 关于 x+y=1 → x=1');
  near(m0.y, 1, 1e-9, '镜像：(0,0) 关于 x+y=1 → y=1');
  const m2 = Geo.mirrorAboutLine(10, 0, 0, 0, 0, 1); // 关于 y 轴
  near(m2.x, -10, 1e-9, '关于 y 轴镜像 x 取反');
  near(m2.y, 0, 1e-9, '关于 y 轴镜像 y 不变');
  const m3 = Geo.mirrorAboutLine(5, 5, 0, 0, 0, 0); // 退化线
  eq(m3.x, 5, '退化直线时原样返回 x');
  eq(m3.y, 5, '退化直线时原样返回 y');

  // 终点帧：页角 (W,H) 底角 + 上面求出的触点
  const b = Shading.foldBasis(W, H, end.x, end.y);
  ok(b !== null, '对角终点下 foldBasis 非空');

  // 折线必须精确穿过 右上角(W,0) 与 左下角(0,H)
  near(Shading.foldSignedDistance(b, W - INSET, 0), 0, 1e-9,
    '折线穿过上端 (W−inset, 0) —— 顶部从右上角再向左收进一点');
  near(Shading.foldSignedDistance(b, 0, H), 0, 1e-9, '折线仍穿过左下角 (0,H) —— 「底部卷到左边」');
  ok(Math.abs(Shading.foldSignedDistance(b, W, 0)) > 1,
    '右上角已不在折线上（上端左移后它在折起侧更深处）');
  // 页角本身在折起侧，对侧顶角在平铺侧
  ok(Shading.foldSignedDistance(b, W, H) < 0, '页角 (W,H) 在折起侧');
  ok(Shading.foldSignedDistance(b, 0, 0) > 0, '左上角在平铺侧');

  // 折起面积必须约等于半页 —— 用半平面裁剪页面矩形后算面积
  function peeledFraction(cx, cy, tx, ty, w, h) {
    const basis = Shading.foldBasis(cx, cy, tx, ty);
    let poly = [[0, 0], [w, 0], [w, h], [0, h]];
    const out = [];
    for (let i = 0; i < poly.length; i++) {
      const A = poly[i];
      const B = poly[(i + 1) % poly.length];
      const da = Shading.foldSignedDistance(basis, A[0], A[1]);
      const db = Shading.foldSignedDistance(basis, B[0], B[1]);
      if (da < 0) out.push(A);
      if ((da < 0) !== (db < 0)) {
        const t = da / (da - db);
        out.push([A[0] + t * (B[0] - A[0]), A[1] + t * (B[1] - A[1])]);
      }
    }
    if (out.length < 3) return 0;
    let acc = 0;
    for (let i = 0; i < out.length; i++) {
      const a = out[i];
      const c = out[(i + 1) % out.length];
      acc += a[0] * c[1] - c[0] * a[1];
    }
    return Math.abs(acc) / 2 / (w * h);
  }

  // 上端左移后折起面积 = (W + inset) / (2W) = (1+0.15)/2 = 57.5%
  near(peeledFraction(W, H, end.x, end.y, W, H), 0.575, 1e-6,
    '终点折起 = 57.5%（比半页多一点，顶部带起更多）');
  ok(peeledFraction(W, H, end.x, end.y, W, H) > 0.5, '折起量必须大于半页');
  // 对照：旧终点（触点停在下边、折线竖直）也是半页，但顶部完全不参与
  near(peeledFraction(W, H, 0, H, W, H), 0.5, 1e-9, '旧终点（竖折线）面积同样是半页');
  // 旧终点（触点停在下边）→ 折线是竖线 x=W/2，法是 (-1,0)
  const oldBasis = Shading.foldBasis(W, H, 0, H);
  near(oldBasis.normalY, 0, 1e-9, '旧终点：折线是竖线（法向 y=0）');
  near(Shading.foldSignedDistance(oldBasis, W, 0), -(W / 2), 1e-9,
    '旧终点：右上角在折起侧，但折线**并不经过**它');
  // 新旧都折半页，真正的差别是折线朝向：竖线 → 对角线
  ok(Math.abs(Shading.foldSignedDistance(oldBasis, W, 0)) > 1,
    '旧折线离右上角很远（顶部感受不到折角）');
  const newTopRight = Shading.foldSignedDistance(Shading.foldBasis(W, H, end.x, end.y), W, 0);
  ok(newTopRight < 0, '新终点下右上角落在折起侧（顶部整块被带起来）');
  void newTopRight;

  // 回翻方向对称
  const back = Shading.foldBasis(0, H, endB.x, endB.y);
  near(Shading.foldSignedDistance(back, INSET, 0), 0, 1e-9, '回翻：折线上端内收至 (inset,0)');
  near(Shading.foldSignedDistance(back, W, H), 0, 1e-9, '回翻：折线穿过右下角');
  near(peeledFraction(0, H, endB.x, endB.y, W, H), 0.575, 1e-6, '回翻：折起同样是 57.5%');

  // **关键**：以收尾目标跨度做基准时，终点处 fade 必须正好归零 ——
  // 否则折到终点整层还亮着，commitTurn 那一刻会「啪」地消失
  const targetSpan = Math.hypot(end.x - W, end.y - H);
  near(targetSpan, 736.2647, 1e-3, '400×800 收尾目标跨度 ≈ 736.3（不是对角线 894.4）');
  eq(Shading.edgeFade(targetSpan, targetSpan), 0, '终点处 fade = 0，与 commitTurn 无缝衔接');
  eq(Shading.edgeFade(targetSpan * 0.5, targetSpan), 1, '终点跨度一半处仍不淡出');
  // 用对角线当归一化基准的话，终点 fade 会停在 1（旧 bug）
  ok(Shading.edgeFade(targetSpan, Shading.maxSpan(W, H)) === 1,
    '若用对角线归一，终点 fade 停在 1 —— 这正是必须用目标跨度的原因');

  // 收尾时长按二维位移 / 对角线折算
  const D2 = Shading.maxSpan(W, H); // ≈894
  eq(Geo.settleDurationForTravel(0, D2), 0, '位移 0 → 时长 0');
  eq(Geo.settleDurationForTravel(D2, D2), 360, '走满对角线 → 基准时长 360ms');
  eq(Geo.settleDurationForTravel(D2 / 2, D2), 180, '走半条对角线 → 180ms');
  eq(Geo.settleDurationForTravel(1, D2), 90, '极小位移 → 保底 25%（90ms）');
  eq(Geo.settleDurationForTravel(100, 0), 0, '对角线为 0 → 0（不崩）');
  ok(Geo.settleDurationForTravel(D2, D2) > Geo.settleDurationForTravel(200, D2),
    '对角扫过比只走 x 更久 —— 这就是「时长不能用 x 距离算」的原因');
}

/* ═══════════ 12. 静态核对：收尾真的把 y 送顶边 ═══════════ */

{
  const rp = fs.readFileSync(path.join(ETS, 'pages/ReaderPage.ets'), 'utf8');
  ok(rp.indexOf('PageCurlGeometry.settledTouch(') >= 0,
    'settleCurl 用 settledTouch 求终点（镜像解，不是猜一个角）');
  ok(rp.indexOf('this.curlTouchY = targetY') >= 0, '收尾回调把 y 写到 targetY（不再写回页角）');
  ok(rp.indexOf('settleDurationForTravel') >= 0, '时长用二维位移折算');
  ok(rp.indexOf('computeCurlMaxSpan') >= 0, '起手时算收尾目标跨度');
  ok(rp.indexOf('maxSpan: this.curlMaxSpan') >= 0, '目标跨度传给折页层');
  ok(rp.indexOf('this.curlTouchY = this.curlCornerY;') < 0,
    '旧的「y 写回页角」已移除（那会让折线永远是竖的）');
}

/* ═══════════ 13. 位置感应：同进度下不同起手位置参数不同 ═══════════ */

{
  const top = Shading.rollRadius(200, 0);
  const mid = Shading.rollRadius(200, 0.5);
  const bottom = Shading.rollRadius(200, 1);
  near(mid, 100, 1e-9, '默认 0.5 保持旧半径 100（老调用方零回归）');
  ok(top < mid && mid < bottom, '起手越靠下卷轴越松：半径随纵向位置单调增');

  ok(Shading.shadowIntensity(0.5, 0) < Shading.shadowIntensity(0.5, 0.5),
    '同进度下上方起手投影更淡');
  ok(Shading.shadowIntensity(0.5, 0.5) < Shading.shadowIntensity(0.5, 1),
    '同进度下下方起手投影更实');
  const bandsTop = Shading.shadowBands(200, 1, 1, 0);
  const bandsBottom = Shading.shadowBands(200, 1, 1, 1);
  ok(bandsBottom[0].offset > bandsTop[0].offset, '下方起手半影带更宽');

  const flat = Shading.cylinderLuma(0.5, 0);
  const tilted = Shading.cylinderLuma(0.5, 1);
  near(flat, 0.237868, 1e-6, 'tilt=0 保持旧柱面亮度');
  ok(Math.abs(tilted) < Math.abs(flat), '斜捏时柱面明暗对比减弱');
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
