/**
 * AI 前端分段显示（viewmodel/AiChatViewModel.ets）单测。
 *
 * 底层 provider.chat() 是非流式完整回复，VM 只把气泡文本逐帧展开：
 *   · 分段文本递增、最终等于完整文本
 *   · 只改目标气泡，不动其它消息
 *   · 停止生成 / finishStream 时把气泡补全，不落半截
 *   · 空文本不启动定时器
 *
 * 定时器用可控替身，不靠真实 sleep，断言稳定。
 */
const fs = require('fs');
const path = require('path');
const Module = require('module');
const U = require('./ai_test_util');
const { eq, ok, loadEts, ETS } = U;

const KIT_STUBS = {
  '@kit.NetworkKit': { http: {} },
  '@kit.ArkTS': { util: {} },
  '@kit.BasicServicesKit': { BusinessError: class {} },
  '@kit.ArkData': { relationalStore: {}, preferences: {} },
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

/* ── 可控定时器 ── */
const timers = [];
let seq = 0;
global.setInterval = (fn, ms) => {
  const id = ++seq;
  timers.push({ id: id, fn: fn, cleared: false });
  return id;
};
global.clearInterval = (id) => {
  for (let i = 0; i < timers.length; i++) {
    if (timers[i].id === id) {
      timers[i].cleared = true;
    }
  }
};
/** 触发一帧：所有活跃定时器各跑一次回调 */
function tick() {
  for (let i = 0; i < timers.length; i++) {
    if (!timers[i].cleared) {
      timers[i].fn();
    }
  }
}
/** 一直跑到流结束，返回跑了几帧 */
function runToEnd(vm, maxFrames) {
  let n = 0;
  while (vm.isStreaming && n < maxFrames) {
    tick();
    n++;
  }
  return n;
}

const { AiChatViewModel, ChatBubble } = loadEts(path.join(ETS, 'viewmodel/AiChatViewModel.ets'));

console.log('\n== 1. 分段递增，最终补全完整文本 ==');
{
  const vm = new AiChatViewModel(null, null, null);
  const full = '这是一段很长的回复文本，需要逐帧显示出来才算完整。'.repeat(3);
  vm.bubbles = [new ChatBubble('b1', 'assistant', '', '12:00', false)];
  vm.streamReply(full, 'b1');

  eq(vm.isStreaming, true, '启动后处于分段显示中');
  eq(vm.bubbles[0].text, '', '首帧前气泡为空');
  tick();
  ok(vm.bubbles[0].text.length > 0, '第一帧已有文本');
  ok(vm.bubbles[0].text.length < full.length, '第一帧未满');
  eq(vm.bubbles[0].text, full.substring(0, vm.bubbles[0].text.length), '逐帧是完整文本的前缀');

  const frames = runToEnd(vm, 100);
  ok(frames > 1 && frames <= 40, '约 40 帧内完成', frames);
  eq(vm.bubbles[0].text, full, '最终文本 = 完整回复');
  eq(vm.isStreaming, false, '结束后停止 streaming');
  eq(vm.streamTimerId, -1, '定时器已清空');
}

console.log('\n== 2. 只改目标气泡，不动其它消息 ==');
{
  const vm = new AiChatViewModel(null, null, null);
  const full = '助手的完整回复内容不串台'.repeat(2);
  vm.bubbles = [
    new ChatBubble('u1', 'user', '我的提问', '12:00', true),
    new ChatBubble('a1', 'assistant', '', '12:01', false)
  ];
  vm.streamReply(full, 'a1');
  tick();
  eq(vm.bubbles[0].text, '我的提问', '用户气泡未被改写');
  ok(vm.bubbles[1].text.length > 0, '目标助手气泡在增长');
  finishAll(vm);
}

console.log('\n== 3. finishStream 把半截补全（停止生成不丢内容）==');
{
  const vm = new AiChatViewModel(null, null, null);
  const full = '停止生成时也要补全这整段回复，绝不能停在半截。'.repeat(3);
  vm.bubbles = [new ChatBubble('b1', 'assistant', '', '12:00', false)];
  vm.streamReply(full, 'b1');
  tick();
  tick();
  ok(vm.bubbles[0].text.length < full.length, '此刻是半截');
  vm.finishStream();
  eq(vm.bubbles[0].text, full, '补全为完整文本');
  eq(vm.isStreaming, false, '流已停止');
  eq(vm.bubbles.length, 1, '没有多落半截气泡');
}

console.log('\n== 4. 空文本不启动定时器 ==');
{
  const vm = new AiChatViewModel(null, null, null);
  const before = timers.filter((t) => !t.cleared).length;
  vm.streamReply('', 'b1');
  eq(vm.isStreaming, false, '空文本不进入 streaming');
  const after = timers.filter((t) => !t.cleared).length;
  eq(after, before, '没有新增定时器');
}

console.log('\n== 5. 重复 finishStream 幂等 ==');
{
  const vm = new AiChatViewModel(null, null, null);
  vm.bubbles = [new ChatBubble('b1', 'assistant', '旧文本', '12:00', false)];
  vm.finishStream();
  vm.finishStream();
  eq(vm.bubbles[0].text, '旧文本', '无 streamFullText 时不乱改气泡');
  eq(vm.isStreaming, false, '仍是停止态');
}

console.log('\n== 6. ForEach key 在分段显示期间随文本长度变化（真机 UI 刷新）==');
{
  const page = fs.readFileSync(path.join(__dirname, '..', 'entry/src/main/ets/pages/AiChatPage.ets'), 'utf8');
  ok(page.includes('this.vm.isStreaming ? b.text.length : 0'),
    'ForEach key 在 isStreaming 时纳入 b.text.length，避免同 id 气泡复用旧 Text 节点');
  ok(page.includes('${b.id}#${this.reasoningExpanded(b.id) ? 1 : 0}#${this.vm.isStreaming ? b.text.length : 0}'),
    '流式分段期间 key 唯一、流式结束后 key 稳定');
}

/** 清掉本用例残留的定时器，避免影响后续用例 */
function finishAll(vm) {
  vm.finishStream();
}

U.finish();
