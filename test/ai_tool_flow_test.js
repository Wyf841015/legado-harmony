/**
 * AI 工具调用编排（AiChatViewModel）单测 —— 走完整两轮流程：
 *   第一轮 provider.chat 返回 tool_calls
 *     → 只读工具立即执行 / 写入工具挂起待确认
 *     → 用户确认或拒绝
 *     → 第二轮 provider.chat 用 tool 结果生成最终回复并落库
 *
 * 通过覆盖 HTTP_STUB.request 的响应队列控制两轮 HTTP，不碰真实网络。
 */
const path = require('path');
const Module = require('module');
const U = require('./ai_test_util');
const { eq, ok, loadEts, ETS, HTTP_STUB } = U;

const KIT_STUBS = {
  '@kit.NetworkKit': { http: {} },
  '@kit.ArkTS': { util: {} },
  '@kit.BasicServicesKit': { BusinessError: class {} },
  '@kit.ArkData': { relationalStore: {} },
  '@kit.AbilityKit': { common: {} },
  '@kit.ArkUI': {},
  '@kit.CoreFileKit': {},
  '@kit.CryptoArchitectureKit': {}
};
const origLoad = Module._load;
Module._load = function (request, parent, isMain) {
  if (KIT_STUBS[request] !== undefined) {
    return KIT_STUBS[request];
  }
  if (typeof request === 'string' && (request.startsWith('@kit.') || request.endsWith('.so'))) {
    return {};
  }
  return origLoad.apply(this, arguments);
};

globalThis.Observed = (target) => target;

/* ── RequestCancellation 替身（HttpClient stub 没导出，补上） ── */
class FakeCancellation {
  constructor() { this.cancelled = false; }
  cancel() { this.cancelled = true; }
}
HTTP_STUB.RequestCancellation = FakeCancellation;

/* ── 响应队列：每次 HttpClient.request 弹一个（transport 走的是 HttpClient 对象） ── */
const responses = [];
HTTP_STUB.HttpClient.request = async function (req) {
  const base = responses.length > 0 ? responses.shift() : { ok: true, code: 200, body: '{}', error: '', callTime: 5 };
  return {
    ok: base.ok, code: base.code, body: base.body,
    headers: new Map(), finalUrl: req.url, error: base.error || '',
    cookies: '', charset: 'utf-8', callTime: base.callTime === undefined ? 5 : base.callTime
  };
};
function toolCallsBody(calls) {
  const tc = calls.map((c) => ({ id: c.id, type: 'function', function: { name: c.name, arguments: c.arguments } }));
  return JSON.stringify({ model: 'm', choices: [{ finish_reason: 'tool_calls', message: { content: null, tool_calls: tc } }] });
}
function textBody(text) {
  return JSON.stringify({ model: 'm', choices: [{ finish_reason: 'stop', message: { content: text } }] });
}

const { AiChatViewModel } = loadEts(path.join(ETS, 'viewmodel/AiChatViewModel.ets'));
const TC = loadEts(path.join(ETS, 'ai/AiToolCalling.ets'));
const { AiProviderConfig } = loadEts(path.join(ETS, 'ai/AiProvider.ets'));

/* ── 假 DAO ── */
function makeMsgDao() {
  return {
    rows: [],
    async insert(m) { this.rows.push(m); },
    async byConversationSelected() { return []; },
    async all() { return this.rows.slice(); }
  };
}
function makeConvDao() {
  return {
    rows: [{ id: 'c1', title: '新对话' }],
    async all() { return this.rows.slice(); },
    async updateTitle(id, title) { this.rows[0].title = title; },
    async touch() {}
  };
}
function makeProviderDao() {
  return {
    async count() { return 1; },
    async resolveForModel() {
      const cfg = new AiProviderConfig();
      cfg.id = 'p1';
      cfg.name = 'fake';
      cfg.baseUrl = 'https://api.test/v1';
      cfg.apiKey = 'sk-1234567890';
      cfg.model = 'm';
      return cfg;
    }
  };
}
/** 假工具执行器：只读工具回固定结果，写入工具回成功 */
function makeExecutor(log) {
  return {
    async execute(call) {
      log.push('read:' + call.name);
      return new TC.AiToolResult(call.id, call.name, '{"ok":true,"data":"假数据"}', true);
    },
    async executeWrite(call, store) {
      log.push('write:' + call.name);
      return new TC.AiToolResult(call.id, call.name, '{"saved":true}', true);
    }
  };
}
function makeVM(log) {
  const vm = new AiChatViewModel(makeConvDao(), makeMsgDao(), makeProviderDao(), makeExecutor(log), {});
  vm.modelName = 'm';
  vm.activeId = 'c1';
  vm.activeTitle = '新对话';
  return vm;
}

async function run() {
  console.log('\n== 1. 写入类工具挂起确认 → 用户确认 → 回灌生成 ==');
  {
    const log = [];
    const vm = makeVM(log);
    responses.length = 0;
    responses.push({ ok: true, code: 200, body: toolCallsBody([
      { id: 'call_w', name: 'save_ai_artifact', arguments: '{"content":"记住这段"}' }
    ]) });
    responses.push({ ok: true, code: 200, body: textBody('已为你保存。') });

    vm.draft = '帮我记一下';
    const sent = await vm.send();
    eq(sent, true, 'send 返回成功（进入确认挂起）');
    eq(vm.awaitingToolConfirm, true, '写入类工具挂起待确认');
    eq(vm.pendingTools.length, 1, '1 个待确认工具');
    eq(vm.pendingTools[0].toolCall.name, 'save_ai_artifact', '待确认工具名正确');
    eq(vm.bubbles.length, 2, '用户气泡 + 工具请求提示气泡');
    eq(log.length, 0, '未确认前写入工具绝不执行');

    const confirmed = await vm.confirmTools();
    eq(confirmed, true, '确认后流程成功');
    eq(log.length, 1, '写入工具执行了一次');
    eq(log[0], 'write:save_ai_artifact', '执行的是写入工具');
    eq(vm.awaitingToolConfirm, false, '确认后不再挂起');
    eq(vm.pendingTools.length, 0, '待确认列表已清空');
    const finalMsg = vm.msgDao.rows.filter((m) => m.role === 'assistant')[0];
    ok(finalMsg !== undefined && finalMsg.partsJson.indexOf('已为你保存') >= 0, '最终回复已落库');
    eq(vm.msgDao.rows.length, 2, '落库用户 + 助手两条（工具过程不落库）');
  }

  console.log('\n== 2. 写入类工具 → 用户拒绝 → 回灌拒绝信息 ==');
  {
    const log = [];
    const vm = makeVM(log);
    responses.length = 0;
    responses.push({ ok: true, code: 200, body: toolCallsBody([
      { id: 'call_w', name: 'save_ai_artifact', arguments: '{"content":"x"}' }
    ]) });
    responses.push({ ok: true, code: 200, body: textBody('好的，已取消。') });

    vm.draft = '保存一下';
    await vm.send();
    eq(vm.awaitingToolConfirm, true, '挂起待确认');
    const rejected = await vm.rejectTools();
    eq(rejected, true, '拒绝后流程成功');
    eq(log.length, 0, '拒绝后写入工具不执行');
    eq(vm.awaitingToolConfirm, false, '拒绝后不再挂起');
    eq(vm.pendingTools.length, 0, '待确认列表已清空');
    const finalMsg = vm.msgDao.rows.filter((m) => m.role === 'assistant')[0];
    ok(finalMsg !== undefined && finalMsg.partsJson.indexOf('已取消') >= 0, '拒绝后最终回复已落库');
  }

  console.log('\n== 3. 只读工具立即执行，无需确认 ==');
  {
    const log = [];
    const vm = makeVM(log);
    responses.length = 0;
    responses.push({ ok: true, code: 200, body: toolCallsBody([
      { id: 'call_r', name: 'search_books', arguments: '{"query":"斗破"}' },
      { id: 'call_r2', name: 'get_reading_stats', arguments: '{}' }
    ]) });
    responses.push({ ok: true, code: 200, body: textBody('找到相关书籍。') });

    vm.draft = '查查书架';
    const sent = await vm.send();
    eq(sent, true, '发送成功');
    eq(vm.awaitingToolConfirm, false, '只读工具不挂起确认');
    eq(vm.pendingTools.length, 0, '无待确认工具');
    eq(log.length, 2, '两个只读工具都执行了');
    const finalMsg = vm.msgDao.rows.filter((m) => m.role === 'assistant')[0];
    ok(finalMsg !== undefined && finalMsg.partsJson.indexOf('找到相关书籍') >= 0, '最终回复已落库');
  }

  console.log('\n== 4. 无 tool_calls 时行为不变（普通对话） ==');
  {
    const log = [];
    const vm = makeVM(log);
    responses.length = 0;
    responses.push({ ok: true, code: 200, body: textBody('普通回复') });
    vm.draft = '你好';
    const sent = await vm.send();
    eq(sent, true, '普通发送成功');
    eq(vm.awaitingToolConfirm, false, '无工具挂起');
    eq(log.length, 0, '无工具执行');
    eq(vm.bubbles.length, 2, '用户 + 助手两条气泡');
  }

  console.log('\n== 5. 取消确认不写库 ==');
  {
    const log = [];
    const vm = makeVM(log);
    responses.length = 0;
    responses.push({ ok: true, code: 200, body: toolCallsBody([
      { id: 'call_w', name: 'save_ai_artifact', arguments: '{"content":"x"}' }
    ]) });
    vm.draft = '保存';
    await vm.send();
    eq(vm.awaitingToolConfirm, true, '挂起中');
    vm.cancelPendingTools();
    eq(vm.pendingTools.length, 0, '取消后待确认清空');
    eq(vm.awaitingToolConfirm, false, '取消后不再挂起');
    eq(log.length, 0, '取消后写入工具不执行');
    const confirmAfterCancel = await vm.confirmTools();
    eq(confirmAfterCancel, false, '取消后 confirmTools 返回 false（无挂起流程）');
  }

  U.finish();
}
run().catch((e) => U.guard(e));
