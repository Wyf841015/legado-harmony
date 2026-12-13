/**
 * A1 回归：「继续阅读」服务卡片链路。
 * 卡片 UI 有平台语法限制，Node 里跑不起来；这里锁住配置 + 数据写入 + 读回三段。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const ROOT = path.join(__dirname, '..');
const read = (p) => fs.readFileSync(path.join(ROOT, p), 'utf8');

const cfg = JSON.parse(read('entry/src/main/resources/base/profile/form_config.json'));
const moduleCfg = read('entry/src/main/module.json5');
const ability = read('entry/src/main/ets/entryformability/EntryFormAbility.ets');
const card = read('entry/src/main/ets/widget/pages/ContinueReadCard.ets');
const reader = read('entry/src/main/ets/pages/ReaderPage.ets');
const abilitySrc = read('entry/src/main/ets/entryability/EntryAbility.ets');
const shelf = read('entry/src/main/ets/pages/BookshelfPage.ets');
const snapshotSrc = read('entry/src/main/ets/utils/WidgetSnapshot.ets');

let pass = 0, fail = 0;
function ok(name, cond) {
  if (cond) { pass++; console.log(`  ✓ ${name}`); }
  else { fail++; console.log(`  ✗ ${name}`); }
}

console.log('\n== 1. form_config ==');
ok('有 ContinueReadCard 配置', cfg.forms.some((f) => f.name === 'ContinueReadCard'));
ok('ArkTS 卡片语法', cfg.forms[0].uiSyntax === 'arkts');
ok('默认卡片', cfg.forms[0].isDefault === true);
ok('支持 2*4', cfg.forms[0].supportDimensions.includes('2*4'));
ok('定时刷新开启', cfg.forms[0].updateEnabled === true);
ok('renderingMode autoColor（锁屏可用）', cfg.forms[0].renderingMode === 'autoColor');

console.log('\n== 2. 注册与生命周期 ==');
ok('module 注册 EntryFormAbility', moduleCfg.includes('"name": "EntryFormAbility"'));
ok('type=form', moduleCfg.includes('"type": "form"'));
ok('metadata 指向 form_config', moduleCfg.includes('"resource": "$profile:form_config"'));
ok('onAddForm 实现', ability.includes('onAddForm(want: Want)'));
ok('onUpdateForm 实现', ability.includes('onUpdateForm(formId: string)'));
ok('定时刷新调用 updateForm', ability.includes('formProvider.updateForm('));

console.log('\n== 3. 卡片 UI 平台约束 ==');
ok('@Entry @Component', card.includes('@Entry') && card.includes('@Component'));
ok('只用 @LocalStorageProp', card.includes('@LocalStorageProp') && !card.includes('@State'));
ok('不 import 业务模块', !card.split('\n').some((l) =>
    l.trim().startsWith('import ') && !l.includes('不能')));
ok('点击走 postCardAction', card.includes('postCardAction(this,'));
ok('跳转 EntryAbility', card.includes("abilityName: 'EntryAbility'"));

console.log('\n== 4. 数据源 ==');
ok('卡片进程用统一快照工具', ability.includes('WidgetSnapshot.read(ctx)'));
ok('应用侧用统一快照工具', reader.includes('WidgetSnapshot.syncFromReader('));
ok('主动推送卡片（公共入口内）', snapshotSrc.includes('WidgetSnapshot.pushToForms(ctx, data)') && reader.includes('WidgetSnapshot.syncFromReader('));
ok('onAddForm 登记 formId', ability.includes('WidgetSnapshot.addFormId('));
ok('onRemoveForm 注销 formId', ability.includes('WidgetSnapshot.removeFormId('));
// 对齐官方 CardInfoRefresh：formIdList 走 Preferences + 每次清缓存读，系统 API 兜底
ok('推送走官方 formIdList', snapshotSrc.includes("FORM_IDS_KEY") && snapshotSrc.includes("getSync(FORM_IDS_KEY"));
ok('系统 API 兜底', snapshotSrc.includes('getPublishedRunningFormInfos'));
ok('读前清缓存（官方正解）', snapshotSrc.includes('removePreferencesFromCacheSync'));
ok('addFormId 已恢复登记', snapshotSrc.includes('static addFormId') && !snapshotSrc.includes('// 不再需要'));
ok('统一工具存在', fs.existsSync(path.join(ROOT, 'entry/src/main/ets/utils/WidgetSnapshot.ets')));
ok('空快照占位去重', snapshotSrc.includes("bookName: '', chapterTitle:"));
ok('写书名', snapshotSrc.includes("prefs.putSync('bookName'"));
ok('写章节', snapshotSrc.includes("prefs.putSync('chapterTitle'"));
ok('写完 flushSync', snapshotSrc.includes('prefs.flushSync()'));
ok('自动保存时触发', reader.includes('this.syncWidgetSnapshot();'));


console.log('\n== 5. 点击直达阅读 ==');
ok('快照带 bookUrl', snapshotSrc.includes("prefs.putSync('bookUrl'"));
ok('快照用 vm.bookUrl（非恒空的预留字段）', reader.includes('bookUrl: this.vm.bookUrl,'));
ok('卡片读 bookUrl', card.includes("@LocalStorageProp('bookUrl')"));
ok('点击传 continue_read', card.includes("target: 'continue_read'"));
ok('点击传 bookUrl', card.includes('bookUrl: this.bookUrl'));
ok('Ability 识别标记', abilitySrc.includes("target === 'continue_read'"));
ok('Ability 写标记', abilitySrc.includes("setOrCreate<boolean>('widgetContinueRead'"));
ok('书架按标记分支', shelf.includes("AppStorage.get<boolean>('widgetContinueRead')"));
ok('直达 openBook', shelf.includes('this.openBook(cell)'));
ok('冷启动保留 URL 待重试', shelf.includes('reload() 后重试'));
ok('用 vm.cells 找书（非 vm.books）', shelf.includes('this.vm.cells.find('));
ok('书已移除时清标记兜底', shelf.includes('已从书架移除'));
ok('加载完成后重试消费', shelf.includes('this.onLoaded();\n      this.consumePendingBookUrl();'));
console.log('\n== 优化点 ==');
ok('write 返回是否变化', /static write\(ctx: common\.Context, data: WidgetSnapshotData\): boolean/.test(snapshotSrc));
ok('重复内容直接 return false', snapshotSrc.includes('return false; // 内容没变'));
ok('仅在变化时推送', /if \(changed\)/.test(require('fs').readFileSync(path.join(ROOT, 'entry/src/main/ets/pages/ReaderPage.ets'),'utf8')));
ok('系统 API 兜底仅无 formId 时', snapshotSrc.includes('if (ids.length === 0) {\n      try {\n        const infos'));

console.log(`\n合计 ${pass + fail} 项：${pass} 通过 / ${fail} 失败\n`);
process.exit(fail > 0 ? 1 : 0);
