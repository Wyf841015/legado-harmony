/**
 * 全项目 HarmonyOS Symbol 图标合规测试
 *
 * 运行：node test/harmony_symbol_icons_test.js
 *
 * 背景：
 *   用户要求「系统检查是否所有图标均使用华为 HarmonyOS Symbol，没使用的全部转换」。
 *   此前界面里混用三种来源：HIcon(SymbolGlyph)、HIcon(Path 兜底)、
 *   直接把 ⚙ ✦ › ▾ ✓ ☺ 等 Unicode 字形塞进 Text。后者字重/基线跟系统字体走，
 *   深浅色和缩放后大小不一致，是界面显廉价的主因。
 *
 * 本测试锁住：
 *   1. HarmonyIcon.ets 的 SYMBOL_MAP 映射目标必须在 DevEco SDK 符号清单中真实存在；
 *   2. ICON_PATHS 里每个图标都要有 sys.symbol 映射（Path 只作兜底，不作首选）；
 *   3. 页面里不再出现以 Text 直接渲染的独立 Unicode 字形图标；
 *   4. 控制条按钮不再加深色圆底（与标题栏/更多菜单的裸图标风格一致）。
 */
'use strict';

const fs = require('fs');
const path = require('path');
const ROOT = path.join(__dirname, '..');
const ETS = path.join(ROOT, 'entry/src/main/ets');
const iconSrc = fs.readFileSync(path.join(ETS, 'ui/HarmonyIcon.ets'), 'utf8');
const rpSrc = fs.readFileSync(path.join(ETS, 'pages/ReaderPage.ets'), 'utf8');

let pass = 0;
let fail = 0;
function ok(cond, name, extra) {
  if (cond) { pass++; } else {
    fail++;
    console.log('  ✗ ' + name + (extra !== undefined ? '  [' + extra + ']' : ''));
  }
}
function eq(a, b, name) { ok(a === b, name, a + ' != ' + b); }

/* ═══ 1. SYMBOL_MAP 目标必须在 SDK 清单存在 ═══ */
{
  // SDK 符号清单在不同机器上路径不同（Windows 开发机 / Linux 构建机），逐个试；
  // 也可以用 HARMONY_SDK 环境变量直接指定到 .../sdk/default/openharmony。
  const candidates = [
    process.env.HARMONY_SDK ? path.join(process.env.HARMONY_SDK, 'toolchains/id_defined.json') : '',
    'D:/HarmonyOS/DevEcoStudio/sdk/default/openharmony/toolchains/id_defined.json',
    '/vol2/1000/DevEco/toolchains/v26/command-line-tools/sdk/default/openharmony/toolchains/id_defined.json',
  ].filter((x) => x !== '');
  const catalog = candidates.find((x) => fs.existsSync(x)) || candidates[candidates.length - 1];
  ok(fs.existsSync(catalog), 'DevEco SDK 符号清单存在', catalog);
  if (fs.existsSync(catalog)) {
    const list = JSON.parse(fs.readFileSync(catalog, 'utf8'));
    const sdkSymbols = new Set(list.record.filter(r => r.type === 'symbol').map(r => r.name));
    const re = /SYMBOL_MAP\.set\('([^']+)',\s*\$r\('sys\.symbol\.([^']+)'\)\)/g;
    let m;
    let count = 0;
    while ((m = re.exec(iconSrc)) !== null) {
      count++;
      ok(sdkSymbols.has(m[2]), `sys.symbol.${m[2]} 在 SDK 清单存在`, m[1]);
    }
    ok(count > 80, 'SYMBOL_MAP 映射数量充足', count);
  }
}

/* ═══ 2. ICON_PATHS 全覆盖（Path 只作兜底） ═══ */
{
  const paths = [...iconSrc.matchAll(/ICON_PATHS\.set\('([^']+)'/g)].map(m => m[1]);
  const syms = new Set([...iconSrc.matchAll(/SYMBOL_MAP\.set\('([^']+)'/g)].map(m => m[1]));
  const missing = paths.filter(p => !syms.has(p));
  eq(missing.length, 0, '每个 ICON_PATHS 图标都有 sys.symbol 映射: ' + missing.join(','));
}

/* ═══ 3. 页面不再用 Text 直接渲染独立字形图标 ═══ */
{
  // 允许的例外：AI 输入动画三点、隐私模式书名遮挡、密钥掩码、图例/日志文案
  const walk = (dir) => fs.readdirSync(dir, { withFileTypes: true }).flatMap(e => {
    const p = path.join(dir, e.name);
    return e.isDirectory() ? walk(p) : (e.name.endsWith('.ets') ? [p] : []);
  });
  const files = walk(ETS);
  const glyphRe = /Text\('((?:\\u[0-9A-Fa-f]{4})+|[^\x27]{1,4})'\)/g;
  const offenders = [];
  for (const f of files) {
    const src = fs.readFileSync(f, 'utf8');
    let m;
    while ((m = glyphRe.exec(src)) !== null) {
      const t = m[1];
      const isGlyph = /^\\u[0-9A-Fa-f]{4}$/.test(t) || /[✕✓▾▴▸‹›≡↑↓★⚠×]/.test(t);
      if (isGlyph) {
        offenders.push(path.basename(f) + ':' + (src.slice(0, m.index).split('\n').length) + ' ' + t);
      }
    }
  }
  eq(offenders.length, 0, '无 Text 直渲独立字形图标: ' + offenders.slice(0, 8).join(' | '));
}

/* ═══ 4. 控制条按钮风格统一（无深色圆底） ═══ */
{
  const i = rpSrc.indexOf('aloudBarButton(kind: string');
  ok(i >= 0, '找到 aloudBarButton');
  const body = rpSrc.substring(i, i + 1100);
  ok(body.indexOf('backgroundColor') < 0, '控制条按钮不加深色圆底');
  ok(body.indexOf('ALOUD_BTN_SIZE') >= 0, '仍保留 44vp 点击热区');
}

/* ═══ 5. 页面用到的图标名必须已定义 ═══ */
// 真机 12-10 报障：播放页「退15秒 / 进15秒」只有文字、图标整个不见。
// 根因是 HIcon 的 iconPath() 对未知名返回空串 —— Path 空 commands 不绘制、
// 也不报错，所以构建和单测都全绿，只有肉眼能发现。这里把「未定义就静默消失」
// 变成一条硬断言：所有 HIcon({ name: 'x' }) 的 x 必须落在两张表之一。
{
  const defined = new Set();
  let mm;
  const reSym = /SYMBOL_MAP\.set\('([^']+)'/g;
  const rePath = /ICON_PATHS\.set\('([^']+)'/g;
  while ((mm = reSym.exec(iconSrc)) !== null) { defined.add(mm[1]); }
  while ((mm = rePath.exec(iconSrc)) !== null) { defined.add(mm[1]); }
  ok(defined.size > 50, '图标表已解析', 'size=' + defined.size);

  const missing = [];
  const scan = (dir) => {
    for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
      const full = path.join(dir, e.name);
      if (e.isDirectory()) { scan(full); continue; }
      if (!e.name.endsWith('.ets')) { continue; }
      const src = fs.readFileSync(full, 'utf8');
      const re = /HIcon\(\{\s*name:\s*'([^']+)'/g;
      let k;
      while ((k = re.exec(src)) !== null) {
        if (!defined.has(k[1])) { missing.push(k[1] + ' @ ' + path.relative(ROOT, full)); }
      }
    }
  };
  scan(ETS);
  ok(missing.length === 0, '所有 HIcon name 都已在 SYMBOL_MAP / ICON_PATHS 中定义',
    missing.join(' | '));

  // 播放页两个跳转键走 HarmonyOS 原生 15 秒符号（SDK id_defined.json 核实存在）
  ok(/SYMBOL_MAP\.set\('replay_15', \$r\('sys\.symbol\.gobackward_15'\)\)/.test(iconSrc),
    '退15秒映射 gobackward_15');
  ok(/SYMBOL_MAP\.set\('forward_15', \$r\('sys\.symbol\.goforward_15'\)\)/.test(iconSrc),
    '进15秒映射 goforward_15');
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
