/**
 * 把 TtsEngineStore 中已配置引擎的音色同步进 read_aloud_voices。
 *
 * 之前只在 ReadAloudPage 启动朗读时同步，导致在「朗读引擎」页保存音色列表后，
 * 直接进「语音设置 → 音色池 → 添加成员」看不到新音色（read_aloud_voices 还是空）。
 * 这里抽成共享函数，引擎页刷新与语音设置页加载都调用它。
 */
import { relationalStore } from '@kit.ArkData';
import { ReadAloudSpeech, READ_ALOUD_MANAGED_BY_CONFIGURED_TTS } from '../core/ReadAloudSpeech';
import { buildEngineVoiceEntries, syncVoiceCatalog, VoiceCatalogEntry } from '../readaloud/SpeechVoiceRouter';
import { TtsEngineStore } from './TtsEngineStore';
import { ReadAloudVoiceDao } from '../data/dao/TtsDao';

export async function syncConfiguredTtsVoices(store: relationalStore.RdbStore): Promise<void> {
  const dao: ReadAloudVoiceDao = new ReadAloudVoiceDao(store);
  const entries: VoiceCatalogEntry[] = buildEngineVoiceEntries(
    TtsEngineStore.shared().listEnabled());
  const existing: ReadAloudSpeech[] = await dao.list('');
  const synced = syncVoiceCatalog(existing, entries,
    [READ_ALOUD_MANAGED_BY_CONFIGURED_TTS]);
  const byId: Map<string, ReadAloudSpeech> = new Map<string, ReadAloudSpeech>();
  for (let i: number = 0; i < existing.length; i++) {
    byId.set(existing[i].id, existing[i]);
  }
  for (let i: number = 0; i < synced.voices.length; i++) {
    const v: ReadAloudSpeech = synced.voices[i];
    const old: ReadAloudSpeech | undefined = byId.get(v.id);
    if (old === undefined || !sameVoiceRow(old, v)) {
      await dao.upsert(v);
    }
  }
}

function sameVoiceRow(a: ReadAloudSpeech, b: ReadAloudSpeech): boolean {
  return a.engineType === b.engineType && a.engineId === b.engineId
    && a.speakerId === b.speakerId && a.displayName === b.displayName
    && a.managedBy === b.managedBy && a.enabled === b.enabled
    && a.available === b.available && a.excluded === b.excluded
    && a.revision === b.revision;
}
