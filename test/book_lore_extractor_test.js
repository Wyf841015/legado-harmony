/**
 * 叙事资料抽取器单测（ai/BookLoreExtractor.ets）。
 *
 * 抽取器把「AI 调用」和「章节正文取用」都做成注入参数，所以本机可以用假 caller
 * 跑完整流程：分批、跨批去重、围栏/杂文字解析、坏数据丢弃规则、失败继续。
 */
'use strict';
const __ROOT = require("path").join(__dirname, "..");


const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';

function transpile(file) {
  return ts.transpileModule(fs.readFileSync(file, 'utf8'), {
    compilerOptions: {
      target: ts.ScriptTarget.ES2020,
      module: ts.ModuleKind.CommonJS,
      experimentalDecorators: true,
    },
  }).outputText;
}

const cache = new Map();
function loadEts(file) {
  if (cache.has(file)) {
    return cache.get(file).exports;
  }
  const mod = { exports: {} };
  cache.set(file, mod);
  new Function('exports', 'module', 'require', transpile(file))(mod.exports, mod, (spec) => {
    if (!spec.startsWith('.')) {
      return {};
    }
    let p = path.resolve(path.dirname(file), spec);
    if (!p.endsWith('.ets')) {
      p += '.ets';
    }
    return loadEts(p);
  });
  return mod.exports;
}

const X = loadEts(path.join(ETS, 'ai/BookLoreExtractor.ets'));

let pass = 0;
let fail = 0;
const ok = (n, c, x) => {
  if (c) {
    pass++;
    console.log(`  ✓ ${n}`);
  } else {
    fail++;
    console.log(`  ✗ ${n}${x !== undefined ? ' → ' + x : ''}`);
  }
};

const BOOK = 'https://x.com/book/1';
const GOOD = JSON.stringify({
  characters: [
    { name: '沈micro', aliases: ['小沈'], role: '主角', personality: '冷静', summary: '外门弟子' },
    { name: '林婉儿', aliases: [], role: '配角', personality: '活泼', summary: '同门' },
  ],
  knowledge: [
    { type: '地点', title: '青云山', keywords: ['山门'], content: '宗门所在', priority: 2 },
    { type: '', title: '灵石', keywords: [], content: '货币', priority: 1 },
  ],
  events: [
    { character: '沈micro', chapterTitle: '第一章', eventTimeText: '清晨', content: '入门拜师', importance: 3 },
    { character: '不存在的人', chapterTitle: '第一章', eventTimeText: '', content: '路人路过', importance: 0 },
    { character: '沈micro', chapterTitle: '第一章', eventTimeText: '', content: '', importance: 0 },
  ],
  relations: [
    { from: '沈micro', to: '林婉儿', relationType: '同门', summary: '互相照应', attitude: '友善' },
    { from: '沈micro', to: '不存在的人', relationType: '未知', summary: '', attitude: '' },
    { from: '沈micro', to: '沈micro', relationType: '自反', summary: '', attitude: '' },
  ],
});

console.log('\n== 1. parseLore：四类实体与丢弃规则 ==');
{
  const r = X.parseLore(BOOK, GOOD, 1000);
  ok('角色 2 条（同名去重）', r.characters.length === 2, r.characters.length);
  ok('角色带 bookUrl/source/时间戳',
    r.characters[0].bookUrl === BOOK && r.characters[0].source === 'ai' && r.characters[0].createdAt === 1000);
  ok('aliases 存成 JSON', r.characters[0].aliasesJson === JSON.stringify(['小沈']), r.characters[0].aliasesJson);
  ok('知识 2 条（type 缺省填「其它」）',
    r.knowledge.length === 2 && r.knowledge[1].type === '其它', JSON.stringify(r.knowledge.map((k) => k.type)));
  ok('priority 数值保留', r.knowledge[0].priority === 2, r.knowledge[0].priority);
  ok('事件丢弃空正文，保留 2 条', r.events.length === 2, r.events.length);
  ok('未知角色的事件 characterId 置空', r.events[1].characterId === '', r.events[1].characterId);
  ok('已知角色的事件挂上 char id',
    r.events[0].characterId === `${BOOK}#char#沈micro`, r.events[0].characterId);
  ok('关系丢弃悬空/自反，保留 1 条', r.relations.length === 1, r.relations.length);
  ok('关系两端都映射成 char id',
    r.relations[0].fromCharacterId === `${BOOK}#char#沈micro`
    && r.relations[0].toCharacterId === `${BOOK}#char#林婉儿`);
  ok('无错误', r.error === '', r.error);
}

console.log('\n== 2. 宽容解析：围栏 / 解释文字 / 非法 JSON ==');
{
  const fenced = '好的，结果如下：\n```json\n' + GOOD + '\n```\n以上。';
  const r1 = X.parseLore(BOOK, fenced, 1);
  ok('```json 围栏 + 前后解释文字可解析', r1.characters.length === 2, r1.characters.length);

  const r2 = X.parseLore(BOOK, '抱歉我无法完成', 1);
  ok('非 JSON → 报错且空结果', r2.isEmpty() && r2.error.indexOf('不是合法 JSON') >= 0, r2.error);

  const r3 = X.parseLore(BOOK, '{"characters":[]}', 1);
  ok('空数组正常解析', r3.isEmpty() && r3.error === '');
}

console.log('\n== 3. loreJsonOf 边界 ==');
{
  ok('空串 → null', X.loreJsonOf('') === null);
  ok('只有前半括号 → null', X.loreJsonOf('{"a":1') === null);
  ok('JSON 前后有噪声可取到', X.loreJsonOf('x{"a":1}y') !== null);
}

console.log('\n== 4. extractLore：分批 + 进度 + 跨批去重 ==');
async function testExtract() {
  const chapters = [
    { title: '第一章', url: 'u1' }, { title: '第二章', url: 'u2' },
    { title: '第三章', url: 'u3' }, { title: '第四章', url: 'u4' },
  ];
  const calls = [];
  const fakeAi = async (prompt) => {
    calls.push(prompt);
    // 每批都返回同一份内容：验证跨批按 id 去重
    return GOOD;
  };
  const fetchChapter = async (c) => `正文-${c.title}`;
  const progress = [];
  const r = await X.extractLore(fakeAi, fetchChapter, BOOK, '测试书', '作者',
    chapters, (d, t, m) => progress.push(`${d}/${t}`), 2);

  ok('2 章一批 → 2 批调用', calls.length === 2, calls.length);
  ok('进度回调 2 次', progress.length === 2 && progress[1] === '2/2', JSON.stringify(progress));
  ok('跨批去重：角色仍 2 条', r.characters.length === 2, r.characters.length);
  ok('跨批去重：关系仍 1 条', r.relations.length === 1, r.relations.length);
  ok('提示词含书名', calls[0].indexOf('测试书') >= 0);
  ok('提示词含章节标题', calls[0].indexOf('第一章') >= 0 && calls[1].indexOf('第三章') >= 0);
  ok('doneBatches=2', r.doneBatches === 2 && r.totalBatches === 2);

  // 正文取不到 → 跳过该批，不调用 AI
  const calls2 = [];
  const fakeAi2 = async (p) => {
    calls2.push(p);
    return GOOD;
  };
  const r2 = await X.extractLore(fakeAi2, async () => '', BOOK, 'B', '', chapters, null, 2);
  ok('正文全空 → 不调用 AI', calls2.length === 0, calls2.length);
  ok('正文全空 → 结果为空且无错误', r2.isEmpty() && r2.error === '');

  // AI 抛错 → 记 error 并停止
  const r3 = await X.extractLore(async () => {
    throw new Error('额度用尽');
  }, fetchChapter, BOOK, 'B', '', chapters, null, 2);
  ok('AI 失败记 error', r3.error.indexOf('额度用尽') >= 0, r3.error);
  ok('AI 失败 → 无数据', r3.isEmpty());

  // 单章取正文抛错 → 该章跳过，其余照常
  const r4 = await X.extractLore(async () => GOOD, async (c) => {
    if (c.title === '第一章') {
      throw new Error('boom');
    }
    return '正文';
  }, BOOK, 'B', '', chapters, null, 4);
  ok('单章失败不影响整体', r4.characters.length === 2, r4.characters.length);
}

console.log('\n== 5. batchTextOf 裁剪 ==');
{
  const chapters = [{ title: 'A', url: '' }, { title: 'B', url: '' }];
  const long = 'x'.repeat(X.LORE_CHAPTER_CHARS + 500);
  const text = X.batchTextOf(chapters, [long, '短正文']);
  ok('超长章节被裁剪', text.indexOf('x'.repeat(X.LORE_CHAPTER_CHARS)) >= 0
    && !text.includes('x'.repeat(X.LORE_CHAPTER_CHARS + 1)));
  ok('包含章节标题', text.indexOf('【A】') >= 0 && text.indexOf('【B】') >= 0);
  ok('空正文章节被跳过', X.batchTextOf(chapters, ['', '']).length === 0);
}

(async () => {
  await testExtract();
  console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
  process.exit(fail === 0 ? 0 : 1);
})();
