/**
 * AloudCoord 朗读↔阅读页坐标换算回归。
 * 根因：含图片标记段落时，朗读正文（去标记）与阅读页标尺（保留标记）坐标错位。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const ROOT = path.join(__dirname, '..');
const ETS = path.join(ROOT, 'entry/src/main/ets');
const ts = require(path.join(ROOT, '.compiler/node_modules/ohos-typescript'));

function loadEts(file) {
  const src = fs.readFileSync(file, 'utf8').replace(/^\s*@\w+(\([^)]*\))?\s*$/gm, '');
  const js = ts.transpileModule(src, {
    compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS }
  }).outputText;
  const mod = { exports: {} };
  new Function('exports', 'module', 'require', js)(mod.exports, mod, () => ({}));
  return mod.exports;
}
const { AloudCoord } = loadEts(path.join(ETS, 'utils/AloudCoord.ets'));
const MARK = '\u0001IMG\u0001';
let pass = 0, fail = 0;
function ok(name, cond, extra) {
  if (cond) { pass++; console.log(`  ✓ ${name}`); }
  else { fail++; console.log(`  ✗ ${name}${extra !== undefined ? ' → ' + extra : ''}`); }
}

console.log('\n== 1. 无图片标记：坐标不变 ==');
const plain = ['第一段文字', '第二段文字'];
ok('hasMarkers=false', !AloudCoord.hasMarkers(plain));
ok('readerToAloud 恒等', AloudCoord.readerToAloud(plain, 8) === 8);
ok('aloudToReader 恒等', AloudCoord.aloudToReader(plain, 8) === 8);

console.log('\n== 2. 有图片标记：双向换算 ==');
// 标尺：'第一段文字\n' + 'MARKurl\n'(图片段) + '第二段文字\n'
const paras = ['第一段文字', MARK + 'http://img/1.jpg', '第二段文字'];
ok('hasMarkers=true', AloudCoord.hasMarkers(paras));
const markerSegLen = paras[1].length + 1;
// 第二段在朗读纯文本里的起点 = 第一段长+1 = 6
const aloudSecond = '第一段文字'.length + 1;
const readerSecond = aloudSecond + markerSegLen;
ok('aloudToReader 累加标记段', AloudCoord.aloudToReader(paras, aloudSecond) === readerSecond,
  `${AloudCoord.aloudToReader(paras, aloudSecond)} vs ${readerSecond}`);
ok('readerToAloud 减去标记段', AloudCoord.readerToAloud(paras, readerSecond) === aloudSecond,
  `${AloudCoord.readerToAloud(paras, readerSecond)} vs ${aloudSecond}`);
ok('双向互逆', AloudCoord.readerToAloud(paras, AloudCoord.aloudToReader(paras, 9)) === 9);

console.log('\n== 3. 多个图片段 ==');
const paras2 = ['A', MARK + 'u1', 'B', MARK + 'u2', 'C'];
// 朗读纯文本 A\nB\nC → C 起点 = 4；标尺多两段标记
const cAloud = 'A\nB'.length + 1;
const cReader = cAloud + (paras2[1].length + 1) + (paras2[3].length + 1);
ok('多段累加', AloudCoord.aloudToReader(paras2, cAloud) === cReader,
  `${AloudCoord.aloudToReader(paras2, cAloud)} vs ${cReader}`);

console.log('\n== 4. 接线 ==');
const reader = fs.readFileSync(path.join(ETS, 'pages/ReaderPage.ets'), 'utf8');
ok('startAt 用反向换算', reader.includes('AloudCoord.readerToAloud(this.vm.paragraphs, readerOffset)'));
ok('seek 用反向换算', reader.includes('AloudCoord.readerToAloud(this.vm.paragraphs, readerOffset)'));
ok('位置回调用正向换算', reader.includes('AloudCoord.aloudToReader(paras, position.start)'));

console.log(`\n合计 ${pass + fail} 项：${pass} 通过 / ${fail} 失败\n`);
process.exit(fail > 0 ? 1 : 0);
