/**
 * 云 TTS 引擎/音色导入导出（viewmodel/CloudTtsIo.ets）单测。
 * 重点验证安全约定：导出文件绝不含密钥。
 */
const path = require('path');
const Module = require('module');
const U = require('./ai_test_util');
const { eq, ok, loadEts, ETS, STUBS } = U;

const KIT_STUBS = {
  '@kit.NetworkKit': { http: {} },
  '@kit.ArkTS': { util: {} },
  '@kit.BasicServicesKit': { BusinessError: class {} },
  '@kit.ArkData': { relationalStore: {}, preferences: {} },
  '@kit.AbilityKit': { common: {} },
  '@kit.ArkUI': {},
  '@kit.CoreFileKit': {},
  '@kit.CoreSpeechKit': {},
};
const origLoad = Module._load;
Module._load = function (request, parent, isMain) {
  if (KIT_STUBS[request] !== undefined) {
    return KIT_STUBS[request];
  }
  if (typeof request === 'string' && (request.startsWith('@kit.') || request.endsWith('.so'))) {
    return {};
  }
  return origLoad.apply(this, arguments);
};

const IO = loadEts(path.join(ETS, 'viewmodel/CloudTtsIo.ets'));
const { exportCloudTtsJson, parseCloudTtsJson, CLOUD_TTS_EXPORT_TYPE } = IO;
const { CloudTtsEngineEntity } = loadEts(path.join(ETS, 'core/CloudTtsEngineEntity.ets'));
const { ReadAloudSpeech } = loadEts(path.join(ETS, 'core/ReadAloudSpeech.ets'));

function engine(id, name, apiKey, secretKey) {
  const e = CloudTtsEngineEntity.fromJson(JSON.stringify({
    id: id, name: name, provider: 'openai_speech',
    baseUrl: 'https://api.example.com/v1', apiKey: apiKey,
    secretKey: secretKey, model: 'tts-1', enabled: true
  }));
  return e;
}

function voice(id, name, engineId) {
  return ReadAloudSpeech.fromJson(JSON.stringify({
    id: id, engineType: 'cloud', engineId: engineId,
    speakerId: 'alloy', displayName: name, enabled: true
  }));
}

console.log('\n== 1. 导出：剔除密钥 ==');
{
  const text = exportCloudTtsJson(
    [engine('e1', 'OpenAI主号', 'sk-secret-123', 'sec-456')],
    [voice('v1', ' alloy 音色', 'e1')]
  );
  ok(text.indexOf('sk-secret-123') < 0, 'apiKey 不出现在导出文本');
  ok(text.indexOf('sec-456') < 0, 'secretKey 不出现在导出文本');
  ok(text.indexOf(CLOUD_TTS_EXPORT_TYPE) >= 0, '带格式标识');
  const root = JSON.parse(text);
  eq(root.type, CLOUD_TTS_EXPORT_TYPE, 'type 正确');
  eq(root.version, 1, 'version=1');
  eq(root.engines.length, 1, '1 个引擎');
  eq(root.voices.length, 1, '1 个音色');
  eq(root.engines[0].apiKey, '', '导出引擎 apiKey 为空');
  eq(root.engines[0].secretKey, '', '导出引擎 secretKey 为空');
  eq(root.engines[0].name, 'OpenAI主号', '其它字段保留');
}

console.log('\n== 2. 解析：包装格式 + 坏项跳过 ==');
{
  const text = JSON.stringify({
    type: CLOUD_TTS_EXPORT_TYPE, version: 1,
    engines: [
      { id: 'e1', name: 'A', baseUrl: 'https://a.test' },
      { id: 'e2', name: '', baseUrl: 'https://b.test' },      // 无名 → 跳过
      null                                                   // 坏项 → 跳过
    ],
    voices: [
      { id: 'v1', engineType: 'cloud', engineId: 'e1', displayName: '音色A' },
      { id: 'v2', engineType: 'cloud', engineId: 'e1' }       // 无名且无 speakerId → 跳过
    ]
  });
  const r = parseCloudTtsJson(text);
  eq(r.ok, true, '解析成功');
  eq(r.engines.length, 1, '只留 1 个合法引擎');
  eq(r.voices.length, 1, '只留 1 个合法音色');
  eq(r.skipped, 3, '3 个坏项被跳过');
  eq(r.total, 2, 'total=2');
  eq(r.engines[0].name, 'A', '引擎名字正确');
}

console.log('\n== 3. 解析：裸数组兼容老备份 ==');
{
  const text = JSON.stringify([
    { id: 'e1', name: 'A', baseUrl: 'https://a.test' },
    { id: 'e2', name: 'B', baseUrl: 'https://b.test' }
  ]);
  const r = parseCloudTtsJson(text);
  eq(r.ok, true, '裸数组解析成功');
  eq(r.engines.length, 2, '两个引擎');
  eq(r.voices.length, 0, '无音色');
}

console.log('\n== 4. 解析：错误输入 ==');
{
  eq(parseCloudTtsJson('').error, '内容为空', '空串');
  eq(parseCloudTtsJson('not json').error, '不是合法的 JSON', '非法 JSON');
  eq(parseCloudTtsJson('{}').error, '文件里没有引擎或音色', '空对象');
  const wrong = parseCloudTtsJson(JSON.stringify({ type: 'book-source', engines: [{}] }));
  ok(wrong.error.indexOf('不是云 TTS 配置') >= 0, '拒绝其它类型备份');
  ok(!wrong.ok, 'ok=false');
}

console.log('\n== 5. 往返：导出 → 解析 → 再导出 ==');
{
  const original = [engine('e1', '主号', 'sk-1', 'sec-1'), engine('e2', '备号', '', '')];
  const voices = [voice('v1', '音色A', 'e1'), voice('v2', '音色B', 'e2')];
  const text1 = exportCloudTtsJson(original, voices);
  const parsed = parseCloudTtsJson(text1);
  eq(parsed.engines.length, 2, '2 个引擎');
  eq(parsed.voices.length, 2, '2 个音色');
  eq(parsed.engines[0].apiKey, '', '密钥仍为空');
  const text2 = exportCloudTtsJson(parsed.engines, parsed.voices);
  eq(text2.indexOf('sk-1') < 0, true, '二次导出仍无密钥');
  eq(original[0].apiKey, 'sk-1', '原对象密钥未被改动');
  eq(original[0].secretKey, 'sec-1', '原对象第二密钥未被改动');
}

U.finish();
