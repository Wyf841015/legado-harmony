/**
 * 服务卡片提供方：显示最近阅读进度，点击回到阅读页。
 *
 * 卡片进程与应用主进程隔离：只通过 Preferences（同 bundle 沙箱共享文件）
 * 读主应用在翻页时写下的进度快照，不直接访问 ViewModel / 数据库。
 */
import FormExtensionAbility from '@ohos.app.form.FormExtensionAbility';
import formBindingData from '@ohos.app.form.formBindingData';
import { preferences } from '@kit.ArkData';
import { common, Want } from '@kit.AbilityKit';
import formProvider from '@ohos.app.form.formProvider';

const STORE_NAME: string = 'legado_widget_data';
const KEY_BOOK: string = 'bookName';
const KEY_CHAPTER: string = 'chapterTitle';
const KEY_PROGRESS: string = 'progressText';
const KEY_BOOK_URL: string = 'bookUrl';

function readSnapshot(ctx: common.Context): formBindingData.FormBindingData {
  let book: string = '继续阅读';
  let chapter: string = '打开应用，选一本书开始阅读';
  let progress: string = '';
  let bookUrl: string = '';
  try {
    const prefs: preferences.Preferences = preferences.getPreferencesSync(ctx, { name: STORE_NAME });
    const b: preferences.ValueType = prefs.getSync(KEY_BOOK, '');
    const c: preferences.ValueType = prefs.getSync(KEY_CHAPTER, '');
    const p: preferences.ValueType = prefs.getSync(KEY_PROGRESS, '');
    const u: preferences.ValueType = prefs.getSync(KEY_BOOK_URL, '');
    if (typeof b === 'string' && b.length > 0) book = b;
    if (typeof c === 'string' && c.length > 0) chapter = c;
    if (typeof p === 'string' && p.length > 0) progress = p;
    if (typeof u === 'string' && u.length > 0) bookUrl = u;
  } catch (raw) {
    // 卡片不该因为读不到数据而白屏，保留占位文案
  }
  return formBindingData.createFormBindingData({
    bookName: book, chapterTitle: chapter, progressText: progress, bookUrl: bookUrl,
  });
}

export default class EntryFormAbility extends FormExtensionAbility {
  onAddForm(want: Want): formBindingData.FormBindingData {
    return readSnapshot(this.context);
  }

  onUpdateForm(formId: string): void {
    // 主动刷新：卡片框架定时调用，重新读快照推给卡片
    const data: formBindingData.FormBindingData = readSnapshot(this.context);
    formProvider.updateForm(formId, data).catch((raw: ESObject): void => {
      console.warn('[Form] update failed: ' + `${raw}`);
    });
  }

  onRemoveForm(formId: string): void {
    // 卡片被移除时无需清理共享数据；快照仍可被下次添加的卡片读取
  }
}
