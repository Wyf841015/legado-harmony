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
ok('卡片进程读 Preferences', ability.includes("getPreferencesSync(ctx, { name: STORE_NAME })"));
ok('应用侧写同名 Store', reader.includes("{ name: 'legado_widget_data' }"));
ok('写书名', reader.includes("prefs.putSync('bookName'"));
ok('写章节', reader.includes("prefs.putSync('chapterTitle'"));
ok('写完 flushSync', reader.includes('prefs.flushSync()'));
ok('自动保存时触发', reader.includes('this.syncWidgetSnapshot();'));

console.log(`\n合计 ${pass + fail} 项：${pass} 通过 / ${fail} 失败\n`);
process.exit(fail > 0 ? 1 : 0);
