#!/usr/bin/env python3
"""生成仿真翻页对比页：本项目 PageCurlGeometry vs bookfx PaperPoint。

不进生产代码，只是可视化测试工具。sets 相同触点/页角，左右并排看效果。
用法：python3 tools/gen_page_curl_compare.py && 浏览器打开 tools/page-curl-compare.html
"""
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
geo_js = Path('/tmp/PageCurlGeometry.browser.js').read_text(encoding='utf-8')

HTML = r'''<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>仿真翻页对比 · 本项目 vs bookfx</title>
<style>
  body { margin:0; background:#0e1117; color:#e6edf3; font-family:system-ui,-apple-system,"PingFang SC",sans-serif; }
  header { padding:18px 22px 8px; }
  h1 { font-size:19px; margin:0 0 6px; }
  .hint { color:#8b949e; font-size:13px; line-height:1.6; }
  .bar { padding:14px 22px; display:flex; align-items:center; gap:14px; flex-wrap:wrap; }
  input[type=range] { width:min(420px,60vw); accent-color:#58a6ff; }
  button { background:#1f6feb; color:#fff; border:0; border-radius:6px; padding:7px 14px; cursor:pointer; font-size:13px; }
  .wrap { display:flex; gap:18px; padding:6px 22px 22px; flex-wrap:wrap; }
  .panel { background:#161b22; border:1px solid #30363d; border-radius:10px; padding:12px; }
  .panel h2 { font-size:14px; margin:0 0 8px; color:#58a6ff; font-weight:600; }
  .panel small { display:block; color:#8b949e; margin:8px 0 0; font-size:12px; line-height:1.5; }
  canvas { background:#f5f0e6; border-radius:4px; display:block; }
</style>
</head>
<body>
<header>
  <h1>仿真翻页对比：本项目 PageCurlGeometry vs bookfx PaperPoint</h1>
  <div class="hint">同一页内容、同一触点位置。拖动滑块或点「自动播放」对比折痕形状、阴影和背面效果。</div>
</header>
<div class="bar">
  <input type="range" id="progress" min="2" max="98" value="42">
  <button id="play">自动播放 / 停止</button>
  <span id="state" style="color:#8b949e;font-size:13px"></span>
</div>
<div class="wrap">
  <div class="panel">
    <h2>① 本项目（PageCurlGeometry + 柱面光照 + 镜像反字）</h2>
    <canvas id="ours" width="400" height="560"></canvas>
    <small>路径：start1 → 贝塞尔(control1) → end1 → 触点 → end2 → 贝塞尔(control2) → start2 → 页角。<br>背面用镜像矩阵反字 + 柱面光照，折缝侧暗、滚轴顶点亮。</small>
  </div>
  <div class="panel">
    <h2>② bookfx（PaperPoint + Path.combine 阴影）</h2>
    <canvas id="bookfx" width="400" height="560"></canvas>
    <small>路径：c → 贝塞尔(e) → b → 触点a → k → 贝塞尔(h) → j → f(右下角)。<br>阴影用两条投影带 p1/p2 + 交叉三角形补 a 点缺口。</small>
  </div>
</div>

<script>
/* ===== 本项目 PageCurlGeometry（由 .ets 经 ohos-typescript 转译，原样内联）===== */
var __geo = {};
(function(exports) {
__GEO_JS__
})(__geo);
const { PageCurlGeometry, CurlPoint } = __geo;

/* ===== bookfx 几何：PaperPoint + paper_math 的 JS 复刻 ===== */
function lineEquation(p1, p2) {
  let slope = 0, intercept = 0;
  if (p1.x === p2.x) {
    slope = p1.y === p2.y ? NaN : (p1.y > p2.y ? Infinity : -Infinity);
  } else {
    slope = (p1.y - p2.y) / (p1.x - p2.x);
  }
  intercept = (!isFinite(slope)) ? NaN : p1.y - slope * p1.x;
  return { a:p1, b:p2, slope, intercept };
}
function intersection(a, b, m, n) {
  const l1 = lineEquation(a, b), l2 = lineEquation(m, n);
  const x = (l2.intercept - l1.intercept) / (l1.slope - l2.slope);
  return { x, y: x * l1.slope + l1.intercept };
}
function projectToLine(line, distance) {
  const s = line.slope;
  const d = Math.sqrt(distance * distance / (1 + s * s));
  if (s > 0 || line.a.y >= line.b.y) return { x: line.a.x - d, y: line.a.y - d * s };
  return { x: line.a.x + d, y: line.a.y + d * s };
}
function PaperPoint(ax, ay, w, h, elevation) {
  const f = { x:w, y:h };
  let a = { x:ax, y:ay };
  let g = { x:(a.x + f.x)/2, y:(a.y + f.y)/2 };
  let e = { x:g.x - Math.pow(f.y-g.y, 2)/(f.x-g.x), y:f.y };
  let cx = e.x - (f.x - e.x)/2;
  // 模拟左侧书封：控制点跑出页外时把起点拉回
  if (a.x > 0 && cx <= 0) {
    const fc = f.x - cx, fa = f.x - a.x;
    const bb1 = w * fa / fc, fd = bb1 * (f.y - a.y) / fa;
    a = { x:f.x - bb1, y:f.y - fd };
    g = { x:(a.x+f.x)/2, y:(a.y+f.y)/2 };
    e = { x:g.x - Math.pow(f.y-g.y,2)/(f.x-g.x), y:f.y };
    cx = 0;
  }
  const c = { x:cx, y:f.y };
  const hPt = { x:f.x, y:g.y - Math.pow(f.x-g.x,2)/(f.y-g.y) };
  const j = { x:f.x, y:hPt.y - (f.y - hPt.y)/2 };
  const lineAH = lineEquation(a, hPt);
  const b = intersection(c, j, a, e);
  const k = intersection(c, j, a, hPt);
  const d = { x:((c.x+b.x)/2 + e.x)/2, y:((c.y+b.y)/2 + e.y)/2 };
  const i = { x:((j.x+k.x)/2 + hPt.x)/2, y:((j.y+k.y)/2 + hPt.y)/2 };
  const lineAE = lineEquation(a, e);
  return { a, f, b, c, d, e, h:hPt, i, j, k, g,
           p1:projectToLine(lineAH, elevation), p2:projectToLine(lineAE, elevation) };
}

/* ===== 纸面内容（两套共用，保证公平）===== */
const LINES = [];
for (let i = 0; i < 26; i++) {
  LINES.push('第 ' + (i+1) + ' 段 · 翻页效果对比用示例文本，用于观察折痕处的文字形变与阴影过渡。');
}
function drawPaper(ctx, w, h, tag) {
  ctx.fillStyle = '#f5f0e6'; ctx.fillRect(0, 0, w, h);
  ctx.fillStyle = '#2b2b2b'; ctx.font = 'bold 17px serif';
  ctx.fillText(tag, 24, 38);
  ctx.strokeStyle = '#d8d0bd'; ctx.lineWidth = 1;
  ctx.beginPath(); ctx.moveTo(24, 50); ctx.lineTo(w-24, 50); ctx.stroke();
  ctx.font = '12.5px serif'; ctx.fillStyle = '#3a3a3a';
  for (let i = 0; i < LINES.length; i++) {
    let s = LINES[i];
    while (ctx.measureText(s).width > w - 48 && s.length > 6) s = s.slice(0, -2);
    ctx.fillText(s, 24, 76 + i * 18);
  }
  ctx.fillStyle = '#888'; ctx.font = '12px sans-serif';
  ctx.fillText('· ' + (Math.floor(Math.random()*90)+10) + ' ·', w/2 - 10, h - 18);
}

/* ===== ① 本项目绘制（复刻 PageCurlOverlay 的核心层）===== */
function drawOurs(ctx, w, h, prog) {
  const corner = new CurlPoint(w, h);
  const ax = w - w * prog, ay = h - h * prog;
  const f = PageCurlGeometry.calculate(w, h, ax, ay, corner);
  drawPaper(ctx, w, h, '本项目 · PageCurlGeometry');
  if (!f) return;
  const trace = () => {
    ctx.beginPath();
    ctx.moveTo(f.start1.x, f.start1.y);
    ctx.quadraticCurveTo(f.control1.x, f.control1.y, f.end1.x, f.end1.y);
    ctx.lineTo(f.touch.x, f.touch.y);
    ctx.lineTo(f.end2.x, f.end2.y);
    ctx.quadraticCurveTo(f.control2.x, f.control2.y, f.start2.x, f.start2.y);
    ctx.lineTo(f.corner.x, f.corner.y);
    ctx.closePath();
  };
  // 挖掉折起区
  ctx.save();
  trace(); ctx.clip();
  ctx.fillStyle = '#e8e2d3'; ctx.fillRect(0,0,w,h);
  // 镜像反字
  ctx.save();
  trace(); ctx.clip();
  ctx.transform(f.mirror.scaleX, f.mirror.skewX, f.mirror.skewY,
                f.mirror.scaleY, f.mirror.translateX, f.mirror.translateY);
  ctx.globalAlpha = 0.55;
  drawPaper(ctx, w, h, '本项目 · PageCurlGeometry');
  ctx.restore();
  // 柱面明暗（沿触点→页角）
  ctx.save(); trace(); ctx.clip();
  const g = ctx.createLinearGradient(f.touch.x, f.touch.y, f.corner.x, f.corner.y);
  g.addColorStop(0, 'rgba(0,0,0,0.36)'); g.addColorStop(0.5, 'rgba(255,255,255,0.10)');
  g.addColorStop(1, 'rgba(0,0,0,0.10)');
  ctx.fillStyle = g; ctx.fillRect(0,0,w,h); ctx.restore();
  ctx.restore();
  // 折痕线
  ctx.save();
  ctx.beginPath();
  ctx.moveTo(f.start1.x, f.start1.y);
  ctx.quadraticCurveTo(f.control1.x, f.control1.y, f.end1.x, f.end1.y);
  ctx.lineTo(f.touch.x, f.touch.y);
  ctx.lineTo(f.end2.x, f.end2.y);
  ctx.quadraticCurveTo(f.control2.x, f.control2.y, f.start2.x, f.start2.y);
  ctx.strokeStyle = 'rgba(0,0,0,0.30)'; ctx.lineWidth = 1.2; ctx.stroke();
  ctx.restore();
}

/* ===== ② bookfx 绘制 ===== */
function drawBookfx(ctx, w, h, prog) {
  const P = PaperPoint(w - w*prog, h - h*prog, w, h, 10);
  drawPaper(ctx, w, h, 'bookfx · PaperPoint');
  if (Math.abs(P.a.x - P.f.x) < 0.5 || Math.abs(P.a.y - P.f.y) < 0.5) return;
  const traceAB = () => {
    ctx.beginPath();
    ctx.moveTo(P.c.x, P.c.y);
    ctx.quadraticCurveTo(P.e.x, P.e.y, P.b.x, P.b.y);
    ctx.lineTo(P.a.x, P.a.y);
    ctx.lineTo(P.k.x, P.k.y);
    ctx.quadraticCurveTo(P.h.x, P.h.y, P.j.x, P.j.y);
    ctx.lineTo(P.f.x, P.f.y);
    ctx.closePath();
  };
  ctx.save(); traceAB(); ctx.clip();
  ctx.fillStyle = '#e8e2d3'; ctx.fillRect(0,0,w,h);
  // 背面：把整页镜像后填入折起区（近似 bookfx 的背面绘制）
  ctx.save();
  ctx.translate(P.a.x, P.a.y);
  ctx.transform(-1, 0, 0, 1, 0, 0);
  ctx.translate(-P.a.x, -P.a.y);
  ctx.globalAlpha = 0.5;
  drawPaper(ctx, w, h, 'bookfx · PaperPoint');
  ctx.restore();
  // aShadowLeft / aShadowRight（Path.combine 的近似：直接画在折起区内）
  const xd1 = P.a.x - P.p1.x, yd1 = P.a.y - P.p1.y;
  const gl = ctx.createLinearGradient(P.a.x, P.a.y, P.p1.x, P.p1.y);
  gl.addColorStop(0, 'rgba(0,0,0,0.20)'); gl.addColorStop(1, 'rgba(0,0,0,0)');
  ctx.fillStyle = gl;
  ctx.beginPath();
  ctx.moveTo(P.c.x - xd1, P.c.y);
  ctx.quadraticCurveTo(P.e.x - xd1, P.e.y - yd1, P.b.x - xd1, P.b.y - yd1);
  ctx.lineTo(P.p1.x, P.p1.y); ctx.lineTo(P.k.x, P.k.y); ctx.lineTo(P.f.x, P.f.y);
  ctx.closePath(); ctx.fill();
  const xd2 = P.a.x - P.p2.x, yd2 = P.a.y - P.p2.y;
  const gr = ctx.createLinearGradient(P.a.x, P.a.y, P.p2.x, P.p2.y);
  gr.addColorStop(0, 'rgba(0,0,0,0.20)'); gr.addColorStop(1, 'rgba(0,0,0,0)');
  ctx.fillStyle = gr;
  ctx.beginPath();
  ctx.moveTo(P.j.x, P.j.y - yd2);
  ctx.quadraticCurveTo(P.i.x - xd2, P.i.y - yd2, P.k.x - xd2, P.k.y - yd2);
  ctx.lineTo(P.p2.x, P.p2.y); ctx.lineTo(P.b.x, P.b.y); ctx.lineTo(P.f.x, P.f.y);
  ctx.closePath(); ctx.fill();
  ctx.restore();
  ctx.save();
  ctx.beginPath();
  ctx.moveTo(P.c.x, P.c.y); ctx.quadraticCurveTo(P.e.x, P.e.y, P.b.x, P.b.y);
  ctx.lineTo(P.a.x, P.a.y); ctx.lineTo(P.k.x, P.k.y);
  ctx.quadraticCurveTo(P.h.x, P.h.y, P.j.x, P.j.y);
  ctx.strokeStyle = 'rgba(0,0,0,0.30)'; ctx.lineWidth = 1.2; ctx.stroke();
  ctx.restore();
}

const c1 = document.getElementById('ours').getContext('2d');
const c2 = document.getElementById('bookfx').getContext('2d');
const W = 400, H = 560;
function render() {
  const p = Number(document.getElementById('progress').value) / 100;
  document.getElementById('state').textContent = '触点进度 ' + Math.round(p*100) + '%';
  drawOurs(c1, W, H, p);
  drawBookfx(c2, W, H, p);
}
document.getElementById('progress').addEventListener('input', render);
let timer = null;
document.getElementById('play').addEventListener('click', () => {
  if (timer) { clearInterval(timer); timer = null; return; }
  const slider = document.getElementById('progress');
  timer = setInterval(() => {
    let v = Number(slider.value) + 2;
    if (v > 98) v = 2;
    slider.value = v; render();
  }, 60);
});
render();
</script>
</body>
</html>
'''

out = ROOT / 'tools' / 'page-curl-compare.html'
out.parent.mkdir(exist_ok=True)
out.write_text(HTML.replace('__GEO_JS__', geo_js), encoding='utf-8')
print(f'生成: {out}  ({out.stat().st_size:,} 字节)')
