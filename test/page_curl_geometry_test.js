/**
 * 仿真翻页几何单测（core/PageCurlGeometry.ets）。
 *
 * 目的：折页这份数学是纯函数，必须能在没有真机的情况下验 —— 一旦触点/页角算出
 * NaN 或者终点不落在屏幕外，真机上就是「折页卡住不翻页」。
 *
 * 断言的都是可证伪的不变量：
 *   1. 帧的所有点有限（isValid）
 *   2. 触点被夹在页内时，折页起点 start1 落在 [0, width] 内
 *   3. 收尾终点：提交时送出屏幕外，取消时回到起始侧
 *   4. 收尾时长有下限，且随剩余距离单调
 *   5. 镜像矩阵近似保持长度（正交反射）
 */
'use strict';
const __ROOT = require("path").join(__dirname, "..");


const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';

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

const cache = new Map();
function loadEts(file) {
  if (cache.has(file)) {
    return cache.get(file).exports;
  }
  const mod = { exports: {} };
  cache.set(file, mod);
  const code = transpile(file);
  const fn = new Function('exports', 'module', 'require', code);
  fn(mod.exports, mod, (spec) => {
    if (!spec.startsWith('.')) {
      // 系统库/native 模块（@kit.*、libentry.so）在 Node 里加载不到：
      // 给空对象，让被测模块能加载（用到具体 API 时由它自己的 try/catch 兜住）
      try {
        return require(spec);
      } catch (e) {
        return {};
      }
    }
    let p = path.resolve(path.dirname(file), spec);
    if (!p.endsWith('.ets')) {
      p = p + '.ets';
    }
    return loadEts(p);
  });
  return mod.exports;
}

const geo = loadEts(path.join(ETS, 'core/PageCurlGeometry.ets'));
const {
  PageCurlGeometry, CurlPoint, CURL_BASE_DURATION_MILLIS,
  CURL_BACK_SHADOW_ARGB, CURL_FRONT_SHADOW_ARGB,
} = geo;

let pass = 0;
let fail = 0;

function ok(name, cond, extra) {
  if (cond) {
    pass++;
    console.log(`  ✓ ${name}`);
  } else {
    fail++;
    console.log(`  ✗ ${name}${extra !== undefined ? ' → ' + extra : ''}`);
  }
}

const W = 373;
const H = 777;

console.log('\n== 1. 帧有效性（触点扫过整页都不能出 NaN）==');
{
  let invalid = 0;
  let checked = 0;
  for (let x = 0; x <= W; x += 7) {
    for (let y = 0; y <= H; y += 29) {
      checked++;
      const f = PageCurlGeometry.calculate(W, H, x, y, null);
      if (f === null || !f.isValid()) {
        invalid++;
      }
    }
  }
  ok(`${checked} 个触点里没有无效帧`, invalid === 0, `invalid=${invalid}`);
}

console.log('\n== 2. 起点收口在页内 ==');
{
  let outOfRange = 0;
  for (let x = 0.5; x < W; x += 5) {
    const f = PageCurlGeometry.calculate(W, H, x, H / 2, new CurlPoint(W, H));
    if (f !== null && (f.start1.x < -0.01 || f.start1.x > W + 0.01)) {
      outOfRange++;
    }
  }
  ok('start1.x 始终落在 [0, width]', outOfRange === 0, `out=${outOfRange}`);
}

console.log('\n== 3. 收尾终点 ==');
{
  // 折到对侧边缘（0）即止：折出屏幕外时折起区盖满整页，那一帧就是一屏灰
  ok('向后翻·提交 → 折到左边缘', PageCurlGeometry.settledX(true, true, W) === 0);
  ok('向后翻·取消 → 回右侧', PageCurlGeometry.settledX(true, false, W) === W);
  ok('向前翻·提交 → 送出右侧', PageCurlGeometry.settledX(false, true, W) === W);
  ok('向前翻·取消 → 回左边缘', PageCurlGeometry.settledX(false, false, W) === 0);
}

console.log('\n== 4. 收尾时长 ==');
{
  const d0 = PageCurlGeometry.settleDurationMillis(100, 100, W);
  const dSmall = PageCurlGeometry.settleDurationMillis(100, 110, W);
  const dBig = PageCurlGeometry.settleDurationMillis(100, 400, W);
  const floor = Math.floor(CURL_BASE_DURATION_MILLIS * 0.25);
  ok('距离为 0 → 0ms', d0 === 0, `got ${d0}`);
  ok('有下限（不小于基准 25%）', dSmall >= floor, `got ${dSmall} < ${floor}`);
  ok('距离越大时长越长', dBig >= dSmall, `${dBig} vs ${dSmall}`);
  ok('上限不超过基准', dBig <= CURL_BASE_DURATION_MILLIS, `got ${dBig}`);
}

console.log('\n== 5. 镜像矩阵是正交反射 ==');
{
  const f = PageCurlGeometry.calculate(W, H, W * 0.4, H * 0.7, new CurlPoint(W, H));
  ok('帧存在', f !== null);
  if (f !== null) {
    const m = f.mirror;
    // 列向量单位长 + 相互正交（反射矩阵的充要条件，det = -1）
    const c1 = Math.hypot(m.scaleX, m.skewX);
    const c2 = Math.hypot(m.skewY, m.scaleY);
    const dot = m.scaleX * m.skewY + m.skewX * m.scaleY;
    const det = m.scaleX * m.scaleY - m.skewX * m.skewY;
    ok('列向量长为 1', Math.abs(c1 - 1) < 1e-6 && Math.abs(c2 - 1) < 1e-6, `${c1}, ${c2}`);
    ok('列向量正交', Math.abs(dot) < 1e-6, `dot=${dot}`);
    ok('行列式为 -1（反射）', Math.abs(det + 1) < 1e-6, `det=${det}`);
  }
}

console.log('\n== 6. 拖拽/页角策略 ==');
{
  ok('向后翻拖拽 x 不超过 width-inset',
    PageCurlGeometry.dragX(true, W, W) <= W - W * 0.04 + 1e-6);
  ok('向前翻拖拽 x 不小于 inset',
    PageCurlGeometry.dragX(false, 0, W) >= W * 0.04);
  // 折角固定在底角：真书和 legado 都是捏右下角往上掀，触点在上半屏也不该跑到顶角
  ok('向前翻页角固定在底角（触点在上半屏）', PageCurlGeometry.cornerY(true, 10, H) === H);
  ok('向前翻页角固定在底角（触点在下半屏）', PageCurlGeometry.cornerY(true, H - 10, H) === H);
  ok('向后翻页角固定在底角', PageCurlGeometry.cornerY(false, 10, H) === H);
}

console.log('\n== 7. 阴影常量 ==');
{
  // 背面压暗 0x99(60%) → 0x3D(24%) → 0x29(16%)：压太重整片折起区就是一块灰
  ok('背面阴影 0x29111111', CURL_BACK_SHADOW_ARGB === 0x29111111);
  ok('前侧阴影 0x4D111111', CURL_FRONT_SHADOW_ARGB === 0x4D111111);
}


console.log('\n== 8. 档位表一致性（静态读源码，避免加载 @kit.* 依赖）==');
{
  const vmSrc = fs.readFileSync(path.join(ETS, 'viewmodel/SettingsViewModel.ets'), 'utf8');
  const labelsMatch = vmSrc.match(/PAGE_FLIP_LABELS: string\[\] = \[([^\]]+)\]/);
  const labels = labelsMatch === null ? [] : labelsMatch[1].split(',').map((x) => x.trim().replace(/^'|'$/g, ''));
  ok('标签 9 档', labels.length === 9, labels.join('|'));
  const expectOrder = ['覆盖', '滑动', '视差', '淡入淡出', '滚动', '仿真', 'iOS 卷曲', '谷歌卷曲', '仿真2'];
  ok('标签顺序与设计一致', JSON.stringify(labels) === JSON.stringify(expectOrder), labels.join('|'));
  const enumOf = (name) => {
    const m = vmSrc.match(new RegExp(name + '\\s*=\\s*(\\d+)'));
    return m === null ? null : Number(m[1]);
  };
  ok('COVER=0', enumOf('COVER') === 0, enumOf('COVER'));
  ok('SLIDE=1', enumOf('SLIDE') === 1, enumOf('SLIDE'));
  ok('PARALLAX=2', enumOf('PARALLAX') === 2, enumOf('PARALLAX'));
  ok('FADE=3', enumOf('FADE') === 3, enumOf('FADE'));
  ok('SCROLL=4', enumOf('SCROLL') === 4, enumOf('SCROLL'));
  ok('SIMULATION=6', enumOf('SIMULATION') === 6, enumOf('SIMULATION'));
  ok('IOS_CURL=7', enumOf('IOS_CURL') === 7, enumOf('IOS_CURL'));
  ok('GOOGLE_CURL=8', enumOf('GOOGLE_CURL') === 8, enumOf('GOOGLE_CURL'));
  const rcSrc = fs.readFileSync(path.join(ETS, 'core/ReadConfig.ets'), 'utf8');
  ok('ReadConfig 有 PAGE_ANIM_IOS_CURL=6', /PAGE_ANIM_IOS_CURL:\s*number\s*=\s*6/.test(rcSrc));
  ok('ReadConfig 有 PAGE_ANIM_GOOGLE_CURL=7', /PAGE_ANIM_GOOGLE_CURL:\s*number\s*=\s*7/.test(rcSrc));
  const readerSrc = fs.readFileSync(path.join(ETS, 'pages/ReaderPage.ets'), 'utf8');
  ok('阅读页循环切换覆盖 8 档', /\(this\.pageFlip \+ 1\) % 8/.test(readerSrc));
  ok('卷曲族判定含四档', /PageFlipMode\.SIMULATION[\s\S]{0,160}PageFlipMode\.SIMULATION2[\s\S]{0,160}PageFlipMode\.IOS_CURL[\s\S]{0,160}PageFlipMode\.GOOGLE_CURL/.test(readerSrc));
}

/* ═══════════ 9. 仿真2：cornerY / dragY / programmaticY 分区 ═══════════ */

{
  ok('前翻上半屏起手 → 顶角', PageCurlGeometry.cornerYSectioned(true, 100, 800) === 0,
    PageCurlGeometry.cornerYSectioned(true, 100, 800));
  ok('前翻下半屏起手 → 底角', PageCurlGeometry.cornerYSectioned(true, 700, 800) === 800,
    PageCurlGeometry.cornerYSectioned(true, 700, 800));
  ok('回翻固定底角', PageCurlGeometry.cornerYSectioned(false, 100, 800) === 800,
    PageCurlGeometry.cornerYSectioned(false, 100, 800));
  ok('上 1/3~1/2 起手贴顶边', PageCurlGeometry.dragYSectioned(true, 320, 500, 800) === 1,
    PageCurlGeometry.dragYSectioned(true, 320, 500, 800));
  ok('1/2~2/3 起手贴底边', PageCurlGeometry.dragYSectioned(true, 520, 300, 800) === 800,
    PageCurlGeometry.dragYSectioned(true, 520, 300, 800));
  ok('两端区间跟手', PageCurlGeometry.dragYSectioned(true, 100, 180, 800) === 180,
    PageCurlGeometry.dragYSectioned(true, 100, 180, 800));
  ok('回翻 dragY 固定底边', PageCurlGeometry.dragYSectioned(false, 100, 180, 800) === 800,
    PageCurlGeometry.dragYSectioned(false, 100, 180, 800));
  ok('自动前翻上半源 → 顶边起手', PageCurlGeometry.programmaticYSectioned(true, 200, 800) === 1,
    PageCurlGeometry.programmaticYSectioned(true, 200, 800));
  ok('自动前翻下半源 → 0.9h 起手', PageCurlGeometry.programmaticYSectioned(true, 600, 800) === 720,
    PageCurlGeometry.programmaticYSectioned(true, 600, 800));
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
