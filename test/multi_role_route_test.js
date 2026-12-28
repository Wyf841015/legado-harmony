/**
 * 多角色朗读：语音路由 / 音色目录同步 / 本地角色识别 / 按段换引擎 断言测试
 *
 * 运行：
 *   node test/multi_role_route_test.js
 *
 * 对应实现（均为零 @kit 的纯逻辑，可在 Node 中完整断言）：
 *   · readaloud/SpeechVoiceRouter.ets   → SpeechIdentity / routeSpeechVoice / syncVoiceCatalog
 *   · core/LocalSpeakerResolver.ets     → LocalSpeakerResolver.resolve
 *   · readaloud/ReadAloudController.ets → SpeechVoiceChoice / setVoiceRouter / 按段引擎与缓存隔离
 *   · data/dao/ReadAloudAudioDownloadDao.ets → AudioDownloadService 的按段路由钩子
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
  const fn = new Function('exports', 'module', 'require', transpile(file));
  const req = (spec) => {
    if (!spec.startsWith('.')) {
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

const ROUTER = loadEts(path.join(ETS, 'readaloud', 'SpeechVoiceRouter.ets'));
const SPEECH = loadEts(path.join(ETS, 'core', 'ReadAloudSpeech.ets'));
const LOCAL = loadEts(path.join(ETS, 'core', 'LocalSpeakerResolver.ets'));
const AUTO = loadEts(path.join(ETS, 'core', 'AutoCastDetector.ets'));
const CTRL = loadEts(path.join(ETS, 'readaloud', 'ReadAloudController.ets'));
const TTS = loadEts(path.join(ETS, 'readaloud', 'TtsEngine.ets'));
const CACHE = loadEts(path.join(ETS, 'readaloud', 'SpeechCache.ets'));
const DOWNLOAD = loadEts(path.join(ETS, 'data', 'dao', 'ReadAloudAudioDownloadDao.ets'));
const CAST = loadEts(path.join(ETS, 'core', 'CastMarkup.ets'));
const SYNTAX = loadEts(path.join(ETS, 'core', 'CastSyntax.ets'));
const PROP = loadEts(path.join(ETS, 'readaloud', 'SpeechRolePropagation.ets'));
const SPLIT = loadEts(path.join(ETS, 'readaloud', 'SpeechSplitter.ets'));

/* ═══════════ 断言框架 ═══════════ */

let pass = 0;
let fail = 0;

function ok(cond, name) {
  if (cond) {
    pass++;
  } else {
    fail++;
    console.log('  ✗ ' + name);
  }
}

function eq(actual, expected, name) {
  const a = JSON.stringify(actual);
  const e = JSON.stringify(expected);
  if (a === e) {
    pass++;
  } else {
    fail++;
    console.log(`  ✗ ${name}\n      实际: ${a}\n      期望: ${e}`);
  }
}

function settle(ms) {
  return new Promise((r) => setTimeout(r, ms === undefined ? 8 : ms));
}

/* ═══════════ 假实现 ═══════════ */

class FakeSink {
  constructor() {
    this.plays = [];
    this.endCb = null;
  }
  async play(data) {
    this.plays.push(Buffer.from(new Uint8Array(data)).toString('utf8'));
  }
  stop() {}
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
  constructor(tag) {
    this.tag = tag;
    this.calls = [];
  }
  async synthesize(text, voice, speed) {
    this.calls.push({ text, voice, speed });
    return new Uint8Array(Buffer.from(`${this.tag}|${voice}|${text}`, 'utf8')).buffer;
  }
}

class FakeSource {
  constructor(chapters) {
    this.chapters = chapters;
  }
  async loadChapter(index) {
    const c = this.chapters[index];
    return c === undefined ? null : new CTRL.ReadAloudChapter(index, c.title, c.content);
  }
}

class FakeListener {
  onStateChanged() {}
  onPositionChanged() {}
  onError() {}
  onChapterFinished() {}
}

/** 内存 SpeechCache（按 spec.key() 隔离，与真实缓存同口径） */
class MemoryCache {
  constructor() {
    this.data = new Map();
    this.keys = [];
  }
  keyOf(spec) {
    return CACHE.SpeechCache.canonical(spec);
  }
  relativePath(key) {
    return 'cache/' + key + '.mp3';
  }
  async get(spec) {
    return this.data.get(this.keyOf(spec)) ?? null;
  }
  async put(spec, bytes) {
    this.keys.push(this.keyOf(spec));
    this.data.set(this.keyOf(spec), bytes);
  }
}

function voiceOf(id, engineType, engineId, speakerId, overrides) {
  const v = new SPEECH.ReadAloudSpeech();
  v.id = id;
  v.engineType = engineType;
  v.engineId = engineId;
  v.speakerId = speakerId;
  v.displayName = speakerId;
  v.enabled = true;
  v.available = true;
  v.excluded = false;
  v.managedBy = SPEECH.READ_ALOUD_MANAGED_BY_CONFIGURED_TTS;
  const o = overrides || {};
  Object.keys(o).forEach((k) => {
    v[k] = o[k];
  });
  return v;
}

const SUPPORTED = [TTS.TtsEngineKind.SYSTEM, TTS.TtsEngineKind.HTTP,
  TTS.TtsEngineKind.CLOUD];

/* ═══════════ 用例 ═══════════ */

async function main() {
  console.log('\n[A] SpeechIdentity 稳定音色 ID 与引擎 key');
  {
    const id1 = ROUTER.SpeechIdentity.voiceId('http', '1', 'male');
    const id2 = ROUTER.SpeechIdentity.voiceId('http', '1', 'male');
    eq(id1, id2, '同一三元组 ID 稳定');
    ok(/^voice:[0-9a-f]{32}$/.test(id1), 'ID 形如 voice:<32hex>');
    ok(ROUTER.SpeechIdentity.voiceId('http', '1', 'female') !== id1, 'speakerId 不同 → ID 不同');
    ok(ROUTER.SpeechIdentity.voiceId('cloud_tts', '1', 'male') !== id1, 'engineType 不同 → ID 不同');
    ok(ROUTER.SpeechIdentity.voiceId('http', '2', 'male') !== id1, 'engineId 不同 → ID 不同');
    eq(ROUTER.SpeechIdentity.engineKeyOf('system', ''), 'system:builtin', '系统引擎 key');
    eq(ROUTER.SpeechIdentity.engineKeyOf('http', '7'), 'httpTts:7', 'HTTP 引擎 key');
    eq(ROUTER.SpeechIdentity.engineKeyOf('cloud_tts', 'c1'), 'cloud:c1', '云端引擎 key');
    const r = ROUTER.SpeechIdentity.splitEngineKey('httpTts:9');
    eq([r.engineType, r.engineId], ['http', '9'], '拆分 HTTP key');
    eq(ROUTER.SpeechIdentity.splitEngineKey('system:builtin').engineType, 'system',
      '拆分系统 key');
    eq(ROUTER.SpeechIdentity.splitEngineKey('cloud:c1').engineType, 'cloud_tts',
      '拆分云端 key');
    const def = new ROUTER.SpeechEngineRoute('http', '7', 'tone1');
    eq(def.engineKey(), 'httpTts:7', 'SpeechEngineRoute.engineKey');
    ok(ROUTER.SpeechIdentity.runtimeDefaultId(def).indexOf('runtime-default:http:7:tone1') === 0,
      'runtime-default ID 形制');
  }

  console.log('\n[B] routeSpeechVoice 主选 / 回退 / 可执行路由');
  {
    const def = new ROUTER.SpeechEngineRoute('http', '0', 'default');
    const a = voiceOf('v-a', 'http', '1', 'toneA');
    const b = voiceOf('v-b', 'cloud_tts', '2', 'toneB');
    const c = voiceOf('v-c', 'system', '', '5');
    const r1 = ROUTER.SpeechVoiceRouter.route(a, [b, c], SUPPORTED, def);
    eq([r1.voice.id, r1.engineKey, r1.speakerId, r1.usedFallback],
      ['v-a', 'httpTts:1', 'toneA', false], '主选命中并给出目标引擎');

    const aDisabled = voiceOf('v-a', 'http', '1', 'toneA', { enabled: false });
    const r2 = ROUTER.SpeechVoiceRouter.route(aDisabled, [b, c], SUPPORTED, def);
    eq([r2.voice.id, r2.engineKey, r2.usedFallback], ['v-b', 'cloud:2', true],
      '主选禁用 → 回退云端音色并换引擎');

    const bUnavailable = voiceOf('v-b', 'cloud_tts', '2', 'toneB', { available: false });
    const r3 = ROUTER.SpeechVoiceRouter.route(null, [aDisabled, bUnavailable, c], SUPPORTED, def);
    eq([r3.voice.id, r3.engineKey], ['v-c', 'system:builtin'], '不可用/禁用跳过，命中系统音色');

    const excluded = voiceOf('v-x', 'http', '1', 'toneX', { excluded: true });
    const r4 = ROUTER.SpeechVoiceRouter.route(excluded, [], SUPPORTED, def);
    ok(r4.isRuntimeDefault(), '排除音色回落 runtime-default');
    eq(r4.engineKey, 'httpTts:0', 'runtime-default 沿用当前会话引擎');

    const r5 = ROUTER.SpeechVoiceRouter.route(a, [b], [TTS.TtsEngineKind.SYSTEM], def);
    ok(r5.isRuntimeDefault(), '不支持的引擎类型被过滤');

    const r6 = ROUTER.SpeechVoiceRouter.route(a, [b], SUPPORTED, def,
      (v) => v.id !== 'v-a');
    eq([r6.voice.id, r6.usedFallback], ['v-b', true], 'isExecutable 过滤掉主选');

    const r7 = ROUTER.SpeechVoiceRouter.route(a, [a, b], SUPPORTED, def);
    eq(r7.voice.id, 'v-a', '回退链按 id 去重');
    const r8 = ROUTER.SpeechVoiceRouter.route(null, [a, b], SUPPORTED, def);
    eq(r8.usedFallback, true, '无主选时 usedFallback = true');
  }

  console.log('\n[C] buildEngineVoiceEntries + syncVoiceCatalog');
  {
    const sources = [
      { engineKey: 'httpTts:1', name: '百度', kind: TTS.TtsEngineKind.HTTP, enabled: true,
        voices: ['toneA', 'toneB', ' '] },
      { engineKey: 'cloud:2', name: '云端', kind: TTS.TtsEngineKind.CLOUD, enabled: true,
        voices: ['alloy'] },
      { engineKey: 'httpTts:', name: '', kind: TTS.TtsEngineKind.HTTP, enabled: true,
        voices: [] },
    ];
    const entries = ROUTER.buildEngineVoiceEntries(sources);
    eq(entries.length, 3, '展开 3 条音色并跳过空 speaker');
    eq(entries[0].speakerId, 'toneA', '保留 speakerId');
    eq(entries[0].engineType, 'http', 'HTTP 引擎类型换算');
    eq(entries[0].managedBy, SPEECH.READ_ALOUD_MANAGED_BY_CONFIGURED_TTS, '同步来源标记');

    const s1 = ROUTER.syncVoiceCatalog([], entries,
      [SPEECH.READ_ALOUD_MANAGED_BY_CONFIGURED_TTS], [], undefined, 1000);
    eq(s1.inserted, 3, '首次同步插入 3 条');
    eq(s1.voices.length, 3, '合并后 3 条');
    const vA = s1.voices.find((v) => v.speakerId === 'toneA');
    eq(vA.id, ROUTER.SpeechIdentity.voiceId('http', '1', 'toneA'), '目录 ID 与 SpeechIdentity 一致');
    eq(vA.createdAt, 1000, '创建时间写入');

    // 用户改了开关 / 排除；再次同步应保留
    vA.enabled = false;
    vA.excluded = true;
    const s2 = ROUTER.syncVoiceCatalog(s1.voices, entries,
      [SPEECH.READ_ALOUD_MANAGED_BY_CONFIGURED_TTS], [], undefined, 2000);
    eq(s2.inserted, 0, '重复同步不新增');
    eq(s2.updated, 0, '内容未变不更新');
    const vA2 = s2.voices.find((v) => v.speakerId === 'toneA');
    eq([vA2.enabled, vA2.excluded], [false, true], '同步保留用户开关与排除');

    // 引擎少一个音色 → 标 available=false，而不是删行
    const s3 = ROUTER.syncVoiceCatalog(s2.voices, [entries[0], entries[1]],
      [SPEECH.READ_ALOUD_MANAGED_BY_CONFIGURED_TTS], [], undefined, 3000);
    eq(s3.unavailable, 1, '缺失音色标 unavailable 共 1 条');
    eq(s3.voices.length, 3, '缺失音色仍保留（绑定不断）');
    const alloy = s3.voices.find((v) => v.speakerId === 'alloy');
    eq(alloy.available, false, '云端音色设为不可用');

    // 用户手加音色不被回收
    const manual = voiceOf('rav_manual', 'http', '1', 'custom',
      { managedBy: SPEECH.READ_ALOUD_MANAGED_BY_USER });
    const s4 = ROUTER.syncVoiceCatalog(s3.voices.concat([manual]), [],
      [SPEECH.READ_ALOUD_MANAGED_BY_CONFIGURED_TTS], ['http'], undefined, 4000);
    eq(s4.voices.length, 2, 'managedSources 外的用户音色不被回收');
    ok(s4.voices.some((v) => v.id === 'rav_manual'), '用户手加音色保留');
    const s5 = ROUTER.syncVoiceCatalog(s3.voices, [],
      [SPEECH.READ_ALOUD_MANAGED_BY_CONFIGURED_TTS], ['http'],
      (v) => v.engineType === 'http', 5000);
    ok(s5.voices.every((v) => v.engineType !== 'http'), 'removeMissingEngineTypes + scope 精确删行');
    ok(s5.voices.some((v) => v.speakerId === 'alloy'), 'scope 外的云端音色不受影响');
  }

  console.log('\n[C2] HTTP 引擎 voices 为空时生成 default 音色');
  {
    const entries = ROUTER.buildEngineVoiceEntries([
      { engineKey: 'httpTts:7', name: '男声', kind: TTS.TtsEngineKind.HTTP, enabled: true, voices: [] },
      { engineKey: 'httpTts:', name: '空 id', kind: TTS.TtsEngineKind.HTTP, enabled: true,
        voices: [] },
    ]);
    eq(entries.length, 1, 'HTTP 空 voices + 无 id 的引擎跳过；只生成有效引擎的默认音色');
    eq(entries[0].speakerId, 'default', '默认 speakerId = default');
    eq(entries[0].engineId, '7', 'engineId 从 httpTts:7 解析');
    eq(entries[0].displayName, '男声', '默认音色直接用引擎名展示');
  }

  console.log('\n[C3] AutoCastDetector 从正文自动识别说话人');
  {
    const text = '林动说道：“第一句。”炎帝笑道：“第二句。”林动又问道：“第三句？”'
      + '“第四句。”炎帝答道。'
      + '众人议论纷纷，他说：“别吵了。”';
    const names = AUTO.detectAutoSpeakers(text);
    eq(names.length, 2, '识别出 2 个高频角色');
    eq(names.includes('林动'), true, '识别出 林动');
    eq(names.includes('炎帝'), true, '识别出 炎帝');
    eq(names.includes('众人'), false, '过滤掉泛称「众人」');
    eq(names.includes('他'), false, '过滤掉代词「他」');
  }

  console.log('\n[D] LocalSpeakerResolver 人物档案自动识别');
  {
    const lin = new LOCAL.SpeakerCharacterSpec('c1', '林动', ['小动'], '男青年');
    const yan = new LOCAL.SpeakerCharacterSpec('c2', '炎帝', [], '老者');
    const chars = [lin, yan];
    const text = '林动说道：「我来了。」炎帝笑道：「好，进来吧。」「多谢。」小动答道。';
    const rows = LOCAL.resolveLocalSpeakers(text, chars);
    eq(rows.length, 3, '识别 3 句对话');
    eq(rows.map((r) => r.characterName), ['林动', '炎帝', '林动'], '前置/后置引导语+别名识别');
    eq(rows.map((r) => r.voicePoolLabel), ['男青年', '老者', '男青年'], '声音池标签回填');
    ok(rows.every((r) => r.quoteOrdinal >= 0), '带章内引号序号');

    const ambiguous = '林动对炎帝说道：「别闹了。」';
    eq(LOCAL.resolveLocalSpeakers(ambiguous, chars).length, 0, '多个候选命中时保守跳过');

    const longAlias = new LOCAL.SpeakerCharacterSpec('c3', '小明明', [], '');
    const shortAlias = new LOCAL.SpeakerCharacterSpec('c4', '小明', [], '');
    const aliasText = '小明明说：「是我，不是小明。」';
    const ar = LOCAL.resolveLocalSpeakers(aliasText, [longAlias, shortAlias]);
    eq(ar.length, 1, '别名最长优先，仅唯一命中');
    eq(ar[0].characterId, 'c3', '归属于长别名角色');

    eq(LOCAL.resolveLocalSpeakers('「没人说话。」', chars).length, 0, '无引导语不瞎猜');
    eq(LOCAL.resolveLocalSpeakers(text, []).length, 0, '空人物档案返回空');

    // 古典白话 / 繁体小说：繁体动词与「又道 / 又問」等副词+动词引导语
    const sun = new LOCAL.SpeakerCharacterSpec('c5', '孙悟空', ['孫悟空', '悟空'], '');
    const zu = new LOCAL.SpeakerCharacterSpec('c6', '祖师', ['祖師'], '');
    const classic = '忽被祖師看見，叫孫悟空道：「弟子誠心聽講。」祖師又道：「你到洞中多少時了？」悟空又問：「如何？」';
    const cr = LOCAL.resolveLocalSpeakers(classic, [sun, zu]);
    eq(cr.length, 3, '繁体/副词引导语识别 3 句');
    eq(cr.map((r) => r.characterId), ['c6', 'c6', 'c5'],
      '「叫孫悟空道」排除宾语、回溯主语祖师，其余「又道/又問」归属正确');
  }

  console.log('\n[E] ReadAloudController 按段换引擎与缓存隔离');
  {
    const sink = new FakeSink();
    const eA = new FakeEngine('A');
    const eB = new FakeEngine('B');
    const cache = new MemoryCache();
    // 直接用带标记的正文（与 injectRoleMarkers 输出同形），聚焦控制器路由
    const marked = '林动说道：<<林动（男青年）>>「第一句。」炎帝笑道：<<炎帝（老者）>>「第二句。」';
    const syntax = new SYNTAX.CastSyntaxConfig();
    const ctrl = new CTRL.ReadAloudController(sink, eA,
      new FakeSource([{ title: '第1章', content: marked }]), cache);
    const cfg = new CTRL.ReadAloudControllerConfig();
    cfg.bookUrl = 'book-1';
    cfg.engineKey = 'httpTts:0';
    cfg.voice = 'default';
    cfg.speed = 1.0;
    cfg.autoNextChapter = false;
    ctrl.setConfig(cfg);
    ctrl.setSpeakText((raw) => SYNTAX.speakTextOf(syntax, raw));
    const choiceA = new CTRL.SpeechVoiceChoice();
    choiceA.engine = eA;
    choiceA.engineKey = 'httpTts:1';
    choiceA.voice = 'toneA';
    choiceA.voiceId = 'v-a';
    const choiceB = new CTRL.SpeechVoiceChoice();
    choiceB.engine = eB;
    choiceB.engineKey = 'cloud:2';
    choiceB.voice = 'toneB';
    choiceB.voiceId = 'v-b';
    ctrl.setVoiceRouter((raw) => raw.indexOf('林动') >= 0 ? choiceA : choiceB);

    const route1 = ctrl.voiceRouteOf('<<林动（男青年）>>「第一句。」');
    eq([route1.engineKey, route1.voice], ['httpTts:1', 'toneA'], 'voiceRouteOf 暴露诊断路由');
    await ctrl.start(0);
    await settle();
    await sink.fireEnd();
    await settle();
    await sink.fireEnd();
    await settle();
    eq(eA.calls.length, 1, '第一段用引擎 A');
    eq(eB.calls.length, 1, '第二段用引擎 B');
    eq(eA.calls[0].voice, 'toneA', '第一段音色 toneA');
    eq(eB.calls[0].voice, 'toneB', '第二段音色 toneB');
    ok(eA.calls[0].text.indexOf('<<') < 0, '角色标记已剥离再送 TTS');
    ok(cache.keys.length >= 2, '两段分别写缓存');
    ok(cache.keys[0] !== cache.keys[1], 'engineKey + voice 不同 → 缓存 key 隔离');

    ctrl.setVoiceRouter(null);
    eq(ctrl.voiceRouteOf('任意'), null, 'setVoiceRouter(null) 关闭多角色路由');
  }

  console.log('\n[F] AudioDownloadService 与播放共用按段路由');
  {
    const cache = new MemoryCache();
    const eA = new FakeEngine('A');
    const eB = new FakeEngine('B');
    const syntax = new SYNTAX.CastSyntaxConfig();
    const cfg = new CTRL.ReadAloudControllerConfig();
    cfg.bookUrl = 'book-2';
    cfg.engineKey = 'httpTts:0';
    cfg.voice = 'default';
    cfg.speed = 1.0;
    const dao = { async upsert() {}, async deleteChapter() {} };
    const marked = '<<林动（男青年）>>「第一句。」<<炎帝（老者）>>「第二句。」';
    const chapter = new CTRL.ReadAloudChapter(0, '第1章', marked);
    const routeOf = (raw, v) => {
      const r = new DOWNLOAD.AudioDownloadSegmentRoute();
      r.text = SYNTAX.speakTextOf(syntax, raw);
      if (raw.indexOf('林动') >= 0) {
        r.engine = eA;
        r.engineKey = 'httpTts:1';
        r.voice = 'toneA';
      } else {
        r.engine = eB;
        r.engineKey = 'cloud:2';
        r.voice = 'toneB';
      }
      return r;
    };
    const svc = new DOWNLOAD.AudioDownloadService(cache, eA, dao, cfg, routeOf);
    const res = await svc.downloadChapter('book-2', chapter, true);
    eq([res.saved, res.failed], [2, 0], '两段全部合成成功');
    eq(eA.calls.length, 1, '下载第一段走引擎 A');
    eq(eB.calls.length, 1, '下载第二段走引擎 B');
    ok(eA.calls[0].text.indexOf('<<') < 0, '下载文本已去角色标记');
    const expected = new CACHE.SpeechCacheKeySpec('book-2', 0, 0, 'httpTts:1', 'toneA',
      CACHE.SpeechCacheKeySpec.percentOf(1.0), CACHE.headSignatureOf('「第一句。」'));
    ok(cache.data.has(CACHE.SpeechCache.canonical(expected)), '下载缓存 key 与播放侧完全对齐');
  }

  console.log('\n[G] 同一引号内多段角色标记延续');
  {
    const syntax = new SYNTAX.CastSyntaxConfig();
    const markerZu = SYNTAX.markerTextOf(syntax, '祖师', '');
    const markerSun = SYNTAX.markerTextOf(syntax, '孙悟空', '');
    const raw = '祖師道：' + markerZu + '「那山喚名爛桃山。你既吃七次，想是七年了。你今要從我學些甚麼道？」'
      + '悟空道：' + markerSun + '「弟子誠心聽講。」旁白一句。';
    const r1 = PROP.propagateRoleMarkers(raw, syntax);
    eq(r1.inserted, 2, '长对白续段补 2 处标记');
    const segs = SPLIT.SpeechSplitter.split(r1.text);
    const roles = segs.map((s) => SYNTAX.speakPlanOf(syntax, s.text).role);
    eq(roles, ['祖师', '祖师', '祖师', '孙悟空', ''], '每段都能解析出正确角色，旁白不受影响');
    eq(SYNTAX.speakTextOf(syntax, r1.text), SYNTAX.speakTextOf(syntax, raw),
      '补标记不改变实际朗读文本');

    // 幂等：再跑一次不叠标记
    const r2 = PROP.propagateRoleMarkers(r1.text, syntax);
    eq(r2.inserted, 0, '重复调用幂等');
    eq(r2.text, r1.text, '重复调用文本不变');

    // 嵌套引号继承外层角色
    const nested = markerSun + '「『道』字門中有三百六十傍門。你學那一門？」';
    const rn = PROP.propagateRoleMarkers(nested, syntax);
    const nsegs = SPLIT.SpeechSplitter.split(rn.text);
    eq(nsegs.map((s) => SYNTAX.speakPlanOf(syntax, s.text).role), ['孙悟空', '孙悟空'],
      '内层嵌套引号续段继承同一角色');

    // 标记插在开引号之后也能延续
    const afterOpen = '「' + markerZu + '第一句。第二句。」';
    const ra = PROP.propagateRoleMarkers(afterOpen, syntax);
    const asegs = SPLIT.SpeechSplitter.split(ra.text);
    eq(asegs.map((s) => SYNTAX.speakPlanOf(syntax, s.text).role), ['祖师', '祖师'],
      '标记在开引号之后同样延续到续段');
  }

  console.log(`\n═════ ${pass} 通过 / ${fail} 失败 ═════`);
  process.exit(fail === 0 ? 0 : 1);
}

main().catch((e) => {
  console.log('测试脚本自身异常: ' + (e && e.stack ? e.stack : e));
  process.exit(2);
});
