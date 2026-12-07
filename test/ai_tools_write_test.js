/**
 * AI 工具补齐测试 - 批次 2（写入工具）。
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

const tools = [
  ['TOOL_SAVE_BOOK_CHARACTER_PROFILE', 'saveCharacterProfile'],
  ['TOOL_SAVE_BOOK_CHARACTER_EVENT', 'saveCharacterEvent'],
  ['TOOL_SAVE_BOOK_CHARACTER_RELATION', 'saveCharacterRelation'],
  ['TOOL_SAVE_BOOK_KNOWLEDGE_ENTRY', 'saveKnowledgeEntry'],
  ['TOOL_SAVE_BOOK_OUTLINE_NODE', 'saveOutlineNode'],
  ['TOOL_SAVE_MEMORY', 'saveMemory'],
  ['TOOL_DELETE_MEMORY', 'deleteMemory']
];

console.log('== 1. availableTools 共 22 个 ==');
const avail = calling.slice(calling.indexOf('export function availableTools'),
  calling.indexOf('/** 工具名是否在本工程暴露'));
const pushes = (avail.match(/out\.push\(new AiToolDefinition/g) || []).length;
ok(`工具定义数量 = 22（实际 ${pushes}）`, pushes === 22);

console.log('== 2. 7 个写入工具已定义 + 确认 ==');
const confirm = calling.slice(calling.indexOf('export const CONFIRM_TOOLS'),
  calling.indexOf('export function requiresConfirmation'));
for (const [c] of tools) {
  ok(`${c} 已暴露`, avail.includes(c));
  ok(`${c} 需确认`, confirm.includes(c));
}

console.log('== 3. executeWrite switch + 方法 ==');
for (const [c, m] of tools) {
  ok(`${m} 有 case`, exec.includes(`case ${c}:`));
  ok(`${m} 有实现`, exec.includes(`private async ${m}(`));
}
ok('原有 save_ai_artifact 仍在 switch', exec.includes('case TOOL_SAVE_AI_ARTIFACT:'));
ok('写入前校验 isAvailableTool + requiresConfirmation',
  /!isAvailableTool\(call\.name\) \|\| !requiresConfirmation\(call\.name\)/.test(exec));

console.log('== 4. 写入落地方式 ==');
ok('人物/知识走 DAO.insert（4 处）', (exec.match(/await dao\.insert\(/g) || []).length === 4);
ok('大纲走 SQL（OutlineNodeDao 无 insert）',
  /INSERT OR REPLACE INTO `book_outline_nodes`/.test(exec));
ok('记忆走 SQL（INSERT OR REPLACE / DELETE）',
  /INSERT OR REPLACE INTO `ai_memory`/.test(exec) && /DELETE FROM `ai_memory`/.test(exec));

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
if (fail > 0) process.exit(1);
