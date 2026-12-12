/**
 * 「继续阅读」服务卡片数据源。
 *
 * 两条路径：
 *  1. 应用主进程翻页时写 Preferences + 主动 updateForm 推给所有已添加卡片；
 *  2. 卡片进程 onAddForm 时读 Preferences 兜底（刚添加时主应用未打开过书的场景）。
 * Preferences 仅作兜底：真正保证实时性的是 updateForm 推送。
 */
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import formProvider from '@ohos.app.form.formProvider';
import formBindingData from '@ohos.app.form.formBindingData';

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

  static write(ctx: common.Context, data: WidgetSnapshotData): void {
    const prefs: preferences.Preferences = preferences.getPreferencesSync(ctx, { name: STORE_NAME });
    prefs.putSync('bookName', data.bookName);
    prefs.putSync('chapterTitle', data.chapterTitle);
    prefs.putSync('progressText', data.progressText);
    prefs.putSync('bookUrl', data.bookUrl);
    prefs.flushSync();
  }

  static read(ctx: common.Context): WidgetSnapshotData {
    const out: WidgetSnapshotData = WidgetSnapshot.empty();
    try {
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

  /** 卡片添加时登记 formId（onAddForm 回调），供主进程主动推送 */
  static addFormId(ctx: common.Context, formId: string): void {
    if (formId.length === 0) {
      return;
    }
    const prefs: preferences.Preferences = preferences.getPreferencesSync(ctx, { name: STORE_NAME });
    const raw: preferences.ValueType = prefs.getSync('formIds', '');
    const ids: string[] = typeof raw === 'string' && raw.length > 0 ? raw.split(',') : [];
    if (ids.indexOf(formId) < 0) {
      ids.push(formId);
      prefs.putSync('formIds', ids.join(','));
      prefs.flushSync();
    }
  }

  /** 卡片移除时注销 formId */
  static removeFormId(ctx: common.Context, formId: string): void {
    const prefs: preferences.Preferences = preferences.getPreferencesSync(ctx, { name: STORE_NAME });
    const raw: preferences.ValueType = prefs.getSync('formIds', '');
    if (typeof raw !== 'string' || raw.length === 0) {
      return;
    }
    const ids: string[] = raw.split(',').filter((id: string): boolean => id.length > 0 && id !== formId);
    prefs.putSync('formIds', ids.join(','));
    prefs.flushSync();
  }

  /**
   * 主动刷新所有已添加的卡片实例（updateDuration=1 是 30 分钟，太慢）。
   * 失败静默：这是 UI 增强，不应影响阅读。
   */
  static async pushToForms(ctx: common.Context, data: WidgetSnapshotData): Promise<void> {
    try {
      const prefs: preferences.Preferences = preferences.getPreferencesSync(ctx, { name: STORE_NAME });
      const rawIds: preferences.ValueType = prefs.getSync('formIds', '');
      if (typeof rawIds !== 'string' || rawIds.length === 0) {
        return;
      }
      const ids: string[] = rawIds.split(',');
      const binding: formBindingData.FormBindingData = formBindingData.createFormBindingData({
        bookName: data.bookName,
        chapterTitle: data.chapterTitle,
        progressText: data.progressText,
        bookUrl: data.bookUrl,
      });
      for (let i = 0; i < ids.length; i++) {
        if (ids[i].length > 0) {
          await formProvider.updateForm(ids[i], binding);
        }
      }
    } catch (raw) {
      return;
    }
  }
}
