/**
 * 2026-12-08 阅读器菜单收口 —— 三条需求的源码级回归断言
 *
 *   1. 底栏第三格「翻译」→「分享」，并把分享排到最后一个动作位；
 *   2. 更多菜单里不再有重复的「目录」等底栏项；「替换净化」的过期说明
 *      「阅读器未接入」已改掉（正文净化其实一直在生效）；
 *   3. 「我的 → 设置」改成「阅读设置」，设置页标题同步，避免入口与标题对不上。
 *
 * 运行：node test/reader_menu_trim_test.js
 */
'use strict';

const fs = require('node:fs');
const path = require('node:path');
const ETS = path.resolve(__dirname, '..', 'entry/src/main/ets');

function read(rel) {
  return fs.readFileSync(path.join(ETS, rel), 'utf8');
}

const reader = read('pages/ReaderPage.ets');
const actions = read('core/ReaderActions.ets');
const myPage = read('pages/MyPage.ets');
const settings = read('pages/SettingsPage.ets');

/* 语义断言要看真实的 desc 字段，而不是源码文本 ——
   源码注释里允许出现「阅读器未接入」这种「历史文案」说明，用户看不到。 */
const RA = require('./ai_test_util').loadEts(path.join(ETS, 'core/ReaderActions.ets'));

let pass = 0;
let fail = 0;
function ok(cond, name, detail) {
  if (cond) {
    pass++;
    console.log(`  ✓ ${name}`);
  } else {
    fail++;
    console.log(`  ✗ ${name}${detail === undefined ? '' : ' → ' + detail}`);
  }
}

console.log('【1】底栏：翻译退出，分享接手并排最后');
ok(!/const TOOL_TRANSLATE\b/.test(reader), 'TOOL_TRANSLATE 常量已移除');
ok(/const TOOL_SHARE: number = 2;/.test(reader), 'TOOL_SHARE 常量存在');
const rowFrom = reader.indexOf('this.readerTool(TOOL_BACK)');
const rowTo = reader.indexOf('this.moreTool()', rowFrom);
const row = rowFrom >= 0 && rowTo > rowFrom ? reader.slice(rowFrom, rowTo) : '';
const order = [...row.matchAll(/this\.readerTool\((TOOL_\w+)\)/g)].map((m) => m[1]);
ok(order[order.length - 1] === 'TOOL_SHARE', '分享是底栏最后一个动作', order.join(','));
ok(order.includes('TOOL_SHARE') && !order.includes('TOOL_TRANSLATE'),
  '底栏有分享、不再渲染翻译');
ok(/id === TOOL_SHARE[\s\S]{0,60}return 'share'/.test(reader), 'TOOL_SHARE 映射到 share 动作');
ok(/aid === 'share'[\s\S]{0,160}this\.shareChapter\(\)/.test(reader), '点分享调 shareChapter()');
ok(/id === 'translate'[\s\S]{0,80}this\.openTranslate\(\)/.test(reader),
  '翻译仍可在「更多」里打开（功能没丢）');

console.log('\n【2】更多菜单：去重 + 修掉过期的「未接入」显示');
for (const id of ['back', 'toc', 'search', 'bookmark', 'settings', 'readaloud', 'share']) {
  const m = actions.match(new RegExp(`id: '${id}'[\\s\\S]{0,600}?inTopBar: true, inMoreMenu: (true|false)`));
  ok(m !== null && m[1] === 'false', `'${id}' 在底栏，更多里不再重复`, m === null ? '找不到定义' : m[1]);
}
ok(/id: 'translate'[\s\S]{0,600}?inTopBar: false, inMoreMenu: true/.test(actions),
  '翻译退出底栏后仍留在更多菜单');
const staleDesc = RA.READER_ACTIONS
  .filter((a) => a.desc.indexOf('未接入') >= 0 || a.desc.indexOf('尚未实现') >= 0)
  .map((a) => a.id);
ok(staleDesc.length === 0, '没有动作的说明文案还写着「未接入 / 尚未实现」', staleDesc.join(','));
ok(/id: 'replace_rule'[\s\S]{0,800}?implemented: true/.test(actions),
  '替换净化保持可点（正文净化已生效）');
ok(actions.includes("desc: '替换规则已在正文生效；查看本章命中的规则并编辑'"),
  '替换净化说明改成「已在正文生效」');
// 角标保留通用机制，但默认仍是「未实现」，不会凭空冒出「未接入」角标
ok(/Text\(a\.pendingText === undefined \? '未实现' : a\.pendingText\)/.test(reader),
  '更多菜单角标默认「未实现」，仅在动作自带 pendingText 时才换词');

console.log('\n【3】我的 → 阅读设置，标题同步');
ok(/this\.mk\('阅读设置',\s*'[^']+',\s*'settings',\s*'pages\/SettingsPage',\s*true,\s*true\)/.test(myPage),
  '我的页入口文案是「阅读设置」且仍跳 SettingsPage');
ok(!/this\.mk\('设置',\s*'',\s*'settings',\s*'pages\/SettingsPage'/.test(myPage),
  '我的页不再有裸「设置」入口');
ok(/Text\('阅读设置'\)/.test(settings), '设置页标题同步为「阅读设置」');
ok(!/Text\('设置'\)/.test(settings), '设置页不再用旧标题');
ok(myPage.includes("'pages/AiSettingsPage'") && myPage.includes("'pages/CustomThemePage'"),
  'AI 设置 / 主题两个独立入口没被误改');

console.log(`\n结果：${pass} 通过 / ${fail} 失败`);
if (fail > 0) {
  process.exit(1);
}
