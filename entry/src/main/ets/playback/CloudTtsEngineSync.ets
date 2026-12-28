/**
 * 云 TTS 引擎同步：DB（cloud_tts_engines / read_aloud_voices）→ TtsEngineStore。
 *
 * CloudTtsEnginesPage 把引擎写进 DB，而朗读链路只认 TtsEngineStore（<filesDir>/tts_engines.json）。
 * 不在中间做这一跳，页面里配好的引擎不会出现在朗读页的引擎列表里 —— 表现为「保存了但不生效」。
 */
import { DbProvider } from '../data/db/DbProvider';
import { CloudTtsEngineDao, ReadAloudVoiceDao } from '../data/dao/TtsDao';
import { CloudTtsEngineEntity } from '../core/CloudTtsEngineEntity';
import { ReadAloudSpeech } from '../core/ReadAloudSpeech';
import { TtsEngineStore } from './TtsEngineStore';
import { relationalStore } from '@kit.ArkData';

export class CloudTtsEngineSync {
  /** 幂等：每次朗读页进入 / 云引擎页刷新 / 开关切换后调用 */
  static async sync(): Promise<void> {
    const store: TtsEngineStore = TtsEngineStore.shared();
    try {
      await store.load();
      const db: relationalStore.RdbStore = await DbProvider.awaitStore();
      const engineDao: CloudTtsEngineDao = new CloudTtsEngineDao(db);
      const voiceDao: ReadAloudVoiceDao = new ReadAloudVoiceDao(db);
      const entities: CloudTtsEngineEntity[] = await engineDao.enabledOnly();
      const allVoices: ReadAloudSpeech[] = await voiceDao.list('');
      const byEngine: Map<string, string[]> = new Map<string, string[]>();
      for (let i: number = 0; i < allVoices.length; i++) {
        const v: ReadAloudSpeech = allVoices[i];
        if (v.engineType !== 'CLOUD' || !v.enabled || v.excluded || v.speakerId.trim().length === 0) {
          continue;
        }
        let list: string[] | undefined = byEngine.get(v.engineId);
        if (list === undefined) {
          list = [];
          byEngine.set(v.engineId, list);
        }
        if (list.indexOf(v.speakerId) < 0) {
          list.push(v.speakerId);
        }
      }
      await store.applyCloudEntities(entities, byEngine);
    } catch (raw) {
      // 同步失败不能拦住朗读：保留已有 store 配置，最多是云引擎列表没更新
      console.warn('[CloudTtsEngineSync] 同步云引擎失败: ' + `${raw}`);
    }
  }
}
