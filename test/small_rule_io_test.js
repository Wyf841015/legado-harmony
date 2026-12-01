/**
 * 三类小规则（字典/TXT目录/高亮标签）整表 JSON 导入导出的单元测试。
 * 用 loadEts + STUBS 注入实体 stub，只测纯函数层，不碰数据库。
 */
const path = require('path');
const U = require('./ai_test_util');
const { eq, ok, loadEts, ETS, STUBS } = U;

/* ---- 实体 stub ---- */
class DictRuleStub {
  constructor() {
    this.name = ''; this.urlRule = ''; this.showRule = '';
    this.enabled = true; this.sortNumber = 0;
  }
  static dictRuleFromJson(json) {
    try {
      const o = JSON.parse(json);
      if (!o || typeof o.name !== 'string') return null;
      const r = new DictRuleStub();
      r.name = o.name;
      r.urlRule = typeof o.urlRule === 'string' ? o.urlRule : '';
      r.showRule = typeof o.showRule === 'string' ? o.showRule : '';
      r.enabled = typeof o.enabled === 'boolean' ? o.enabled : true;
      r.sortNumber = typeof o.sortNumber === 'number' ? o.sortNumber : 0;
      return r;
    } catch (e) { return null; }
  }
}
class TxtTocRuleStub {
  constructor() {
    this.id = 0; this.name = ''; this.chapterRule = ''; this.volumeRule = '';
    this.example = ''; this.serialNumber = 0; this.enable = true;
  }
  static txtTocRuleFromJson(json) {
    try {
      const o = JSON.parse(json);
      if (!o || typeof o.name !== 'string') return null;
      const r = new TxtTocRuleStub();
      r.id = typeof o.id === 'number' ? o.id : 0;
      r.name = o.name;
      r.chapterRule = typeof o.chapterRule === 'string' ? o.chapterRule : '';
      r.volumeRule = typeof o.volumeRule === 'string' ? o.volumeRule : '';
      r.example = typeof o.example === 'string' ? o.example : '';
      r.serialNumber = typeof o.serialNumber === 'number' ? o.serialNumber : 0;
      r.enable = typeof o.enable === 'boolean' ? o.enable : true;
      return r;
    } catch (e) { return null; }
  }
}
class HighlightTagRuleStub {
  constructor() {
    this.id = 1; this.title = ''; this.pattern = ''; this.enabled = true; this.order = 0;
  }
}
STUBS[path.join(ETS, 'core/DictRule.ets')] = { DictRule: DictRuleStub };
STUBS[path.join(ETS, 'core/TxtTocRule.ets')] = { TxtTocRule: TxtTocRuleStub };
STUBS[path.join(ETS, 'core/HighlightTagRule.ets')] = { HighlightTagRule: HighlightTagRuleStub };

const IO = loadEts(path.join(ETS, 'viewmodel/SmallRuleIO.ets'));
const {
  dictRulesToJson, parseDictRulesJson,
  txtTocRulesToJson, parseTxtTocRulesJson,
  highlightTagRulesToJson, parseHighlightTagRulesJson,
} = IO;

console.log('\n== 1. 字典规则：导出→解析往返 ==');
{
  const rules = [
    { name: 'A', urlRule: 'u1', showRule: 's1', enabled: true, sortNumber: 3 },
    { name: 'B', urlRule: 'u2', showRule: 's2', enabled: false, sortNumber: 1 },
  ];
  const text = dictRulesToJson(rules);
  const res = parseDictRulesJson(text);
  eq(res.ok, true, '合法 JSON ok');
  eq(res.rules.length, 2, '两条规则');
  eq(res.rules[0].name, 'A', '第一条名字');
  eq(res.rules[0].urlRule, 'u1', 'urlRule 保留');
  eq(res.rules[1].enabled, false, 'enabled 保留');
  eq(res.rules[0].sortNumber, 0, '导入不沿用排序值（置0）');
}

console.log('\n== 2. 字典规则：脏数据跳过 ==');
{
  const text = JSON.stringify([{ name: 'A' }, null, {}, 123, { name: '' }]);
  const res = parseDictRulesJson(text);
  eq(res.rules.length, 1, '只保留一条合法');
  eq(res.skipped, 4, '跳过4条');
  eq(parseDictRulesJson('[]').ok, false, '空数组报错');
  eq(parseDictRulesJson('not json').ok, false, '非法JSON报错');
}

console.log('\n== 3. TXT目录规则：往返 + id重置 ==');
{
  const rules = [
    { id: 99, name: 'D1', chapterRule: 'c', volumeRule: 'v', example: 'e', serialNumber: 5, enable: true },
  ];
  const text = txtTocRulesToJson(rules);
  const res = parseTxtTocRulesJson(text);
  eq(res.ok, true, 'ok');
  eq(res.rules.length, 1, '一条');
  eq(res.rules[0].id, 0, 'id 重置为0不撞库');
  eq(res.rules[0].chapterRule, 'c', 'chapterRule 保留');
  eq(res.rules[0].serialNumber, 5, 'serialNumber 保留');
}

console.log('\n== 4. 高亮标签规则：往返 + 脏数据 ==');
{
  const rules = [
    { title: 'T1', pattern: 'p1', enabled: true, order: 2 },
    { title: 'T2', pattern: 'p2', enabled: false, order: 1 },
  ];
  const text = highlightTagRulesToJson(rules);
  const res = parseHighlightTagRulesJson(text);
  eq(res.ok, true, 'ok');
  eq(res.rules.length, 2, '两条');
  eq(res.rules[0].title, 'T1', 'title 保留');
  eq(res.rules[1].enabled, false, 'enabled 保留');
  const dirty = parseHighlightTagRulesJson(JSON.stringify([{ title: 'X' }, { pattern: 'p' }, { title: 'Y', pattern: 'q' }]));
  eq(dirty.rules.length, 1, '缺字段的跳过');
  eq(dirty.skipped, 2, '跳过2条');
}

console.log('\n== 5. {rules:[...]} 包装格式 ==');
{
  const wrapped = JSON.stringify({ rules: [{ name: 'A', urlRule: 'u' }] });
  const res = parseDictRulesJson(wrapped);
  eq(res.ok, true, '包装格式 ok');
  eq(res.rules.length, 1, '解析出一条');
}

U.finish();
