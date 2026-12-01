/**
 * AI 阅读上下文注入（viewmodel/AiChatViewModel.ets）单测。
 * 覆盖：无上下文时不改历史；有上下文时前置 system 消息且不改原数组/不落库。
 */
const path = require('path');
const Module = require('module');
const U = require('./ai_test_util');
const { eq, ok, loadEts, ETS, STUBS } = U;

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

const { AiChatViewModel } = loadEts(path.join(ETS, 'viewmodel/AiChatViewModel.ets'));
const { PromptMessage, ChatRole } = loadEts(path.join(ETS, 'ai/PromptBuilder.ets'));

console.log('\n== 1. 默认无上下文 ==');
{
  const vm = new AiChatViewModel(null, null, null);
  eq(vm.hasReadingContext(), false, '默认无上下文');
  const msgs = [PromptMessage.user('你好')];
  const out = vm.withReadingContext(msgs);
  eq(out.length, 1, '消息数不变');
  eq(out[0].content, '你好', '内容不变');
  eq(out === msgs, true, '无上下文时直接返回原数组');
}

console.log('\n== 2. 注入后前置 system 消息 ==');
{
  const vm = new AiChatViewModel(null, null, null);
  vm.setReadingContext('https://a.test/book/1', '斗破苍穹', '天蚕土豆', 12, '第三章节');
  eq(vm.hasReadingContext(), true, '有上下文');
  const msgs = [PromptMessage.user('这段讲了什么？'), new PromptMessage(ChatRole.ASSISTANT, '上一条回复')];
  const out = vm.withReadingContext(msgs);
  eq(out.length, 3, '多一条 system');
  eq(out[0].role, ChatRole.SYSTEM, '首条是 system');
  ok(out[0].content.indexOf('斗破苍穹') >= 0, '含书名');
  ok(out[0].content.indexOf('天蚕土豆') >= 0, '含作者');
  ok(out[0].content.indexOf('第 13 章') >= 0, '章节序号 +1');
  ok(out[0].content.indexOf('第三章节') >= 0, '含章节标题');
  eq(out[1].content, '这段讲了什么？', '原用户消息保留');
  eq(out[2].content, '上一条回复', '原助手消息保留');

  eq(msgs.length, 2, '原数组未被修改');
  eq(vm.bubbles.length, 0, '上下文不落进消息气泡');
}

console.log('\n== 3. 作者未知 / 章节索引缺省 ==');
{
  const vm = new AiChatViewModel(null, null, null);
  vm.setReadingContext('', '一本书', '', -1, '');
  const out = vm.withReadingContext([PromptMessage.user('hi')]);
  ok(out[0].content.indexOf('作者：未知') >= 0, '作者缺省文案');
  ok(out[0].content.indexOf('当前章节') >= 0, '章节缺省文案');
  ok(out[0].content.indexOf('第 0 章') < 0, '不出现第0章');
}

console.log('\n== 4. 只有 url 也算有上下文 ==');
{
  const vm = new AiChatViewModel(null, null, null);
  vm.setReadingContext('https://x.test', '', '', -1, '');
  eq(vm.hasReadingContext(), true, '仅有 bookUrl 也生效');
  const out = vm.withReadingContext([]);
  eq(out.length, 1, '仍插入 system');
}

U.finish();
