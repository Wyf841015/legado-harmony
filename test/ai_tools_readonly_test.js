/**
 * AI 工具补齐测试 - 批次 1（只读工具）。
 * 验证 8 个新只读工具已暴露、executor 已接分支、写入确认边界未变。
 */
const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');

const E = path.join(__dirname, '../entry/src/main/ets/ai');
const calling = fs.readFileSync(path.join(E, 'AiToolCalling.ets'), 'utf8');
const exec = fs.readFileSync(path.join(E, 'AiToolExecutor.ets'), 'utf8');

let pass = 0, fail = 0;
function ok(name, cond) {
  if (cond) { pass++; console.log('  ✓ ' + name); }
  else { fail++; console.log('  ✗ ' + name); }
}

const readOnly = [
  'TOOL_GET_CHAPTER_WINDOW', 'TOOL_SEARCH_CHAPTER_CONTENT', 'TOOL_GET_AI_ARTIFACTS',
  'TOOL_SEARCH_BOOK_CHARACTERS', 'TOOL_GET_CHARACTER_PROFILE',
  'TOOL_SEARCH_BOOK_KNOWLEDGE', 'TOOL_GET_BOOK_OUTLINE', 'TOOL_RECALL_MEMORY'
];
const methods = [
  'getChapterWindow', 'searchChapterContent', 'getAiArtifacts',
  'searchBookCharacters', 'getCharacterProfile', 'searchBookKnowledge',
  'getBookOutline', 'recallMemory'
];

console.log('== 1. availableTools 暴露的工具总数 ==');
const avail = calling.slice(calling.indexOf('export function availableTools'),
  calling.indexOf('/** 工具名是否在本工程暴露'));
const pushes = (avail.match(/out\.push\(new AiToolDefinition/g) || []).length;
// 15 = 7 原有只读 + 8 个本批次补齐；之后又接了人物/知识库/大纲/记忆的 7 个写入类，
// 现在是 22。本文件只关心「只读工具都还在」，总数用常量口径核对，避免数字互相漂。
ok(`工具定义数量 = 22（实际 ${pushes}）`, pushes === 22);
for (const c of readOnly) {
  ok(`${c} 已暴露`, avail.includes(c));
}

console.log('== 2. executor 分支 + 方法 ==');
for (let i = 0; i < methods.length; i++) {
  ok(`${methods[i]} 有 case`, exec.includes(`case ${readOnly[i]}:`));
  ok(`${methods[i]} 有实现`, exec.includes(`private async ${methods[i]}(`));
}

console.log('== 3. DAO 注入 + 确认边界 ==');
ok('5 个 BookLoreDao 已注入', ['CharacterProfileDao', 'CharacterEventDao',
  'CharacterRelationDao', 'KnowledgeEntryDao', 'OutlineNodeDao'].every(x => exec.includes(x)));
ok('store 字段已保存（AI 产物/记忆查询需要）', /private store: relationalStore\.RdbStore \| null/.test(exec));
const confirm = calling.slice(calling.indexOf('export const CONFIRM_TOOLS'),
  calling.indexOf('export function requiresConfirmation'));
const confirmCount = (confirm.match(/TOOL_SAVE_|TOOL_DELETE_/g) || []).length;
ok(`写入确认工具仍 8 个（实际 ${confirmCount}）`, confirmCount === 8);
ok('recall_memory 不是写入工具', !confirm.includes('TOOL_RECALL_MEMORY'));

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
if (fail > 0) process.exit(1);
