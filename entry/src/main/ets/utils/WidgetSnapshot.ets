/**
 * 「继续阅读」服务卡片数据源。
 *
 * 参照华为官方 CardInfoRefresh 示例（2024）的做法：
 *  - formId 在 onAddForm 时写 Preferences（formIdList），onRemoveForm 时删除；
 *  - 主进程要推送时，必须先 removePreferencesFromCacheSync 再 get，
 *    否则拿到的是进程内缓存的旧实例 —— 官方明确：多进程共享首选项必须清缓存，
 *    这正是「卡片内容不更新」的根因（之前推送从不清缓存，formIds 永远读不到）。
 *  - 快照数据同样写 Preferences，卡片进程读时也走同一个清缓存入口。
 *
 * 额外用 getPublishedRunningFormInfos()（API 20+）兜底：系统层的运行态卡片列表
 * 能补上因异常没登记进 formIdList 的卡片，两条路合并去重，确保不漏推。
 */
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import formProvider from '@ohos.app.form.formProvider';
import formBindingData from '@ohos.app.form.formBindingData';
import formInfo from '@ohos.app.form.formInfo';

const STORE_NAME: string = 'legado_widget_data';
const FORM_IDS_KEY: string = 'formIdList';

/** ArkTS 要求对象字面量必须有显式类型 */
export interface WidgetSnapshotData {
  bookName: string;
  chapterTitle: string;
  progressText: string;
  bookUrl: string;
}

export class WidgetSnapshot {
  /** 上次写入/推送的快照，用于去重：数据没变就不写盘、不推 IPC */
  private static lastSnapshot: WidgetSnapshotData | null = null;

  /** 空快照：占位文案只放一处，避免卡片标题与书名都显示「继续阅读」 */
  static empty(): WidgetSnapshotData {
    const d: WidgetSnapshotData = {
      bookName: '', chapterTitle: '打开应用，选一本书开始阅读', progressText: '', bookUrl: '',
    };
    return d;
  }

  /**
   * 取 Preferences 实例 —— 官方 CardInfoRefresh 的标准做法：
   * 每次都先 removePreferencesFromCacheSync，保证读到别的进程刚落盘的值。
   */
  private static open(ctx: common.Context): preferences.Preferences {
    preferences.removePreferencesFromCacheSync(ctx, STORE_NAME);
    return preferences.getPreferencesSync(ctx, { name: STORE_NAME });
  }

  /** 主进程写快照（单写者，不与卡片进程共享这些 key） */
  /** @returns 内容是否真的变了（上层据此决定是否推送，省无意义的 IPC） */
  static write(ctx: common.Context, data: WidgetSnapshotData): boolean {
    const last: WidgetSnapshotData | null = WidgetSnapshot.lastSnapshot;
    if (last !== null && last.bookName === data.bookName && last.chapterTitle === data.chapterTitle
      && last.progressText === data.progressText && last.bookUrl === data.bookUrl) {
      return false; // 内容没变：不写盘、不推送
    }
    WidgetSnapshot.lastSnapshot = data;
    const prefs: preferences.Preferences = WidgetSnapshot.open(ctx);
    prefs.putSync('bookName', data.bookName);
    prefs.putSync('chapterTitle', data.chapterTitle);
    prefs.putSync('progressText', data.progressText);
    prefs.putSync('bookUrl', data.bookUrl);
    prefs.flushSync();
    return true;
  }

  /** 卡片进程读快照：清缓存后读，确保拿到主进程刚落盘的值 */
  static read(ctx: common.Context): WidgetSnapshotData {
    const out: WidgetSnapshotData = WidgetSnapshot.empty();
    try {
      const prefs: preferences.Preferences = WidgetSnapshot.open(ctx);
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

  /** onAddForm：登记 formId（官方 CardInfoRefresh 的 formIdList 做法） */
  static addFormId(ctx: common.Context, formId: string): void {
    if (formId.length === 0) {
      return;
    }
    try {
      const prefs: preferences.Preferences = WidgetSnapshot.open(ctx);
      const raw: preferences.ValueType = prefs.getSync(FORM_IDS_KEY, [] as string[]);
      const ids: string[] = Array.isArray(raw) ? (raw as string[]) : [];
      if (ids.indexOf(formId) < 0) {
        ids.push(formId);
        prefs.putSync(FORM_IDS_KEY, ids);
        prefs.flushSync();
      }
    } catch (raw) {
      console.warn('[Widget] addFormId failed: ' + `${raw}`);
    }
  }

  /** onRemoveForm：注销 formId */
  static removeFormId(ctx: common.Context, formId: string): void {
    try {
      const prefs: preferences.Preferences = WidgetSnapshot.open(ctx);
      const raw: preferences.ValueType = prefs.getSync(FORM_IDS_KEY, [] as string[]);
      const ids: string[] = Array.isArray(raw) ? (raw as string[]) : [];
      const idx: number = ids.indexOf(formId);
      if (idx >= 0) {
        ids.splice(idx, 1);
        prefs.putSync(FORM_IDS_KEY, ids);
        prefs.flushSync();
      }
    } catch (raw) {
      console.warn('[Widget] removeFormId failed: ' + `${raw}`);
    }
  }

  /**
   * 主动推送快照给所有已添加的卡片（updateDuration=1 是 30 分钟，太慢）。
   * formId 两条来源合并去重：
   *   ① 官方路径：清缓存后从 Preferences 读 formIdList
   *   ② 系统兜底：getPublishedRunningFormInfos() 补异常未登记的卡片
   */
  static async pushToForms(ctx: common.Context, data: WidgetSnapshotData): Promise<void> {
    const ids: string[] = [];
    try {
      const prefs: preferences.Preferences = WidgetSnapshot.open(ctx);
      const raw: preferences.ValueType = prefs.getSync(FORM_IDS_KEY, [] as string[]);
      if (Array.isArray(raw)) {
        for (const id of (raw as string[])) {
          if (id.length > 0 && ids.indexOf(id) < 0) {
            ids.push(id);
          }
        }
      }
    } catch (raw) {
      console.warn('[Widget] read formIds failed: ' + `${raw}`);
    }
    // 系统 API 兜底只在 Preferences 一个 formId 都没登记时才查（省一次 IPC）。
    // 正常路径 formIdList 已有卡片，无需再查。
    if (ids.length === 0) {
      try {
        const infos: formInfo.RunningFormInfo[] = await formProvider.getPublishedRunningFormInfos();
        for (const info of infos) {
          if (ids.indexOf(info.formId) < 0) {
            ids.push(info.formId);
          }
        }
      } catch (raw) {
        console.warn('[Widget] getRunningFormInfos failed: ' + `${raw}`);
      }
    }
    if (ids.length === 0) {
      return;
    }
    const binding: formBindingData.FormBindingData = formBindingData.createFormBindingData({
      bookName: data.bookName,
      chapterTitle: data.chapterTitle,
      progressText: data.progressText,
      bookUrl: data.bookUrl,
    });
    let pushed: number = 0;
    for (const id of ids) {
      try {
        await formProvider.updateForm(id, binding);
        pushed++;
      } catch (raw) {
        console.warn('[Widget] updateForm failed: ' + `${raw}`);
      }
    }
    if (pushed > 0) {
      console.info('[Widget] pushed snapshot to ' + pushed + ' card(s): ' + data.chapterTitle);
    }
  }

  /**
   * 各阅读页统一入口（文字/漫画/音频/视频都调它）：写快照 + 内容变了才推卡片。
   * 封装去重与 IPC 判断，调用方只管传自己的进度文案。
   * 失败静默，绝不影响翻页/播放。
   */
  static syncFromReader(ctx: common.Context, bookName: string, chapterTitle: string,
    progressText: string, bookUrl: string): void {
    if (bookUrl.length === 0) {
      return; // 书还没打开，不写空快照覆盖已有卡片
    }
    try {
      const data: WidgetSnapshotData = {
        bookName: bookName,
        chapterTitle: chapterTitle.length > 0 ? chapterTitle : '继续阅读',
        progressText: progressText,
        bookUrl: bookUrl,
      };
      const changed: boolean = WidgetSnapshot.write(ctx, data);
      if (changed) {
        WidgetSnapshot.pushToForms(ctx, data).catch((): void => {});
      }
    } catch (raw) {
      console.warn('[Widget] syncFromReader failed: ' + `${raw}`);
    }
  }
}
