/**
 * 云 TTS 引擎 + 音色的整表 JSON 导入/导出（纯函数，不碰数据库与文件系统）。
 *
 * 安全约定（与 CloudTtsEnginesPage 文件头一致）：
 *   apiKey / secretKey **一律不导出** —— 导出文件可能发给别人、传云盘、进备份，
 *   密钥一旦落进这些地方就等于泄露。导入后用户需在编辑页重新填密钥。
 *
 * 解析口径与小规则 IO 一致：
 *   · 接受裸数组（视为引擎）或 {type,version,engines,voices} 包装；
 *   · 单条坏数据跳过而不是整份失败（skipped++）；
 *   · optionsJson 兼容字符串/对象两种形态（由实体 fromJson 处理）。
 */

import { CloudTtsEngineEntity } from '../core/CloudTtsEngineEntity';
import { ReadAloudSpeech } from '../core/ReadAloudSpeech';

/** 导出格式标识，避免把普通书源备份误当云 TTS 配置导入 */
export const CLOUD_TTS_EXPORT_TYPE: string = 'legado-cloud-tts';
export const CLOUD_TTS_EXPORT_VERSION: number = 1;

export class CloudTtsParseResult {
  engines: CloudTtsEngineEntity[] = [];
  voices: ReadAloudSpeech[] = [];
  skipped: number = 0;
  error: string = '';

  get ok(): boolean {
    return this.error.length === 0;
  }

  get total(): number {
    return this.engines.length + this.voices.length;
  }
}

/**
 * 导出为 JSON。密钥字段被清空；调用方不应把导出的文本再写回含密钥的原实体。
 */
export function exportCloudTtsJson(engines: CloudTtsEngineEntity[],
  voices: ReadAloudSpeech[]): string {
  const safeEngines: CloudTtsEngineEntity[] = [];
  for (let i = 0; i < engines.length; i++) {
    // 从 JSON 往返一份副本再清密钥，避免改到页面/DAO 持有的原对象
    const copy: CloudTtsEngineEntity = CloudTtsEngineEntity.fromJson(engines[i].toJson());
    copy.apiKey = '';
    copy.secretKey = '';
    safeEngines.push(copy);
  }
  const safeVoices: ReadAloudSpeech[] = [];
  for (let i = 0; i < voices.length; i++) {
    safeVoices.push(ReadAloudSpeech.fromJson(voices[i].toJson()));
  }
  return JSON.stringify({
    type: CLOUD_TTS_EXPORT_TYPE,
    version: CLOUD_TTS_EXPORT_VERSION,
    engines: safeEngines,
    voices: safeVoices
  });
}

/** 解析导入文本；坏项跳过并计数 */
export function parseCloudTtsJson(text: string): CloudTtsParseResult {
  const out: CloudTtsParseResult = new CloudTtsParseResult();
  const trimmed: string = text === null || text === undefined ? '' : text.trim();
  if (trimmed.length === 0) {
    out.error = '内容为空';
    return out;
  }
  let root: ESObject;
  try {
    root = JSON.parse(trimmed);
  } catch (e) {
    out.error = '不是合法的 JSON';
    return out;
  }
  if (root === null || root === undefined) {
    out.error = '解析结果为空';
    return out;
  }

  let rawEngines: ESObject[] = [];
  let rawVoices: ESObject[] = [];
  if (Array.isArray(root)) {
    // 裸数组按「引擎列表」兼容老备份
    rawEngines = root as ESObject[];
  } else {
    const obj: Record<string, ESObject> = root as Record<string, ESObject>;
    const type: string = typeof obj['type'] === 'string' ? `${obj['type']}` : '';
    if (type.length > 0 && type !== CLOUD_TTS_EXPORT_TYPE) {
      out.error = `不是云 TTS 配置（type=${type}）`;
      return out;
    }
    if (Array.isArray(obj['engines'])) {
      rawEngines = obj['engines'] as ESObject[];
    }
    if (Array.isArray(obj['voices'])) {
      rawVoices = obj['voices'] as ESObject[];
    }
  }
  if (rawEngines.length === 0 && rawVoices.length === 0) {
    out.error = '文件里没有引擎或音色';
    return out;
  }

  for (let i = 0; i < rawEngines.length; i++) {
    const raw: ESObject = rawEngines[i];
    if (raw === null || typeof raw !== 'object') {
      out.skipped++;
      continue;
    }
    try {
      const engine: CloudTtsEngineEntity = CloudTtsEngineEntity.fromJson(JSON.stringify(raw));
      if (engine.name.trim().length === 0 || engine.baseUrl.trim().length === 0) {
        out.skipped++;
        continue;
      }
      out.engines.push(engine);
    } catch (e) {
      out.skipped++;
    }
  }
  for (let i = 0; i < rawVoices.length; i++) {
    const raw: ESObject = rawVoices[i];
    if (raw === null || typeof raw !== 'object') {
      out.skipped++;
      continue;
    }
    try {
      const voice: ReadAloudSpeech = ReadAloudSpeech.fromJson(JSON.stringify(raw));
      if (voice.displayName.trim().length === 0 && voice.speakerId.trim().length === 0) {
        out.skipped++;
        continue;
      }
      out.voices.push(voice);
    } catch (e) {
      out.skipped++;
    }
  }
  return out;
}
