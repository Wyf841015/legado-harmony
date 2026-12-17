/**
 * 页 ↔ 字符偏移 ↔ 朗读段索引 的换算断言测试
 *
 * 运行：node test/page_char_index_test.js
 *
 * 守的是用户报的两个问题：
 *   ① 「点朗读会自动到章节开始，而不是当前显示内容」
 *      → 根因是 openReadAloud 里硬编码 segmentIndex = 0。
 *        段索引要等章节加载 + 切句后才知道，所以必须按**章内字符偏移**启动。
 *   ② 「朗读时手动翻页应该立即切换朗读内容到翻页的首行」
 *      → 需要由页号反查章内字符偏移，再换算成段索引。
 *
 * 这两步都依赖同一件事：**页号 ↔ 字符偏移 ↔ 段索引** 三套坐标系的正确换算。
 * 这里把它们各自的纯函数与互逆性锁住。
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

/* ═══════════ 载入 ═══════════ */

const PCI = loadEts(path.join(ETS, 'core/PageCharIndex.ets')).PageCharIndex;
const SplitterMod = loadEts(path.join(ETS, 'readaloud/SpeechSplitter.ets'));
const SpeechSegment = SplitterMod.SpeechSegment;

/* ═══════════ 1. pageLength / totalLength ═══════════ */

{
  // 每段贡献 length + 1（片段之间用 '\n' 连接）
  eq(PCI.pageLength(['abc', 'de']), (3 + 1) + (2 + 1), 'pageLength = Σ(len+1)');
  eq(PCI.pageLength([]), 0, '空页长度 0');
  eq(PCI.pageLength(['']), 1, '单空段也占 1（那个 \\n）');

  const pages = [['abc', 'de'], ['fg'], ['hij']];
  // pageLength: (3+1)+(2+1)=7、(2+1)=3、(3+1)=4 → 合计 14
  eq(PCI.totalLength(pages), 7 + 3 + 4, 'totalLength 累加所有页');
  eq(PCI.totalLength([]), 0, '无页时总长 0');
}

/* ═══════════ 2. pageStartOffset ═══════════ */

{
  const pages = [['abc', 'de'], ['fg'], ['hij']];
  // page0 = "abc\nde\n" → 7；page1 = "fg\n" → 3
  eq(PCI.pageStartOffset(pages, 0), 0, '第 0 页从 0 开始');
  eq(PCI.pageStartOffset(pages, 1), 7, '第 1 页从 7 开始');
  eq(PCI.pageStartOffset(pages, 2), 10, '第 2 页从 10 开始');
  eq(PCI.pageStartOffset(pages, -3), 0, '负页号钳到第 0 页');
  eq(PCI.pageStartOffset(pages, 99), 10, '超界钳到最后一页');
  eq(PCI.pageStartOffset([], 5), 0, '无页返回 0（不崩）');
}

/* ═══════════ 3. pageOfOffset 与 pageStartOffset 互逆 ═══════════ */

{
  const pages = [['abc', 'de'], ['fg'], ['hij', 'kl', 'm'], ['n']];
  for (let p = 0; p < pages.length; p++) {
    eq(PCI.pageOfOffset(pages, PCI.pageStartOffset(pages, p)), p,
      `互逆：第 ${p} 页的起点偏移能反查回第 ${p} 页`);
  }

  // 页内任意偏移都落在该页
  const pages2 = [['ab'], ['cd'], ['ef']]; // 每页长 3
  eq(PCI.pageOfOffset(pages2, 0), 0, '偏移 0 → 第 0 页');
  eq(PCI.pageOfOffset(pages2, 2), 0, '偏移 2 → 第 0 页（页尾前一位）');
  eq(PCI.pageOfOffset(pages2, 3), 1, '偏移 3 → 第 1 页（页边界）');
  eq(PCI.pageOfOffset(pages2, 5), 1, '偏移 5 → 第 1 页');
  eq(PCI.pageOfOffset(pages2, 6), 2, '偏移 6 → 第 2 页');
  eq(PCI.pageOfOffset(pages2, 999), 2, '超长偏移 → 最后一页');
  eq(PCI.pageOfOffset(pages2, -5), 0, '负偏移 → 第 0 页');
  eq(PCI.pageOfOffset([], 10), 0, '无页返回 0（不崩）');
}

/* ═══════════ 4. indexOfOffset：字符偏移 → 朗读段索引 ═══════════ */

{
  const segs = [
    new SpeechSegment('第一句。', 0, 10, 0),
    new SpeechSegment('第二句话更长。', 10, 24, 1),
    new SpeechSegment('第三句。', 24, 34, 2),
  ];

  eq(SpeechSegment !== undefined, true, 'SpeechSegment 可载入');
  eq(segs[1].end, 24, '测试夹具偏移正确');

  // 直接调静态纯函数（不建 controller，不需要 TTS）
  const ctrlMod = loadEts(path.join(ETS, 'readaloud/ReadAloudController.ets')).ReadAloudController;
  const idx = (o) => ctrlMod.indexOfOffset(segs, o);

  eq(idx(0), 0, '偏移 0 → 第 0 段');
  eq(idx(5), 0, '段中间 → 该段');
  eq(idx(9), 0, '段末前一位 → 仍第 0 段');
  eq(idx(10), 1, '段边界 → 下一段（下一段确实从这里开始）');
  eq(idx(15), 1, '第 1 段中间 → 第 1 段');
  eq(idx(24), 2, '第 2 段起点 → 第 2 段');
  eq(idx(33), 2, '第 2 段末前一位 → 第 2 段');
  eq(idx(34), 2, '章末 → 钳到最后一段');
  eq(idx(999), 2, '远超章末 → 最后一段');
  eq(idx(-10), 0, '负偏移 → 第 0 段');

  eq(ctrlMod.indexOfOffset([], 5), 0, '无段时返回 0（不崩）');
  eq(ctrlMod.indexOfOffset([new SpeechSegment('只有一句', 0, 4, 0)], 100), 0,
    '单段时任意偏移都落在它上面');
}

/* ═══════════ 5. 段间有空白时，偏移落在空白里归到下一段 ═══════════ */

{
  const ctrlMod = loadEts(path.join(ETS, 'readaloud/ReadAloudController.ets')).ReadAloudController;
  // 段之间留 2 个字符的间隙（模拟换行/空白没被切进任何一段）
  const segs = [
    new SpeechSegment('甲甲', 0, 2, 0),
    new SpeechSegment('乙乙', 4, 6, 1),
  ];
  eq(ctrlMod.indexOfOffset(segs, 2), 1, '落在间隙里 → 归到下一段');
  eq(ctrlMod.indexOfOffset(segs, 3), 1, '间隙中间 → 归到下一段');
  eq(ctrlMod.indexOfOffset(segs, 1), 0, '间隙之前 → 上一段');
}

/* ═══════════ 6. 静态核对：ReaderPage 真的接上了这两条链路 ═══════════ */

{
  const rp = fs.readFileSync(path.join(ETS, 'pages/ReaderPage.ets'), 'utf8');

  // ① 启动朗读必须按当前页偏移，不能再硬编码 0
  ok(rp.indexOf('session.startAt(') >= 0, '启动朗读走 startAt(章内字符偏移)');
  ok(rp.indexOf('const readerOffset: number = this.charPosAtPageStart(this.pageIndex)') >= 0,
    '启动偏移取当前页首行');
  ok(rp.indexOf('session.start(engine, this.vm.chapterIndex, 0,') < 0,
    '旧的「硬编码 segmentIndex = 0」已移除');

  // ② 手动翻页要同步朗读
  ok(rp.indexOf('private syncAloudToCurrentPage()') >= 0, '有翻页→朗读同步方法');
  ok(rp.indexOf('session.seekToOffset(') >= 0, '同步用 seekToOffset');

  const goto = rp.substring(rp.indexOf('private gotoPageOffset('),
    rp.indexOf('private gotoPageOffset(') + 500);
  ok(goto.indexOf('this.syncAloudToCurrentPage()') >= 0,
    'gotoPageOffset（点击/滑动/卷曲收尾都汇聚于此）调用同步');

  // ③ 震荡防护
  ok(rp.indexOf('private aloudSyncUntil: number = 0;') >= 0, '有跟读抑制窗口状态');
  const follow = rp.substring(rp.indexOf('private async followAloudPosition'),
    rp.indexOf('private async followAloudPosition') + 900);
  ok(follow.indexOf('Date.now() < this.aloudSyncUntil') >= 0,
    'followAloudPosition 在抑制窗口内直接返回');
  ok(rp.indexOf('const ALOUD_SYNC_SUPPRESS_MS: number = 800;') >= 0, '抑制时长常量已定义');

  // ④ 坐标系统一走 PageCharIndex（不再各处手写累加循环）
  ok(rp.indexOf("import { PageCharIndex } from '../core/PageCharIndex'") >= 0,
    'ReaderPage 引入 PageCharIndex');
  ok(rp.indexOf('PageCharIndex.pageOfOffset(this.pages, charPos)') >= 0,
    'pageIndexAtCharPos 委托纯函数');
  ok(rp.indexOf('PageCharIndex.pageStartOffset(this.pages, page)') >= 0,
    'charPosAtPageStart 委托纯函数');
}

/* ═══════════ 7. 静态核对：session / controller 的入口齐备 ═══════════ */

{
  const wiring = fs.readFileSync(path.join(ETS, 'playback/ReadAloudWiring.ets'), 'utf8');
  const ctrl = fs.readFileSync(path.join(ETS, 'readaloud/ReadAloudController.ets'), 'utf8');

  ok(wiring.indexOf('async startAt(engine: TtsEngineConfig, chapterIndex: number, charOffset: number') >= 0,
    'session.startAt 存在');
  ok(wiring.indexOf('async seekToOffset(charOffset: number)') >= 0, 'session.seekToOffset 存在');
  ok(wiring.indexOf('ctrl.startAt(from, charOffset)') >= 0, 'session.startAt 转调 controller.startAt');
  ok(wiring.indexOf('ctrl.seekToOffset(charOffset)') >= 0, 'session.seekToOffset 转调 controller.seekToOffset');

  ok(ctrl.indexOf('async startAt(chapterIndex: number, charOffset: number)') >= 0,
    'controller.startAt 存在');
  ok(ctrl.indexOf('async seekToOffset(charOffset: number)') >= 0, 'controller.seekToOffset 存在');
  ok(ctrl.indexOf('static indexOfOffset(segments: SpeechSegment[], offset: number)') >= 0,
    'controller.indexOfOffset 是静态纯函数');

  // startAt 必须在**加载之后**才定位，否则段索引无从谈起
  const startAtBody = ctrl.substring(ctrl.indexOf('async startAt(chapterIndex: number, charOffset: number)'),
    ctrl.indexOf('async startAt(chapterIndex: number, charOffset: number)') + 900);
  const iLoad = startAtBody.indexOf('loadChapterInternal(');
  const iCursor = startAtBody.indexOf('indexOfOffset(this.segments, charOffset)');
  ok(iLoad >= 0 && iCursor > iLoad, 'startAt 先加载章节再按偏移定位（顺序不能反）');
  ok(startAtBody.indexOf('this.cursor = ReadAloudController.clampIndex') < 0
    || iCursor >= 0, '定位后不再被 clampIndex 覆盖成 0 段');
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
