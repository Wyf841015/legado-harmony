/**
 * AiTaskRunner 断言测试 —— 真源码转译后跑（模板 / 变量 / 预算 / 执行）
 *
 * 运行：node test/ai_task_runner_test.js
 *
 * 覆盖重点：
 *   · 5 类预置任务的模板、温度、正文要求
 *   · 变量填充（书名/作者/章节兜底、自定义指令回落）
 *   · 输入校验（缺正文 / 自定义缺指令 / 空模板）
 *   · prepare() 是纯函数：预算裁剪结果可断言
 *   · run() 的失败路径（无 provider / 校验不通过 / provider 抛错）都不抛、不泄漏密钥
 */
'use strict';

const path = require('path');
const U = require('./ai_test_util');
const { eq, ok, le, loadEts, ETS } = U;

const PB = loadEts(path.join(ETS, 'ai/PromptBuilder.ets'));
const AP = loadEts(path.join(ETS, 'ai/AiProvider.ets'));
const TR = loadEts(path.join(ETS, 'ai/AiTaskRunner.ets'));

const {
  AiTaskRunner, AiTaskType, AiTaskTemplates, TaskInput, TaskTemplate, TaskResult, PreparedTask,
  aiTaskTypeFrom, TEMPLATE_BOOK_SUMMARY, TEMPLATE_CHAPTER_SUMMARY, TEMPLATE_CHARACTER_ANALYSIS,
  TEMPLATE_POLISH, TEMPLATE_CUSTOM, TEMPERATURE_SUMMARY, TEMPERATURE_ANALYSIS, TEMPERATURE_POLISH,
  TEMPERATURE_CUSTOM,
} = TR;
const { PromptBudget, PromptBuilder, PromptVars, PromptMessage, ChatRole } = PB;
const { AiProviderConfig, AiProviderError, ChatResponse } = AP;

console.log('载入模块：AiTaskRunner ' + (typeof AiTaskRunner === 'function' ? 'OK' : 'FAIL'));

/* ═══════════ 工具 ═══════════ */

const FAKE_KEY = 'sk-task-1234567890abcdefghijkl';

function cjk(n) {
  return '字'.repeat(n);
}

function inputOf(overrides) {
  const input = new TaskInput();
  input.taskType = AiTaskType.CHAPTER_SUMMARY;
  input.bookName = '夜航船';
  input.author = '张三';
  input.chapterTitle = '第 3 章 出港';
  input.content = cjk(80);
  if (overrides) {
    Object.assign(input, overrides);
  }
  return input;
}

function budgetOf(maxPromptTokens, extra) {
  const b = new PromptBudget();
  b.maxPromptTokens = maxPromptTokens;
  if (extra) {
    Object.assign(b, extra);
  }
  return b;
}

/** 假 provider：记录请求、返回预设文本 */
function makeProvider(text, error) {
  const calls = [];
  return {
    calls,
    async chat(req) {
      calls.push(req);
      if (error) {
        throw error;
      }
      const resp = new ChatResponse();
      resp.text = text;
      resp.model = 'fake-model';
      resp.completionTokens = 42;
      return resp;
    },
  };
}

function makeConfig(overrides) {
  const cfg = new AiProviderConfig();
  cfg.id = 'p1';
  cfg.name = '测试提供方';
  cfg.baseUrl = 'https://api.example.com/v1';
  cfg.apiKey = FAKE_KEY;
  cfg.model = 'test-model';
  if (overrides) {
    Object.assign(cfg, overrides);
  }
  return cfg;
}

async function main() {

/* ═══════════════════════ 1. 任务类型与模板表 ═══════════════════════ */
console.log('\n[1] AiTaskTemplates：5 类任务的模板与参数');
{
  const all = AiTaskTemplates.all();
  eq(all.length, 5, '共 5 类任务');
  eq(all[0].taskType, AiTaskType.BOOK_SUMMARY, '第一类是书籍摘要');
  eq(all[4].taskType, AiTaskType.CUSTOM, '最后是自定义');

  const names = all.map((t) => t.name);
  eq(names.join('/'), '书籍摘要/章节摘要/角色分析/内容润色/自定义', '任务名');

  const book = AiTaskTemplates.get(AiTaskType.BOOK_SUMMARY);
  eq(book.name, '书籍摘要', '书籍摘要名');
  ok(book.promptTemplate.indexOf('{{content}}') >= 0, '书籍摘要模板含 {{content}}');
  ok(book.promptTemplate.indexOf('{{title}}') >= 0, '含 {{title}}');
  ok(book.promptTemplate.indexOf('{{author}}') >= 0, '含 {{author}}');
  eq(book.temperature, TEMPERATURE_SUMMARY, '摘要温度');
  eq(book.requireContent, true, '摘要需要正文');

  const chapter = AiTaskTemplates.get(AiTaskType.CHAPTER_SUMMARY);
  ok(chapter.promptTemplate.indexOf('{{chapter}}') >= 0, '章节摘要含 {{chapter}}');
  eq(chapter.temperature, TEMPERATURE_SUMMARY, '章节摘要温度');

  const chara = AiTaskTemplates.get(AiTaskType.CHARACTER_ANALYSIS);
  eq(chara.name, '角色分析', '角色分析名');
  eq(chara.temperature, TEMPERATURE_ANALYSIS, '角色分析温度（更低，求稳）');
  ok(chara.promptTemplate.indexOf('{{content}}') >= 0, '角色分析含正文占位符');

  const polish = AiTaskTemplates.get(AiTaskType.POLISH);
  eq(polish.name, '内容润色', '润色名');
  eq(polish.temperature, TEMPERATURE_POLISH, '润色温度');

  const custom = AiTaskTemplates.get(AiTaskType.CUSTOM);
  eq(custom.name, '自定义', '自定义名');
  eq(custom.temperature, TEMPERATURE_CUSTOM, '自定义温度');
  eq(custom.requireContent, false, '自定义不强制正文');
  ok(custom.promptTemplate.indexOf('{{instruction}}') >= 0, '自定义含 {{instruction}}');

  eq(AiTaskTemplates.promptOf(AiTaskType.POLISH), TEMPLATE_POLISH, 'promptOf');
  eq(AiTaskTemplates.nameOf(AiTaskType.POLISH), '内容润色', 'nameOf');

  // get 返回副本，改不坏内置表
  const copy = AiTaskTemplates.get(AiTaskType.POLISH);
  copy.name = '被改了';
  copy.promptTemplate = 'x';
  eq(AiTaskTemplates.get(AiTaskType.POLISH).name, '内容润色', 'get 返回副本');
  eq(AiTaskTemplates.promptOf(AiTaskType.POLISH), TEMPLATE_POLISH, '内置模板未被污染');

  // 五个模板都要能被 PromptBuilder 识别出占位符，且不含未知占位符
  const probe = new PromptVars();
  probe.content = 'c';
  const templates = [TEMPLATE_BOOK_SUMMARY, TEMPLATE_CHAPTER_SUMMARY,
    TEMPLATE_CHARACTER_ANALYSIS, TEMPLATE_POLISH, TEMPLATE_CUSTOM];
  for (let i = 0; i < templates.length; i++) {
    const unknown = PromptBuilder.findUnknownPlaceholders(templates[i], probe);
    eq(unknown.length, 0, '模板 ' + i + ' 没有未知占位符', unknown);
    ok(PromptBuilder.listPlaceholders(templates[i]).length > 0, '模板 ' + i + ' 含占位符');
  }
}

/* ═══════════════════════ 2. 任务类型解析 ═══════════════════════ */
console.log('\n[2] aiTaskTypeFrom：兼容上游 taskType 字符串');
{
  eq(aiTaskTypeFrom('book_summary'), AiTaskType.BOOK_SUMMARY, 'book_summary');
  eq(aiTaskTypeFrom('summarize_book'), AiTaskType.BOOK_SUMMARY, 'summarize_book（上游名）');
  eq(aiTaskTypeFrom('chapter_summary'), AiTaskType.CHAPTER_SUMMARY, 'chapter_summary');
  eq(aiTaskTypeFrom('SUMMARIZE_CHAPTER'), AiTaskType.CHAPTER_SUMMARY, 'SUMMARIZE_CHAPTER 大写');
  eq(aiTaskTypeFrom('summary'), AiTaskType.CHAPTER_SUMMARY, 'summary 别名');
  eq(aiTaskTypeFrom('identify_characters'), AiTaskType.CHARACTER_ANALYSIS, 'identify_characters（上游名）');
  eq(aiTaskTypeFrom('character_analysis'), AiTaskType.CHARACTER_ANALYSIS, 'character_analysis');
  eq(aiTaskTypeFrom('clean_selection'), AiTaskType.POLISH, 'clean_selection（上游名）→ 润色');
  eq(aiTaskTypeFrom(' polish '), AiTaskType.POLISH, '去空白');
  eq(aiTaskTypeFrom('chat'), AiTaskType.CUSTOM, 'chat → 自定义');
  eq(aiTaskTypeFrom('unknown_thing'), AiTaskType.CUSTOM, '未知 → 自定义');
  eq(aiTaskTypeFrom(''), AiTaskType.CUSTOM, '空串 → 自定义');
  eq(AiTaskType.BOOK_SUMMARY, 'book_summary', '枚举字面值即持久化值');
}

/* ═══════════════════════ 3. 变量填充 ═══════════════════════ */
console.log('\n[3] varsOf：书名/作者/章节/指令');
{
  const input = inputOf();
  const template = AiTaskTemplates.get(AiTaskType.CHAPTER_SUMMARY);
  const vars = AiTaskRunner.varsOf(input, template);
  eq(vars.title, '夜航船', 'title = bookName');
  eq(vars.bookName, '夜航船', 'bookName 同步（模板写 {{bookName}} 也能用）');
  eq(vars.author, '张三', 'author');
  eq(vars.chapter, '第 3 章 出港', 'chapter');
  eq(vars.content, input.content, 'content');
  eq(vars.instruction.length > 0, true, '非自定义任务也有兜底指令', vars.instruction);

  const noChapter = AiTaskRunner.varsOf(inputOf({ chapterTitle: '' }), template);
  eq(noChapter.chapter, '夜航船', '章节名缺省用书名兜底');

  const custom = AiTaskRunner.varsOf(inputOf({
    taskType: AiTaskType.CUSTOM, instruction: '', question: '这段写的什么？',
  }), AiTaskTemplates.get(AiTaskType.CUSTOM));
  eq(custom.instruction, '这段写的什么？', '自定义没指令时用问题当指令');

  const explicit = AiTaskRunner.varsOf(inputOf({
    taskType: AiTaskType.CUSTOM, instruction: '翻译成英文', question: '随便',
  }), AiTaskTemplates.get(AiTaskType.CUSTOM));
  eq(explicit.instruction, '翻译成英文', '有指令时指令优先');
}

/* ═══════════════════════ 4. 输入校验 ═══════════════════════ */
console.log('\n[4] validate：缺什么说什么');
{
  const chapterTemplate = AiTaskTemplates.get(AiTaskType.CHAPTER_SUMMARY);
  eq(AiTaskRunner.validate(inputOf(), chapterTemplate), '', '完整输入 → 通过');

  const noContent = AiTaskRunner.validate(inputOf({ content: '   ' }), chapterTemplate);
  ok(noContent.indexOf('缺少正文') >= 0, '空白正文 → 报缺正文', noContent);
  ok(noContent.indexOf('章节摘要') >= 0, '错误里带任务名', noContent);

  const customTemplate = AiTaskTemplates.get(AiTaskType.CUSTOM);
  const customNoInstruction = AiTaskRunner.validate(inputOf({
    taskType: AiTaskType.CUSTOM, instruction: '', question: '',
  }), customTemplate);
  ok(customNoInstruction.indexOf('缺少指令') >= 0, '自定义没指令没提问 → 报错', customNoInstruction);

  eq(AiTaskRunner.validate(inputOf({
    taskType: AiTaskType.CUSTOM, instruction: '做点什么', content: '',
  }), customTemplate), '', '自定义不强制正文');

  const emptyTemplate = AiTaskRunner.validate(inputOf({ templateOverride: '   ' }),
    chapterTemplate);
  ok(emptyTemplate.indexOf('模板为空') >= 0, '空白模板 → 报错', emptyTemplate);

  const overrideOk = AiTaskRunner.validate(inputOf({ templateOverride: '自定义模板 {{content}}' }),
    chapterTemplate);
  eq(overrideOk, '', '模板覆盖后仍按覆盖内容校验');
}

/* ═══════════════════════ 5. prepare：组装结果 ═══════════════════════ */
console.log('\n[5] prepare：模板渲染 / 参数 / 预算');
{
  const runner = new AiTaskRunner(null, budgetOf(10000));
  const prepared = runner.prepare(inputOf());

  eq(prepared.taskType, AiTaskType.CHAPTER_SUMMARY, 'taskType');
  eq(prepared.problem, '', '没有校验问题');
  eq(prepared.temperature, TEMPERATURE_SUMMARY, '温度取模板默认');
  eq(prepared.maxOutputTokens, 0, '输出上限默认 0');
  eq(prepared.prompt.messages.length, 1, '无 system 无历史 → 1 条消息');
  eq(prepared.prompt.messages[0].role, ChatRole.USER, '是 user 消息');

  const text = prepared.prompt.userContent;
  ok(text.indexOf('夜航船') >= 0, '书名注入', text.slice(0, 40));
  ok(text.indexOf('第 3 章 出港') >= 0, '章节注入');
  ok(text.indexOf(inputOf().content) >= 0, '正文注入');
  eq(text.indexOf('{{'), -1, '没有残留占位符');
  eq(prepared.prompt.overBudget, false, '预算够');

  // 参数覆盖
  const overridden = runner.prepare(inputOf({
    temperatureOverride: 0.9, maxOutputTokens: 256,
  }));
  eq(overridden.temperature, 0.9, 'temperatureOverride 生效');
  eq(overridden.maxOutputTokens, 256, 'maxOutputTokens 生效');

  // 模板覆盖
  const custom = runner.prepare(inputOf({ templateOverride: '只输出正文：{{content}}' }));
  eq(custom.prompt.userContent, '只输出正文：' + inputOf().content, '模板覆盖生效');

  // 预算对象是副本（改 prepared 不影响 runner）
  custom.budget.maxPromptTokens = 1;
  eq(runner.getBudget().maxPromptTokens, 10000, 'prepare 返回的预算副本');

  // system 提示词透传
  const withSystem = runner.prepare(inputOf({ systemPrompt: '你是编辑' }));
  eq(withSystem.prompt.messages[0].role, ChatRole.SYSTEM, 'system 在前');
  eq(withSystem.prompt.messages[0].content, '你是编辑', 'system 内容');
  eq(withSystem.prompt.messages.length, 2, 'system + user');

  // 历史透传
  const withHistory = runner.prepare(inputOf({
    history: [new PromptMessage(ChatRole.USER, '上一轮问题'),
      new PromptMessage(ChatRole.ASSISTANT, '上一轮回答')],
  }));
  eq(withHistory.prompt.messages.length, 3, '历史 2 条 + 当前 1 条');
  eq(withHistory.prompt.messages[0].content, '上一轮问题', '历史顺序（旧在前）');
  eq(withHistory.prompt.messages[1].content, '上一轮回答', '历史顺序（新在后）');
  ok(withHistory.prompt.messages[2].content.indexOf('章节：') >= 0, '当前任务是最后一条');
}

/* ═══════════════════════ 6. prepare：预算裁剪 ═══════════════════════ */
console.log('\n[6] prepare：预算不足时的裁剪（历史先删，正文后缩）');
{
  const history = [
    new PromptMessage(ChatRole.USER, cjk(100)),
    new PromptMessage(ChatRole.ASSISTANT, cjk(100)),
  ];
  const generous = new AiTaskRunner(null, budgetOf(0));
  const full = generous.prepare(inputOf({ history }));
  eq(full.prompt.complete, true, '不限预算 → complete');
  eq(full.prompt.droppedHistoryCount, 0, '不丢历史');

  // 略紧：先删历史
  const tight = new AiTaskRunner(null, budgetOf(full.prompt.estimatedTokens - 1));
  const r1 = tight.prepare(inputOf({ history }));
  eq(r1.prompt.droppedHistoryCount, 1, '超 1 token → 删 1 条历史');
  eq(r1.prompt.contentTruncated, false, '正文未截断');
  ok(r1.prompt.userContent.indexOf(inputOf().content) >= 0, '正文完整');

  // 历史删光后刚好装下：不截正文（章节摘要模板本身 97 token + 正文 84）
  const justEnough = new AiTaskRunner(null, budgetOf(200));
  const r1b = justEnough.prepare(inputOf({ history }));
  eq(r1b.prompt.droppedHistoryCount, 2, '历史全删');
  eq(r1b.prompt.contentTruncated, false, '200 预算：正文刚好放得下，不截');
  le(r1b.prompt.estimatedTokens, 200, '不超预算');

  // 很紧：正文截断
  const veryTight = new AiTaskRunner(null, budgetOf(150));
  const r2 = veryTight.prepare(inputOf({ history }));
  eq(r2.prompt.droppedHistoryCount, 2, '历史全删');
  eq(r2.prompt.contentTruncated, true, '正文被截断');
  eq(r2.prompt.contentDropped, false, '正文没被整块丢弃');
  le(r2.prompt.estimatedTokens, 150, '不超预算');

  // 极紧：正文丢弃，但模板骨架还在
  const extreme = new AiTaskRunner(null, budgetOf(60));
  const r3 = extreme.prepare(inputOf({ history }));
  eq(r3.prompt.contentDropped, true, '正文整块丢弃');
  eq(r3.prompt.overBudget, true, '骨架本身也超预算 → 如实报告');
  ok(r3.prompt.userContent.indexOf('章节：第 3 章 出港') >= 0, '骨架仍完整');
}

/* ═══════════════════════ 7. run：成功路径 ═══════════════════════ */
console.log('\n[7] run：成功路径');
{
  const provider = makeProvider('这是章节摘要。');
  const runner = new AiTaskRunner(provider, budgetOf(10000), makeConfig());
  const result = await runner.run(inputOf());

  eq(result.ok, true, 'ok = true');
  eq(result.text, '这是章节摘要。', '正文透传');
  eq(result.taskType, AiTaskType.CHAPTER_SUMMARY, 'taskType 回填');
  eq(result.model, 'fake-model', 'model 来自响应');
  eq(result.completionTokens, 42, 'completion tokens 回填');
  eq(result.providerName, '测试提供方', 'providerName 回填');
  eq(result.error, '', '没有错误');
  ok(result.promptTokens > 0, 'promptTokens 有值', result.promptTokens);
  eq(result.promptTokens, result.promptDetail.estimatedTokens, 'promptTokens 与明细一致');
  eq(result.droppedHistoryCount, 0, '没丢历史');
  eq(result.notes.length, 0, '无诊断');

  eq(provider.calls.length, 1, '调用了一次 provider');
  const sent = provider.calls[0];
  eq(sent.messages.length, 1, '发出 1 条消息');
  eq(sent.temperature, TEMPERATURE_SUMMARY, '温度按模板');
  eq(sent.maxTokens, 0, '输出上限 0（不发）');
  eq(sent.stream, false, '非流式');

  // 成功但正文为空
  const empty = makeProvider('   ');
  const emptyResult = await new AiTaskRunner(empty, budgetOf(10000)).run(inputOf());
  eq(emptyResult.ok, false, '空白正文 → ok = false');
  ok(emptyResult.error.indexOf('空内容') >= 0, '错误写明空内容', emptyResult.error);
}

/* ═══════════════════════ 8. run：失败路径都不抛、不泄漏密钥 ═══════════════════════ */
console.log('\n[8] run：无 provider / 校验不过 / provider 抛错');
{
  // 无 provider
  const noProvider = await new AiTaskRunner(null).run(inputOf());
  eq(noProvider.ok, false, 'ok = false');
  eq(noProvider.error, '未配置 AI 提供方', '没有 provider 的提示');

  // 输入校验不过（不缺正文，是自定义缺指令）
  const invalid = await new AiTaskRunner(makeProvider('x')).run(inputOf({
    taskType: AiTaskType.CUSTOM, instruction: '', question: '',
  }));
  eq(invalid.ok, false, '校验不过 ok = false');
  ok(invalid.error.indexOf('任务输入不完整') >= 0, '错误前缀', invalid.error);
  ok(invalid.error.indexOf('缺少指令') >= 0, '错误原因', invalid.error);

  // provider 抛 AiProviderError（已脱敏）
  const err = new AiProviderError('测试提供方', 'chat 请求', 401,
    'Invalid key ' + FAKE_KEY.substring(0, 4) + '****' + FAKE_KEY.substring(FAKE_KEY.length - 4));
  const failed = await new AiTaskRunner(makeProvider('x', err), budgetOf(10000), makeConfig())
    .run(inputOf());
  eq(failed.ok, false, 'provider 抛错 → ok = false');
  ok(failed.error.indexOf('测试提供方') >= 0, '错误里带 provider 名', failed.error);
  ok(failed.error.indexOf('401') >= 0, '错误里带状态码', failed.error);
  ok(failed.error.indexOf(FAKE_KEY) < 0, '错误里没有明文密钥', failed.error);

  // provider 抛普通 Error
  const plain = await new AiTaskRunner(makeProvider('x', new Error('boom'))).run(inputOf());
  eq(plain.ok, false, '普通异常也不抛');
  eq(plain.error, 'boom', '错误信息透传');

  // 校验不过时不该调用 provider
  const spied = makeProvider('不该被调用');
  await new AiTaskRunner(spied).run(inputOf({ content: '' }));
  eq(spied.calls.length, 0, '校验不过时不发请求');
}

/* ═══════════════════════ 9. budgetFor：按模型窗口算预算 ═══════════════════════ */
console.log('\n[9] budgetFor：contextWindow - 输出预留');
{
  eq(AiTaskRunner.budgetFor(makeConfig({ contextWindow: 32000 }), 4000).maxPromptTokens,
    28000, '32k - 4k = 28k');
  eq(AiTaskRunner.budgetFor(makeConfig({ contextWindow: 32000 }), 0).maxPromptTokens,
    32000, '无输出预留 → 全窗口');
  eq(AiTaskRunner.budgetFor(makeConfig({ contextWindow: 0 }), 4000).maxPromptTokens,
    6000, '窗口未知 → 默认 6000 不猜');
  eq(AiTaskRunner.budgetFor(makeConfig({ contextWindow: 1000 }), 5000).maxPromptTokens,
    500, '预留超过窗口 → 半个窗口');
  eq(AiTaskRunner.budgetFor(makeConfig({ contextWindow: 8000, maxTokens: 2000 }), 0).maxPromptTokens,
    6000, 'maxOutputTokens 为 0 时用配置的 maxTokens 做预留');

  const budget = AiTaskRunner.budgetFor(makeConfig({ contextWindow: 32000 }), 4000);
  eq(budget.includeHistory, true, '默认带历史');
  eq(budget.allowDropContent, true, '默认允许丢正文');
  eq(budget.appendQuestionIfMissing, true, '默认补问题');
}

/* ═══════════════════════ 10. setProvider / copyBudget ═══════════════════════ */
console.log('\n[10] setProvider / copyBudget');
{
  const runner = new AiTaskRunner(null, budgetOf(100));
  const p = makeProvider('换过之后');
  runner.setProvider(p, makeConfig({ name: '新提供方' }));
  const result = await runner.run(inputOf());
  eq(result.ok, true, '换 provider 后能跑');
  eq(result.providerName, '新提供方', '配置也跟着换');

  const source = budgetOf(555, { minHistoryKeep: 3, includeHistory: false, allowDropContent: false });
  const copied = AiTaskRunner.copyBudget(source);
  eq(copied.maxPromptTokens, 555, 'copy 预算上限');
  eq(copied.minHistoryKeep, 3, 'copy minHistoryKeep');
  eq(copied.includeHistory, false, 'copy includeHistory');
  eq(copied.allowDropContent, false, 'copy allowDropContent');
  copied.maxPromptTokens = 1;
  eq(source.maxPromptTokens, 555, 'copy 是副本');
}

/* ═══════════════════════ 11. 自定义任务端到端 ═══════════════════════ */
console.log('\n[11] 自定义任务：指令 + 正文 + 问题');
{
  const provider = makeProvider('处理完毕。');
  const runner = new AiTaskRunner(provider, budgetOf(10000), makeConfig());
  const result = await runner.run(inputOf({
    taskType: AiTaskType.CUSTOM,
    instruction: '把这段改写成文言文',
    content: '今天天气很好。',
    question: '能更古雅一点吗？',
  }));

  eq(result.ok, true, 'ok');
  const messages = provider.calls[0].messages;
  eq(messages.length, 2, '模板消息 + 补的提问消息');
  ok(messages[0].content.indexOf('把这段改写成文言文') >= 0, '指令注入');
  ok(messages[0].content.indexOf('今天天气很好。') >= 0, '正文注入');
  eq(messages[1].content, '能更古雅一点吗？', '模板无 {{question}} → 补一条 user');
  eq(result.temperature, TEMPERATURE_CUSTOM, '自定义温度');
  eq(provider.calls[0].temperature, TEMPERATURE_CUSTOM, '发出的请求也带对了温度');
}

/* ═══════════════════════ 12. TaskTemplate / TaskResult 默认值 ═══════════════════════ */
console.log('\n[12] 数据结构默认值');
{
  const t = new TaskTemplate();
  eq(t.taskType, AiTaskType.CUSTOM, '默认 taskType');
  eq(t.promptTemplate, '', '默认空模板');
  eq(t.requireContent, true, '默认要正文');
  const c = t.copy();
  c.name = 'x';
  eq(t.name, '', 'copy 独立');

  const r = new TaskResult();
  eq(r.ok, false, '默认 ok = false');
  eq(r.error, '', '默认无错误');
  eq(r.droppedHistoryCount, 0, '默认 0');
  eq(r.promptDetail.messages.length, 0, '默认空明细');

  const p = new PreparedTask();
  eq(p.problem, '', '默认无校验问题');
  eq(p.temperature, 0.7, '默认温度');
}

}

main().then(() => U.finish(), U.guard);
