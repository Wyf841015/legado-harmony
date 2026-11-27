/**
 * ChatSession 断言测试 —— 真源码转译后跑（消息 / 滑窗 / 持久化注入）
 *
 * 运行：node test/chat_session_test.js
 *
 * 覆盖重点：
 *   · 上下文窗口维护：超预算滑窗删**最旧**消息，system 永不删
 *   · 持久化注入：有无 store 行为一致，落盘次数可数
 *   · 时间戳 / id / token 估算 / 统计
 */
'use strict';

const path = require('path');
const U = require('./ai_test_util');
const { eq, ok, le, loadEts, ETS } = U;

const PB = loadEts(path.join(ETS, 'ai/PromptBuilder.ets'));
const CS = loadEts(path.join(ETS, 'ai/ChatSession.ets'));

const {
  ChatSession, ChatSessionOptions, ChatSessionStore, InMemoryChatStore,
  SessionMessage, ChatSessionStats, TrimOutcome,
} = CS;
const { ChatRole, PromptBuilder, PromptMessage } = PB;

console.log('载入模块：ChatSession ' +
  (typeof ChatSession === 'function' ? 'OK' : 'FAIL') +
  ' / PromptBuilder ' + (typeof PromptBuilder === 'function' ? 'OK' : 'FAIL'));

/* ═══════════ 工具 ═══════════ */

function cjk(n) {
  return '字'.repeat(n);
}

function optionsOf(overrides) {
  const o = new ChatSessionOptions();
  o.conversationId = 'conv1';
  if (overrides) {
    Object.assign(o, overrides);
  }
  return o;
}

async function main() {

/* ═══════════════════════ 1. 构造与 system ═══════════════════════ */
console.log('\n[1] 构造：system 提示词落位');
{
  const s = new ChatSession(optionsOf({ systemPrompt: '你是助手' }));
  eq(s.count(), 1, '有 systemPrompt → 1 条 system');
  eq(s.nonSystemCount(), 0, '非 system 0 条');
  eq(s.systemText(), '你是助手', 'systemText');
  eq(s.getMessages()[0].role, ChatRole.SYSTEM, 'system 在第一位');
  eq(s.getMessages()[0].isSystem(), true, 'isSystem');
  ok(s.getMessages()[0].id.indexOf('conv1#') === 0, 'id 带会话前缀', s.getMessages()[0].id);
  ok(s.getMessages()[0].tokens > 0, 'system 消息有 token 估算', s.getMessages()[0].tokens);

  const empty = new ChatSession(optionsOf({}));
  eq(empty.count(), 0, '无 systemPrompt → 空会话');
  eq(empty.systemText(), '', 'systemText 空串');

  const noOptions = new ChatSession();
  eq(noOptions.count(), 0, '无参数也能构造');
  eq(noOptions.getOptions().maxContextTokens, 8000, '默认上下文预算 8000');
  eq(noOptions.getOptions().maxMessages, 40, '默认条数上限 40');
  eq(noOptions.getStore(), null, '默认无 store');
}

/* ═══════════════════════ 2. setSystemPrompt ═══════════════════════ */
console.log('\n[2] setSystemPrompt：替换 / 移除');
{
  const s = new ChatSession(optionsOf({ systemPrompt: '旧人设' }));
  s.setSystemPrompt('新人设');
  eq(s.count(), 1, '替换不新增条数');
  eq(s.systemText(), '新人设', '内容已替换');
  s.setSystemPrompt('');
  eq(s.count(), 0, '传空串 → 移除 system');
  eq(s.systemText(), '', 'systemText 空');
  s.setSystemPrompt('又来了');
  eq(s.count(), 1, '可以再加回来');
  eq(s.getMessages()[0].role, ChatRole.SYSTEM, '仍在第一位');
}

/* ═══════════════════════ 3. 追加消息 ═══════════════════════ */
console.log('\n[3] appendUser / appendAssistant：id / 时间戳 / 顺序');
{
  const s = new ChatSession(optionsOf({ systemPrompt: 'S' }));
  const u1 = await s.appendUser('问题一', 1000);
  const a1 = await s.appendAssistant('回答一', 2000);
  const u2 = await s.appendUser('问题二', 3000);

  eq(s.count(), 4, 'system + 3 条');
  eq(s.nonSystemCount(), 3, '非 system 3 条');
  eq(u1.createdAt, 1000, '时间戳透传');
  eq(a1.createdAt, 2000, 'assistant 时间戳');
  eq(u2.createdAt, 3000, '第二条 user 时间戳');
  eq(u1.role, ChatRole.USER, 'role = user');
  eq(a1.role, ChatRole.ASSISTANT, 'role = assistant');
  eq(s.getMessages()[1].content, '问题一', '顺序：system, u1');
  eq(s.getMessages()[2].content, '回答一', '顺序：a1');
  eq(s.getMessages()[3].content, '问题二', '顺序：u2');
  ok(u1.id !== u2.id, 'id 唯一', [u1.id, u2.id]);
  eq(SessionMessage.fromPrompt('x#1', new PromptMessage(ChatRole.USER, '你好'), 5).tokens, 6,
    'tokens = 内容 + 开销');

  // 默认时间戳（不传就用 now）
  const before = Date.now();
  const auto = await s.appendUser('无时间戳');
  ok(auto.createdAt >= before, '不传时间戳用当前时间', auto.createdAt);
}

/* ═══════════════════════ 4. historyForPrompt ═══════════════════════ */
console.log('\n[4] historyForPrompt：排除"当前提问"');
{
  const s = new ChatSession(optionsOf({ systemPrompt: 'S' }));
  await s.appendUser('历史问题', 1);
  await s.appendAssistant('历史回答', 2);
  await s.appendUser('当前提问', 3);

  const withCurrent = s.historyForPrompt(false);
  eq(withCurrent.length, 4, 'false → 全部（含当前提问）');
  eq(withCurrent[3].content, '当前提问', '最后一条是当前提问');

  const withoutCurrent = s.historyForPrompt(true);
  eq(withoutCurrent.length, 3, 'true → 排除最后一条 user');
  eq(withoutCurrent[2].content, '历史回答', '最后一条变成上一轮回答');

  await s.appendAssistant('当前回答', 4);
  eq(s.historyForPrompt(true).length, 5, '最后一条是 assistant → 不排除');

  const fresh = new ChatSession();
  eq(fresh.historyForPrompt(true).length, 0, '空会话 → 空历史');

  const onlySystem = new ChatSession(optionsOf({ systemPrompt: 'S' }));
  eq(onlySystem.historyForPrompt(true).length, 1, '只有 system 时保留 system');
}

/* ═══════════════════════ 5. token 估算与统计 ═══════════════════════ */
console.log('\n[5] contextTokens / stats / usageRatio');
{
  const s = new ChatSession(optionsOf({ maxContextTokens: 100 }));
  await s.appendUser(cjk(10), 1);
  await s.appendAssistant(cjk(20), 2);

  const expected = PromptBuilder.estimateMessagesTokens(s.toPromptMessages());
  eq(s.contextTokens(), expected, 'contextTokens 口径与 PromptBuilder 一致');
  eq(s.contextTokens(), (10 + 4) + (20 + 4), '10+4 与 20+4');

  const stats = s.stats();
  eq(stats.conversationId, 'conv1', 'stats.conversationId');
  eq(stats.messageCount, 2, 'stats.messageCount');
  eq(stats.nonSystemCount, 2, 'stats.nonSystemCount');
  eq(stats.systemCount, 0, 'stats.systemCount');
  eq(stats.estimatedTokens, 38, 'stats.estimatedTokens');
  eq(stats.maxContextTokens, 100, 'stats.maxContextTokens');
  eq(stats.droppedCount, 0, 'stats.droppedCount');
  eq(stats.persistent, false, 'stats.persistent');
  ok(Math.abs(stats.usageRatio() - 0.38) < 0.0001, 'usageRatio = 38/100', stats.usageRatio());

  stats.maxContextTokens = 0;
  eq(stats.usageRatio(), 0, '不限预算时 usageRatio = 0');

  const full = new ChatSession(optionsOf({ maxContextTokens: 10 }));
  await full.appendUser(cjk(50), 1);
  eq(full.stats().usageRatio(), 1, 'usageRatio 封顶 1');
}

/* ═══════════════════════ 6. 滑窗：按条数 ═══════════════════════ */
console.log('\n[6] trim：条数超限 → 删最旧（system 不动）');
{
  const s = new ChatSession(optionsOf({
    systemPrompt: 'S', maxMessages: 3, maxContextTokens: 0, minKeepRecent: 0,
  }));
  await s.appendUser('m1', 1);
  await s.appendUser('m2', 2);
  await s.appendUser('m3', 3);
  await s.appendUser('m4', 4);

  eq(s.nonSystemCount(), 3, '自动 trim 到 3 条');
  eq(s.count(), 4, 'system + 3');
  eq(s.getMessages()[0].role, ChatRole.SYSTEM, 'system 仍在第一位');
  eq(s.getMessages()[1].content, 'm2', '最旧的 m1 被删');
  eq(s.getMessages()[3].content, 'm4', '最新的保留');
  eq(s.stats().droppedCount, 1, '累计丢弃 1 条');

  await s.appendUser('m5', 5);
  eq(s.getMessages()[1].content, 'm3', '再追加继续滑窗');
  eq(s.stats().droppedCount, 2, '累计丢弃 2 条');
  eq(s.getMessages()[3].content, 'm5', '最新在末尾');

  // autoTrim = false 时不自动滑窗
  const lazy = new ChatSession(optionsOf({
    maxMessages: 1, maxContextTokens: 0, minKeepRecent: 0, autoTrim: false,
  }));
  await lazy.appendUser('a', 1);
  await lazy.appendUser('b', 2);
  eq(lazy.count(), 2, 'autoTrim=false 不删');
  const outcome = lazy.trim();
  eq(outcome.dropped, 1, '手动 trim 删 1 条');
  eq(lazy.count(), 1, 'trim 后 1 条');
}

/* ═══════════════════════ 7. 滑窗：按 token ═══════════════════════ */
console.log('\n[7] trim：token 超预算 → 删最旧');
{
  const s = new ChatSession(optionsOf({
    maxContextTokens: 100, maxMessages: 0, minKeepRecent: 0,
  }));
  await s.appendUser(cjk(30), 1);  // 34
  await s.appendUser(cjk(30), 2);  // 34
  await s.appendUser(cjk(30), 3);  // 34 → 102 > 100

  eq(s.count(), 2, '删到不超预算');
  eq(s.getMessages()[0].content, cjk(30), '前两条内容一样，看条数即可');
  le(s.contextTokens(), 100, 'trim 后不超预算');
  eq(s.stats().droppedCount, 1, '丢 1 条');

  // 单条就超预算：minKeepRecent 保护住，如实报告 overBudget
  const big = new ChatSession(optionsOf({
    maxContextTokens: 10, maxMessages: 0, minKeepRecent: 1,
  }));
  await big.appendUser(cjk(100), 1);
  eq(big.count(), 1, '被保护的最近 1 条不删');
  eq(big.stats().usageRatio(), 1, '仍是超预算状态');
  const outcome = big.trim();
  eq(outcome.overBudget, true, 'TrimOutcome.overBudget = true');
  eq(outcome.dropped, 0, '没东西可删');
  le(10, outcome.tokens, 'outcome.tokens 是真实占用');
}

/* ═══════════════════════ 8. minKeepRecent 保护 ═══════════════════════ */
console.log('\n[8] minKeepRecent：最近 N 条受保护');
{
  const s = new ChatSession(optionsOf({
    maxMessages: 2, maxContextTokens: 0, minKeepRecent: 2,
  }));
  await s.appendUser('m1', 1);
  await s.appendUser('m2', 2);
  await s.appendUser('m3', 3);
  await s.appendUser('m4', 4);

  eq(s.nonSystemCount(), 2, '受保护所以不会删到 2 条以下');
  eq(s.getMessages()[0].content, 'm3', '留下最近 2 条');
  eq(s.getMessages()[1].content, 'm4', '最新一条');
  eq(s.stats().droppedCount, 2, '前面两条被丢');

  const zero = new ChatSession(optionsOf({
    maxMessages: 2, maxContextTokens: 0, minKeepRecent: 0,
  }));
  await zero.appendUser('m1', 1);
  await zero.appendUser('m2', 2);
  await zero.appendUser('m3', 3);
  eq(zero.nonSystemCount(), 2, 'minKeepRecent=0 仍受 maxMessages 约束');
  eq(zero.getMessages()[0].content, 'm2', 'm1 被删');
}

/* ═══════════════════════ 9. system 永不被滑窗删除 ═══════════════════════ */
console.log('\n[9] system 永不删（即使预算为 0 空间）');
{
  const s = new ChatSession(optionsOf({
    systemPrompt: '这是必须保留的系统人设', maxContextTokens: 1, maxMessages: 1, minKeepRecent: 0,
  }));
  await s.appendUser(cjk(100), 1);
  eq(s.getMessages()[0].role, ChatRole.SYSTEM, 'system 还在');
  eq(s.systemText(), '这是必须保留的系统人设', 'system 内容不变');
  eq(s.nonSystemCount(), 0, '预算完全不够且 minKeepRecent=0 → 连最新一条也被丢');
  eq(s.count(), 1, '只剩 system 一条');
  eq(s.stats().systemCount, 1, 'systemCount = 1');
  eq(s.stats().usageRatio(), 1, '仍如实报告超预算');

  // 历史里人为塞一条 system，确认不会被当成可删目标
  const s2 = new ChatSession(optionsOf({ maxMessages: 1, maxContextTokens: 0, minKeepRecent: 0 }));
  await s2.appendMessage(ChatRole.SYSTEM, '第二个 system', 1);
  eq(s2.count(), 1, 'appendMessage(system) 只保留一条 system');
  eq(s2.systemText(), '第二个 system', '后设的覆盖前面的');
}

/* ═══════════════════════ 10. 持久化注入 ═══════════════════════ */
console.log('\n[10] store 注入：落盘 / 载入 / 清空');
{
  const store = new InMemoryChatStore();
  const s = new ChatSession(optionsOf({ systemPrompt: 'S' }), store);
  eq(s.getStore(), store, 'store 注入成功');

  await s.appendUser('问题', 100);
  await s.appendAssistant('回答', 200);
  eq(store.saveCount >= 2, true, '每次追加都落盘', store.saveCount);
  eq(store.saved.length, 3, '落盘内容是完整消息列表');
  eq(store.saved[1].content, '问题', '落盘内容正确');
  eq(s.persistCountValue(), store.saveCount, 'persistCount 与 store 一致');

  // 新建会话从 store 载入
  const s2 = new ChatSession(optionsOf({}), store);
  const loaded = await s2.load();
  eq(loaded, 3, 'load 返回条数');
  eq(s2.count(), 3, '载入后条数一致');
  eq(s2.getMessages()[1].content, '问题', '载入内容一致');
  eq(s2.isLoaded(), true, 'isLoaded');
  ok(store.loadCount >= 1, 'store.loadMessages 被调用', store.loadCount);

  // 载入后继续追加，id 不重复
  const next = await s2.appendUser('新问题', 300);
  ok(next.id !== s2.getMessages()[2].id, 'id 不与已有冲突', next.id);
  eq(s2.count(), 4, '追加成功');

  // clear
  await s.resetIfAny ? null : null;
  await s.clear();
  eq(s.count(), 1, 'clear 后只剩 system');
  eq(s.systemText(), 'S', 'clear 保留 system');
  eq(s.stats().droppedCount, 0, 'clear 重置丢弃计数');
  eq(store.clearCount, 1, 'store.clearMessages 被调用');
  eq(store.saved.length, 0, 'store 内容被清空');

  // autoPersist = false
  const quietStore = new InMemoryChatStore();
  const quiet = new ChatSession(optionsOf({ autoPersist: false }), quietStore);
  await quiet.appendUser('不落盘', 1);
  eq(quietStore.saveCount, 0, 'autoPersist=false 不落盘');

  // 无 store 的 load 是空操作
  const noStore = new ChatSession(optionsOf({}));
  eq(await noStore.load(), 0, '无 store → load 返回 0');
}

/* ═══════════════════════ 11. 载入后按当前配置收紧 ═══════════════════════ */
console.log('\n[11] load 后按当前窗口收一次');
{
  const store = new InMemoryChatStore();
  const loose = new ChatSession(optionsOf({ maxMessages: 0, maxContextTokens: 0 }), store);
  for (let i = 1; i <= 6; i++) {
    await loose.appendUser('m' + i, i);
  }
  eq(store.saved.length, 6, '松散配置下落盘 6 条');

  const tight = new ChatSession(optionsOf({
    maxMessages: 2, maxContextTokens: 0, minKeepRecent: 0,
  }), store);
  await tight.load();
  eq(tight.count(), 2, '载入后收紧到 2 条');
  eq(tight.getMessages()[1].content, 'm6', '保留最新两条');
  eq(tight.stats().droppedCount, 4, '丢弃计数来自这次 trim（6 → 2）');
}

/* ═══════════════════════ 12. SessionMessage / seqOf ═══════════════════════ */
console.log('\n[12] SessionMessage 与 seqOf');
{
  const msg = new SessionMessage();
  msg.id = 'c#7';
  msg.role = ChatRole.ASSISTANT;
  msg.content = '内容';
  msg.createdAt = 99;
  msg.tokens = 12;
  eq(msg.isSystem(), false, 'isSystem false');
  eq(msg.isUser(), false, 'isUser false');
  eq(msg.toPrompt().role, ChatRole.ASSISTANT, 'toPrompt role');
  eq(msg.toPrompt().content, '内容', 'toPrompt content');
  const copy = msg.copy();
  copy.content = '改过';
  eq(msg.content, '内容', 'copy 是深拷贝');

  eq(ChatSession.seqOf('conv1#12'), 12, 'seqOf 解析 #12');
  eq(ChatSession.seqOf('no-hash'), 0, '无 # 返回 0');
  eq(ChatSession.seqOf('a#'), 0, '# 结尾返回 0');
  eq(ChatSession.seqOf('a#xyz'), 0, '非数字返回 0');
  eq(ChatSession.seqOf(''), 0, '空串返回 0');
}

/* ═══════════════════════ 13. applyModelWindow ═══════════════════════ */
console.log('\n[13] ChatSessionOptions.applyModelWindow');
{
  const o = optionsOf({});
  eq(o.applyModelWindow(32000, 4000), true, '有窗口 → 应用');
  eq(o.maxContextTokens, 28000, '32k - 4k = 28k');
  eq(o.applyModelWindow(32000, 0), true, '无输出预留 → 全窗口');
  eq(o.maxContextTokens, 32000, '32k');
  eq(o.applyModelWindow(0, 100), false, '窗口 0 → 不改');
  eq(o.maxContextTokens, 32000, '保持原值');
  eq(o.applyModelWindow(1000, 5000), true, '输出预留 > 窗口');
  eq(o.maxContextTokens, 500, '退化成半个窗口，避免压成 0');

  const copy = o.copy();
  copy.maxContextTokens = 1;
  eq(o.maxContextTokens, 500, 'copy 独立');
}

/* ═══════════════════════ 14. 最后一条消息查询 ═══════════════════════ */
console.log('\n[14] lastMessage / lastMessageText');
{
  const s = new ChatSession(optionsOf({ systemPrompt: 'S' }));
  eq(s.lastMessage(ChatRole.USER), null, '空会话返回 null');
  eq(s.lastMessageText(ChatRole.USER), '', '空会话文本空串');
  await s.appendUser('问1', 1);
  await s.appendAssistant('答1', 2);
  await s.appendUser('问2', 3);
  eq(s.lastMessageText(ChatRole.USER), '问2', '最后一条 user');
  eq(s.lastMessageText(ChatRole.ASSISTANT), '答1', '最后一条 assistant');
  eq(s.lastMessage(ChatRole.SYSTEM).content, 'S', 'system 也能查');
  eq(s.lastMessage(ChatRole.ASSISTANT).createdAt, 2, '时间戳');
}

/* ═══════════════════════ 15. getMessages 是副本 ═══════════════════════ */
console.log('\n[15] getMessages / toPromptMessages 都是副本');
{
  const s = new ChatSession(optionsOf({ systemPrompt: 'S' }));
  await s.appendUser('原始', 1);
  const snapshot = s.getMessages();
  snapshot[1].content = '被外部改了';
  snapshot.push(new SessionMessage());
  eq(s.count(), 2, '外部 push 不影响内部');
  eq(s.getMessages()[1].content, '原始', '外部改字段不影响内部');

  const prompts = s.toPromptMessages();
  prompts[1].content = '又改';
  eq(s.getMessages()[1].content, '原始', 'toPromptMessages 也是副本');
  eq(s.toPromptMessages()[1].role, ChatRole.USER, 'toPromptMessages role 正确');
}

}

main().then(() => U.finish(), U.guard);
