/**
 * 朗读「纯符号段跳过」测试。
 *
 * 背景：远端提交 239262d 为了修「纯符号段合成失败、控制器落到 PAUSED、点下一段也切不动」，
 * 在切分层直接把纯符号/纯 emoji 段**丢弃** —— 代价是正文结尾丢字。
 * 正确做法是切分层保留段（不丢字），播放层按 `SpeechSegment.isBlank()` 跳过。
 *
 * 覆盖：
 *   [A] 切分层：纯符号/纯 emoji 段保留，不丢正文
 *   [B] nextSpeakableIndex / prevSpeakableIndex 纯函数
 *   [C] 控制器：start / next / previous / 章末跨章 都跳过纯符号段，
 *       且**从不把纯符号段送去合成**
 */
'use strict';
const __ROOT = require('path').join(__dirname, '..');
const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');
const ETS = __ROOT + '/entry/src/main/ets';

/* ═══════════ 模块加载器 ═══════════ */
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
  new Function('exports', 'module', 'require', transpile(file))(mod.exports, mod, (spec) => {
    if (!spec.startsWith('.')) {
      return {};
    }
    let p = path.resolve(path.dirname(file), spec);
    if (!p.endsWith('.ets')) {
      p += '.ets';
    }
    if (!fs.existsSync(p)) {
      return {};
    }
    return loadEts(p);
  });
  return mod.exports;
}

const SPLIT = loadEts(path.join(ETS, 'readaloud', 'SpeechSplitter.ets'));
const CTRL = loadEts(path.join(ETS, 'readaloud', 'ReadAloudController.ets'));

/* ═══════════ 断言 ═══════════ */
let pass = 0;
let fail = 0;
function ok(cond, name, actual) {
  if (cond) {
    pass++;
    console.log('  ✓ ' + name);
  } else {
    fail++;
    console.log('  ✗ ' + name + (actual !== undefined ? ' → ' + JSON.stringify(actual) : ''));
  }
}
function eq(actual, expected, name) {
  const same = JSON.stringify(actual) === JSON.stringify(expected);
  ok(same, name, same ? undefined : { actual, expected });
}
function textOf(buffer) {
  return Buffer.from(new Uint8Array(buffer)).toString('utf8');
}
function settle(ms) {
  return new Promise((r) => setTimeout(r, ms === undefined ? 8 : ms));
}

/* ═══════════ 假实现（与 readaloud_engine_test 同构） ═══════════ */
class FakeSink {
  constructor() {
    this.plays = [];
    this.stops = 0;
    this.endCb = null;
  }
  async play(data) {
    this.plays.push(textOf(data));
  }
  stop() {
    this.stops++;
  }
  onEnd(cb) {
    this.endCb = cb;
  }
  async fireEnd() {
    if (this.endCb !== null) {
      this.endCb();
      await settle();
    }
  }
}

class FakeEngine {
  constructor() {
    this.calls = [];
  }
  async synthesize(text, voice, speed) {
    this.calls.push({ text, voice, speed });
    return new Uint8Array(Buffer.from(text, 'utf8')).buffer;
  }
}

class FakeSource {
  constructor(chapters) {
    this.chapters = chapters;
    this.loads = [];
  }
  async loadChapter(index) {
    this.loads.push(index);
    const c = this.chapters[index];
    if (c === undefined) {
      return null;
    }
    return new CTRL.ReadAloudChapter(index, c.title, c.content);
  }
}

class FakeListener {
  constructor() {
    this.states = [];
    this.positions = [];
    this.errors = [];
  }
  onStateChanged(s) {
    this.states.push(s);
  }
  onPositionChanged(p) {
    this.positions.push(`${p.chapterIndex}:${p.segmentIndex}`);
  }
  onError(m) {
    this.errors.push(m);
  }
  onChapterFinished(i) {
    /* noop */
  }
}

function makeCtrl(chapters, cfgPatch) {
  const cfg = new CTRL.ReadAloudControllerConfig();
  cfg.bookUrl = 'book://1';
  cfg.engineKey = 'fake:1';
  cfg.voice = 'v1';
  if (cfgPatch) {
    cfgPatch(cfg);
  }
  const sink = new FakeSink();
  const engine = new FakeEngine();
  const source = new FakeSource(chapters);
  const listener = new FakeListener();
  const ctrl = new CTRL.ReadAloudController(sink, engine, source);
  ctrl.setListener(listener);
  ctrl.setConfig(cfg);
  return { ctrl, sink, engine, source, listener };
}

/** 合成请求里是否出现过纯符号文本（不该出现） */
function synthesizedBlank(engine) {
  return engine.calls.filter((c) => !SPLIT.SpeechSplitter.hasSpeakableText(c.text));
}

(async () => {
  /* ─────────── [A] 切分层不丢字 ─────────── */
  console.log('\n[A] 切分层：纯符号/纯 emoji 段保留');
  {
    const emoji = 'a' + '😀'.repeat(10);
    const cfg = new SPLIT.SpeechSplitterConfig();
    cfg.maxSegmentLength = 3;
    cfg.hardCutLength = 3;
    const segs = SPLIT.SpeechSplitter.split(emoji, cfg);
    ok(segs.length > 1, 'emoji 长串仍被切段', segs.length);
    eq(segs.map((s) => s.text).join(''), emoji, '拼回来与原文一致（不丢字）');
    ok(segs.every((s) => s.text === emoji.substring(s.start, s.end)), '区间与文本自洽');
  }
  {
    // 注意：`……` 是句末标点，同一段内会被并入前一句（"甲。……"）；
    // 要得到**独立**的纯符号段，得靠换行分段或超长硬切。
    const text = '正文一句。\n…………';
    const segs = SPLIT.SpeechSplitter.split(text);
    eq(segs.map((s) => s.text).join(''), text.replace(/\n/g, ''), '结尾纯符号段保留');
    ok(segs[segs.length - 1].isBlank(), '结尾段 isBlank 为 true', segs.map((s) => s.text));
  }
  {
    const segs = SPLIT.SpeechSplitter.split('……\n正文。');
    ok(segs[0].isBlank(), '开头纯符号段保留且 isBlank', segs.map((s) => s.text));
  }

  /* ─────────── [B] 纯函数 ─────────── */
  console.log('\n[B] nextSpeakableIndex / prevSpeakableIndex');
  {
    const segs = SPLIT.SpeechSplitter.split('甲。\n……\n乙。\n……\n丙。');
    // 期望：甲。/ …… / 乙。/ …… / 丙。
    eq(segs.map((s) => s.text), ['甲。', '……', '乙。', '……', '丙。'], '切出含纯符号的段');
    const idx = segs.map((s) => (s.isBlank() ? 'B' : 'S'));
    ok(idx.indexOf('B') >= 0, '存在 blank 段', idx);

    eq(CTRL.ReadAloudController.nextSpeakableIndex(segs, 0), 0, 'from 0：本就可朗读 → 0');
    const firstBlank = idx.indexOf('B');
    ok(CTRL.ReadAloudController.nextSpeakableIndex(segs, firstBlank) > firstBlank,
      'from blank：跳到后面的可朗读段');
    eq(CTRL.ReadAloudController.nextSpeakableIndex(segs, segs.length), -1, '越界 → -1');
    eq(CTRL.ReadAloudController.nextSpeakableIndex(segs, -5), 0, '负数从 0 起');
    eq(CTRL.ReadAloudController.prevSpeakableIndex(segs, 0), 0, 'from 0 → 0');
    ok(CTRL.ReadAloudController.prevSpeakableIndex(segs, firstBlank) < firstBlank,
      'from blank：回退到前面的可朗读段');
    eq(CTRL.ReadAloudController.prevSpeakableIndex(segs, 999), segs.length - 1, '越界从末段起');
  }
  {
    const allBlank = SPLIT.SpeechSplitter.split('…………');
    eq(CTRL.ReadAloudController.nextSpeakableIndex(allBlank, 0), -1, '全 blank → next -1');
    eq(CTRL.ReadAloudController.prevSpeakableIndex(allBlank, allBlank.length - 1), -1,
      '全 blank → prev -1');
  }
  {
    eq(CTRL.ReadAloudController.nextSpeakableIndex([], 0), -1, '空数组 → -1');
    eq(CTRL.ReadAloudController.prevSpeakableIndex([], 0), -1, '空数组 prev → -1');
  }

  /* ─────────── [C] 控制器 ─────────── */
  console.log('\n[C] 控制器跳过纯符号段');
  {
    // 章 0：中间夹纯符号段
    const chapters = {
      0: { title: '第一章', content: '甲。\n……\n乙。' },
    };
    const { ctrl, sink, engine, listener } = makeCtrl(chapters);
    eq(await ctrl.start(0), true, 'start 成功');
    eq(sink.plays, ['甲。'], '先播甲。');
    await sink.fireEnd();
    eq(sink.plays, ['甲。', '乙。'], '自动跳过中间的 …… 直达乙。');
    eq(synthesizedBlank(engine).length, 0, '从未把纯符号段送去合成');
    eq(listener.errors, [], '没有报错');
  }
  {
    // 章节开头是纯符号段
    const chapters = {
      0: { title: '第一章', content: '……\n甲。' },
    };
    const { ctrl, sink, engine } = makeCtrl(chapters);
    eq(await ctrl.start(0), true, 'start 成功');
    eq(sink.plays, ['甲。'], '开头纯符号段被跳过，直接播甲。');
    eq(synthesizedBlank(engine).length, 0, '开头纯符号段未合成');
  }
  {
    // 章末是纯符号段 → 跨章
    const chapters = {
      0: { title: '第一章', content: '甲。\n……\n……' },
      1: { title: '第二章', content: '乙。' },
    };
    const { ctrl, sink, engine } = makeCtrl(chapters);
    eq(await ctrl.start(0), true, 'start 成功');
    eq(sink.plays, ['甲。'], '先播甲。');
    await sink.fireEnd();
    await settle(20);
    eq(sink.plays, ['甲。', '乙。'], '章末纯符号不卡住，跨章播下一章');
    eq(synthesizedBlank(engine).length, 0, '章末纯符号段未合成');
  }
  {
    // next() 手动跳过
    const chapters = {
      0: { title: '第一章', content: '甲。\n……\n乙。' },
    };
    const { ctrl, sink, engine } = makeCtrl(chapters);
    await ctrl.start(0);
    await ctrl.next();
    eq(sink.plays, ['甲。', '乙。'], 'next() 跳过纯符号段');
    eq(synthesizedBlank(engine).length, 0, 'next() 未合成纯符号段');
  }
  {
    // previous() 回退跳过
    const chapters = {
      0: { title: '第一章', content: '甲。\n……\n乙。' },
    };
    const { ctrl, sink, engine } = makeCtrl(chapters);
    await ctrl.start(0);
    await ctrl.next();
    await ctrl.previous();
    eq(sink.plays[sink.plays.length - 1], '甲。', 'previous() 跳过纯符号段回到甲。');
    eq(synthesizedBlank(engine).length, 0, 'previous() 未合成纯符号段');
  }
  {
    // seekToSegment 落在纯符号段上
    const chapters = {
      0: { title: '第一章', content: '甲。\n……\n乙。' },
    };
    const { ctrl, sink, engine } = makeCtrl(chapters);
    await ctrl.start(0);
    const segs = ctrl.getSegments();
    const blankIdx = segs.findIndex((s) => s.isBlank());
    ok(blankIdx >= 0, '存在纯符号段', segs.map((s) => s.text));
    await ctrl.seekToSegment(blankIdx);
    eq(sink.plays[sink.plays.length - 1], '乙。', 'seek 到纯符号段时自动推进到乙。');
    eq(synthesizedBlank(engine).length, 0, 'seek 未合成纯符号段');
  }
  {
    // 整章都是纯符号：不合成、不卡死
    const chapters = {
      0: { title: '第一章', content: '…………' },
    };
    const { ctrl, sink, engine, listener } = makeCtrl(chapters);
    await ctrl.start(0);
    await settle(20);
    eq(sink.plays, [], '全符号章不播任何音频');
    eq(synthesizedBlank(engine).length, 0, '全符号章不合成');
    eq(listener.errors, [], '全符号章不报错');
  }
  {
    // 预取不该为纯符号段发请求
    const chapters = {
      0: { title: '第一章', content: '甲。\n……\n乙。' },
    };
    const { ctrl, engine } = makeCtrl(chapters);
    await ctrl.start(0);
    const before = engine.calls.length;
    ctrl.reportProgress(0.9);
    await settle(20);
    eq(synthesizedBlank(engine).length, 0, '预取未合成纯符号段');
    ok(engine.calls.length >= before, '预取仍可为后面的可朗读段发请求', engine.calls.length);
  }

  console.log('\n通过 ' + pass + '/' + (pass + fail));
  process.exit(fail > 0 ? 1 : 0);
})();
