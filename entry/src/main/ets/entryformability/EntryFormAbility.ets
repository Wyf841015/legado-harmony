import FormExtensionAbility from '@ohos.app.form.FormExtensionAbility';
import formBindingData from '@ohos.app.form.formBindingData';
import { common, Want } from '@kit.AbilityKit';
import formProvider from '@ohos.app.form.formProvider';
import { WidgetSnapshot, WidgetSnapshotData } from '../utils/WidgetSnapshot';
import formInfo from '@ohos.app.form.formInfo';

function readSnapshot(ctx: common.Context): formBindingData.FormBindingData {
  const data: WidgetSnapshotData = WidgetSnapshot.read(ctx);
  return formBindingData.createFormBindingData({
    bookName: data.bookName,
    chapterTitle: data.chapterTitle,
    progressText: data.progressText,
    bookUrl: data.bookUrl,
  });
}

export default class EntryFormAbility extends FormExtensionAbility {
  onAddForm(want: Want): formBindingData.FormBindingData {
    const formId: string = want.parameters?.[formInfo.FormParam.IDENTITY_KEY] as string ?? '';
    WidgetSnapshot.addFormId(this.context, formId);
    return readSnapshot(this.context);
  }

  onUpdateForm(formId: string): void {
    const data: formBindingData.FormBindingData = readSnapshot(this.context);
    formProvider.updateForm(formId, data).catch((raw: ESObject): void => {
      console.warn('[Form] update failed: ' + `${raw}`);
    });
  }

  onRemoveForm(formId: string): void {
    WidgetSnapshot.removeFormId(this.context, formId);
  }
}
