/**
 * 护眼模式纯逻辑单测（core/EyeProtection.ets）。
 *
 * 三个真正容易错的点，全部钉在这里：
 *   ① 强度 0 必须「完全不可见」（alpha 精确为 0），否则白天会一直蒙一层灰
 *   ② 时段跨零点（22:00–07:00）—— 写成 start<end 的朴素判断会把整夜判成不生效
 *   ③ 生效条件：手动开关 或 「跟随深色 + 当前深色」，二者都不满足时**不能被时段放行**
 */
'use strict';
const __ROOT = require("path").join(__dirname, "..");


const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';

function transpile(file) {
  return ts.transpileModule(fs.readFileSync(file, 'utf8'), {
    compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS },
  }).outputText;
}

const cache = new Map();
function loadEts(file) {
  if (cache.has(file)) return cache.get(file).exports;
  const mod = { exports: {} };
  cache.set(file, mod);
  new Function('exports', 'module', 'require', transpile(file))(mod.exports, mod, (spec) => {
    if (!spec.startsWith('.')) return {};
    let p = path.resolve(path.dirname(file), spec);
    if (!p.endsWith('.ets')) p += '.ets';
    if (!fs.existsSync(p)) return {};
    return loadEts(p);
  });
  return mod.exports;
}

const E = loadEts(path.join(ETS, 'core/EyeProtection.ets'));

let pass = 0, fail = 0;
const ok = (n, c, x) => {
  if (c) { pass++; console.log(`  ✓ ${n}`); }
  else { fail++; console.log(`  ✗ ${n}${x !== undefined ? ' → ' + x : ''}`); }
};

console.log('\n== 1. 强度夹取 ==');
{
  ok('0 合法', E.clampIntensity(0) === 0);
  ok('100 合法', E.clampIntensity(100) === 100);
  ok('负数 → 0', E.clampIntensity(-20) === 0);
  ok('超上限 → 100', E.clampIntensity(320) === 100);
  ok('NaN → 默认', E.clampIntensity(NaN) === E.EYE_DEFAULT_INTENSITY);
  ok('小数取整', E.clampIntensity(33.7) === 34);
}

console.log('\n== 2. 色温映射 ==');
{
  ok('强度 0 → 5500K（不偏色）', E.temperatureForIntensity(0) === 5500,
    E.temperatureForIntensity(0));
  ok('强度 100 → 2596K', E.temperatureForIntensity(100) === 2596,
    E.temperatureForIntensity(100));
  const mid = E.temperatureForIntensity(50);
  ok('强度 50 落在区间内', mid > 2596 && mid < 5500, mid);
  ok('强度越大越暖（色温单调递减）',
    E.temperatureForIntensity(30) > E.temperatureForIntensity(70));
}

console.log('\n== 3. 叠加色 ==');
{
  const zero = E.filterColorForIntensity(0);
  ok('强度 0 → alpha 精确为 0（不能蒙灰）', zero.alpha === 0, zero.alpha);
  ok('强度 0 → 白色（等价于不着色）',
    zero.red === 255 && zero.green === 255 && zero.blue === 255);

  const weak = E.filterColorForIntensity(20);
  const strong = E.filterColorForIntensity(100);
  ok('弱强度可见', weak.alpha > 0, weak.alpha);
  ok('强度越大越明显', strong.alpha > weak.alpha, `${weak.alpha} vs ${strong.alpha}`);
  ok('alpha 不超过 0.55（不能糊住正文）', strong.alpha <= 0.55, strong.alpha);
  ok('叠加色偏暖（蓝 < 红）', strong.blue < strong.red, `${strong.blue} vs ${strong.red}`);
  ok('颜色分量都在 0..255', strong.red <= 255 && strong.green <= 255 && strong.blue <= 255
    && strong.red >= 0 && strong.green >= 0 && strong.blue >= 0);
  // ARGB 组装
  const argb = strong.toArgb();
  ok('ARGB alpha 有值', ((argb >>> 24) & 0xff) > 0, (argb >>> 24) & 0xff);
  ok('强度 0 的 ARGB alpha 为 0', ((zero.toArgb() >>> 24) & 0xff) === 0);
  ok('负强度按 0 处理', E.filterColorForIntensity(-5).alpha === 0);
}

console.log('\n== 4. 时间解析 ==');
{
  ok('22:00 → 1320', E.parseTimeToMinutes('22:00') === 1320);
  ok('07:05 → 425', E.parseTimeToMinutes('07:05') === 425);
  ok('7:5 → 425（不做补零要求）', E.parseTimeToMinutes('7:5') === 425,
    E.parseTimeToMinutes('7:5'));
  ok('全角冒号也认', E.parseTimeToMinutes('22：30') === 1350,
    E.parseTimeToMinutes('22：30'));
  ok('全角数字也认', E.parseTimeToMinutes('２２:３０') === 1350,
    E.parseTimeToMinutes('２２:３０'));
  ok('空串 → -1', E.parseTimeToMinutes('') === -1);
  ok('没冒号 → -1', E.parseTimeToMinutes('2200') === -1);
  ok('小时越界 → -1', E.parseTimeToMinutes('25:00') === -1);
  ok('分钟越界 → -1', E.parseTimeToMinutes('12:75') === -1);
  ok('非数字 → -1', E.parseTimeToMinutes('ab:cd') === -1);
  ok('冒号在开头 → -1', E.parseTimeToMinutes(':30') === -1);
  ok('冒号在结尾 → -1', E.parseTimeToMinutes('22:') === -1);
  // 回显
  ok('1320 → 22:00', E.minutesToTime(1320) === '22:00');
  ok('425 → 07:05', E.minutesToTime(425) === '07:05');
  ok('0 → 00:00', E.minutesToTime(0) === '00:00');
  ok('1440 回绕 → 00:00', E.minutesToTime(1440) === '00:00');
  ok('负数回绕', E.minutesToTime(-60) === '23:00', E.minutesToTime(-60));
}

console.log('\n== 5. 时段判定（含跨零点）==');
{
  // 普通区间 09:00-18:00
  ok('区间内', E.isWithinSchedule('09:00', '18:00', 12 * 60) === true);
  ok('起点含', E.isWithinSchedule('09:00', '18:00', 9 * 60) === true);
  ok('终点不含（右开）', E.isWithinSchedule('09:00', '18:00', 18 * 60) === false);
  ok('区间外', E.isWithinSchedule('09:00', '18:00', 20 * 60) === false);

  // 跨零点 22:00-07:00
  ok('23:00 生效', E.isWithinSchedule('22:00', '07:00', 23 * 60) === true);
  ok('02:00 生效（跨零点）', E.isWithinSchedule('22:00', '07:00', 2 * 60) === true);
  ok('06:59 生效', E.isWithinSchedule('22:00', '07:00', 6 * 60 + 59) === true);
  ok('07:00 不生效（右开）', E.isWithinSchedule('22:00', '07:00', 7 * 60) === false);
  ok('12:00 不生效', E.isWithinSchedule('22:00', '07:00', 12 * 60) === false);
  ok('22:00 生效（含起点）', E.isWithinSchedule('22:00', '07:00', 22 * 60) === true);

  // 边界/异常
  ok('start==end 视为全天', E.isWithinSchedule('08:00', '08:00', 3 * 60) === true);
  ok('时间解析失败 → 不看时段', E.isWithinSchedule('bad', '07:00', 12 * 60) === true);
  ok('空时间 → 不看时段', E.isWithinSchedule('', '', 12 * 60) === true);
}

console.log('\n== 6. 生效条件 ==');
{
  const NIGHT = 23 * 60;
  const NOON = 12 * 60;
  ok('手动开 + 无时段 → 生效',
    E.isEyeProtectionActive(true, false, false, false, '22:00', '07:00', NOON) === true);
  ok('手动关 + 不跟深色 → 不生效（时段内也不行）',
    E.isEyeProtectionActive(false, false, false, false, '22:00', '07:00', NIGHT) === false);
  ok('跟深色 + 当前深色 → 生效',
    E.isEyeProtectionActive(false, true, true, false, '22:00', '07:00', NOON) === true);
  ok('跟深色 + 当前浅色 → 不生效',
    E.isEyeProtectionActive(false, true, false, false, '22:00', '07:00', NOON) === false);
  ok('开时段 + 时段外 → 不生效',
    E.isEyeProtectionActive(true, false, false, true, '22:00', '07:00', NOON) === false);
  ok('开时段 + 时段内 → 生效',
    E.isEyeProtectionActive(true, false, false, true, '22:00', '07:00', NIGHT) === true);

  const d = new Date(2026, 10, 28, 22, 30, 0, 0);
  ok('nowMinutesOf 正确', E.nowMinutesOf(d) === 22 * 60 + 30, E.nowMinutesOf(d));
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
