/**
 * 「继续阅读」服务卡片数据源。
 *
 * 快照数据（书名/章节/进度）写 Preferences：主进程是唯一写者；
 * 卡片进程 onAddForm/onUpdateForm 读它兜底。
 *
 * 卡片 formId 绝不再经 Preferences 跨进程传递 —— 官方明确「Preferences 不支持
 * 多进程」，且 getPreferencesSync 有实例缓存：卡片进程写入的 formIds 主进程
 * 读不到（或被整份快照覆盖），导致主动推送从不对卡片生效，只能等系统定时
 * 刷新（updateDuration=1 = 30 分钟），表现为「卡片内容不更新」。
 * 现在用系统 API getPublishedRunningFormInfos() 实时拿所有已添加卡片的 formId。
 */
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import formProvider from '@ohos.app.form.formProvider';
import formBindingData from '@ohos.app.form.formBindingData';
import formInfo from '@ohos.app.form.formInfo';

const STORE_NAME: string = 'legado_widget_data';

/** ArkTS 要求对象字面量必须有显式类型 */
export interface WidgetSnapshotData {
  bookName: string;
  chapterTitle: string;
  progressText: string;
  bookUrl: string;
}

export class WidgetSnapshot {
  /** 空快照：占位文案只放一处，避免卡片标题与书名都显示「继续阅读」 */
  static empty(): WidgetSnapshotData {
    const d: WidgetSnapshotData = {
      bookName: '', chapterTitle: '打开应用，选一本书开始阅读', progressText: '', bookUrl: '',
    };
    return d;
  }

  /** 主进程写快照（单写者，不与卡片进程共享这些 key） */
  static write(ctx: common.Context, data: WidgetSnapshotData): void {
    const prefs: preferences.Preferences = preferences.getPreferencesSync(ctx, { name: STORE_NAME });
    prefs.putSync('bookName', data.bookName);
    prefs.putSync('chapterTitle', data.chapterTitle);
    prefs.putSync('progressText', data.progressText);
    prefs.putSync('bookUrl', data.bookUrl);
    prefs.flushSync();
  }

  /** 卡片进程读快照：读前清缓存，确保拿到主进程刚落盘的值 */
  static read(ctx: common.Context): WidgetSnapshotData {
    const out: WidgetSnapshotData = WidgetSnapshot.empty();
    try {
      preferences.removePreferencesFromCacheSync(ctx, STORE_NAME);
      const prefs: preferences.Preferences = preferences.getPreferencesSync(ctx, { name: STORE_NAME });
      const b: preferences.ValueType = prefs.getSync('bookName', '');
      const c: preferences.ValueType = prefs.getSync('chapterTitle', '');
      const p: preferences.ValueType = prefs.getSync('progressText', '');
      const u: preferences.ValueType = prefs.getSync('bookUrl', '');
      if (typeof b === 'string' && b.length > 0) out.bookName = b;
      if (typeof c === 'string' && c.length > 0) out.chapterTitle = c;
      if (typeof p === 'string' && p.length > 0) out.progressText = p;
      if (typeof u === 'string' && u.length > 0) out.bookUrl = u;
    } catch (raw) {
      // 读不到就保留占位，不让卡片白屏
    }
    return out;
  }

  /**
   * 兼容保留：onAddForm/onRemoveForm 仍会调，但 formId 不再用于推送
   * （推送改走 getPublishedRunningFormInfos，见下）。留空实现避免改动 Ability。
   */
  static addFormId(ctx: common.Context, formId: string): void {
    // 不再需要：formId 由系统 API 实时查询
  }

  static removeFormId(ctx: common.Context, formId: string): void {
    // 不再需要：formId 由系统 API 实时查询
  }

  /**
   * 主动推送快照给所有已添加的卡片（updateDuration=1 是 30 分钟，太慢）。
   * formId 来自系统 API，跨进程可靠；失败只记日志，不影响阅读。
   */
  static async pushToForms(data: WidgetSnapshotData): Promise<void> {
    let infos: formInfo.RunningFormInfo[];
    try {
      infos = await formProvider.getPublishedRunningFormInfos();
    } catch (raw) {
      console.warn('[Widget] getRunningFormInfos failed: ' + `${raw}`);
      return;
    }
    if (infos.length === 0) {
      return;
    }
    const binding: formBindingData.FormBindingData = formBindingData.createFormBindingData({
      bookName: data.bookName,
      chapterTitle: data.chapterTitle,
      progressText: data.progressText,
      bookUrl: data.bookUrl,
    });
    let pushed: number = 0;
    for (let i = 0; i < infos.length; i++) {
      try {
        await formProvider.updateForm(infos[i].formId, binding);
        pushed++;
      } catch (raw) {
        console.warn('[Widget] updateForm failed: ' + `${raw}`);
      }
    }
    if (pushed > 0) {
      console.info('[Widget] pushed snapshot to ' + pushed + ' card(s): ' + data.chapterTitle);
    }
  }
}
