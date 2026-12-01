/**
 * 三类「小规则」的整表 JSON 导入/导出（纯函数，不碰数据库与文件系统）。
 *
 * 覆盖：字典规则 DictRule / TXT 目录规则 TxtTocRule / 高亮标签规则 HighlightTagRule。
 * 这三页此前完全没有导入导出入口，本文件提供统一的数组序列化与容错解析，
 * 页面只需负责选文件、读文本、落库。
 *
 * 解析口径与 ReplaceRuleIO 一致：
 *   · 接受裸数组 或 {"rules":[...]} 包装；
 *   · 单条坏数据跳过而不是整份失败（skipped++）；
 *   · 导入不沿用文件里的主键 id（换机器后 id 会撞库），交给页面/DAO 重新分配。
 */

import { DictRule } from '../core/DictRule';
import { TxtTocRule } from '../core/TxtTocRule';
import { HighlightTagRule } from '../core/HighlightTagRule';

/** 通用解析结果 */
export class SmallRuleParseResult<T> {
  rules: T[] = [];
  skipped: number = 0;
  error: string = '';

  get ok(): boolean {
    return this.error.length === 0;
  }
}

/** 从 JSON 文本里取出规则数组（裸数组 / {rules:[...]}），失败写 error */
function extractArray(text: string, result: SmallRuleParseResult<ESObject>): void {
  const trimmed: string = text.trim();
  if (trimmed.length === 0) {
    result.error = '内容为空';
    return;
  }
  let root: ESObject;
  try {
    root = JSON.parse(trimmed);
  } catch (e) {
    result.error = '不是合法的 JSON';
    return;
  }
  if (root === null || root === undefined) {
    result.error = '解析结果为空';
    return;
  }
  let arr: ESObject[];
  if (Array.isArray(root)) {
    arr = root as ESObject[];
  } else if (Array.isArray(root.rules)) {
    arr = root.rules as ESObject[];
  } else {
    result.error = 'JSON 里没有规则数组';
    return;
  }
  if (arr.length === 0) {
    result.error = '文件里没有规则';
    return;
  }
  result.rules = arr;
}

/* ───────────────────── 字典规则 ───────────────────── */

export function dictRulesToJson(rules: DictRule[]): string {
  const list: string[] = [];
  for (let i = 0; i < rules.length; i++) {
    const r: DictRule = rules[i];
    list.push(JSON.stringify({
      name: r.name, urlRule: r.urlRule, showRule: r.showRule,
      enabled: r.enabled, sortNumber: r.sortNumber
    }));
  }
  return `[\n${list.join(',\n')}\n]`;
}

export function parseDictRulesJson(text: string): SmallRuleParseResult<DictRule> {
  const out: SmallRuleParseResult<DictRule> = new SmallRuleParseResult<DictRule>();
  const raw: SmallRuleParseResult<ESObject> = new SmallRuleParseResult<ESObject>();
  extractArray(text, raw);
  if (!raw.ok) {
    out.error = raw.error;
    return out;
  }
  for (let i = 0; i < raw.rules.length; i++) {
    const obj: ESObject = raw.rules[i];
    if (obj === null || typeof obj !== 'object') {
      out.skipped++;
      continue;
    }
    const r: DictRule | null = DictRule.dictRuleFromJson(JSON.stringify(obj));
    if (r === null || r.name.length === 0) {
      out.skipped++;
      continue;
    }
    r.sortNumber = 0; // 不沿用导出机的排序值，导入后排到末尾由页面重排
    out.rules.push(r);
  }
  if (out.rules.length === 0) {
    out.error = '没有可导入的字典规则（每条都要有 name）';
  }
  return out;
}

/* ───────────────────── TXT 目录规则 ───────────────────── */

export function txtTocRulesToJson(rules: TxtTocRule[]): string {
  const list: string[] = [];
  for (let i = 0; i < rules.length; i++) {
    const r: TxtTocRule = rules[i];
    list.push(JSON.stringify({
      name: r.name, chapterRule: r.chapterRule, volumeRule: r.volumeRule,
      example: r.example, serialNumber: r.serialNumber, enable: r.enable
    }));
  }
  return `[\n${list.join(',\n')}\n]`;
}

export function parseTxtTocRulesJson(text: string): SmallRuleParseResult<TxtTocRule> {
  const out: SmallRuleParseResult<TxtTocRule> = new SmallRuleParseResult<TxtTocRule>();
  const raw: SmallRuleParseResult<ESObject> = new SmallRuleParseResult<ESObject>();
  extractArray(text, raw);
  if (!raw.ok) {
    out.error = raw.error;
    return out;
  }
  for (let i = 0; i < raw.rules.length; i++) {
    const obj: ESObject = raw.rules[i];
    if (obj === null || typeof obj !== 'object') {
      out.skipped++;
      continue;
    }
    const r: TxtTocRule | null = TxtTocRule.txtTocRuleFromJson(JSON.stringify(obj));
    if (r === null || r.name.length === 0) {
      out.skipped++;
      continue;
    }
    r.id = 0; // 主键交给 DAO 分配，避免换机器撞 id
    out.rules.push(r);
  }
  if (out.rules.length === 0) {
    out.error = '没有可导入的目录规则（每条都要有 name）';
  }
  return out;
}

/* ───────────────────── 高亮标签规则 ───────────────────── */

export function highlightTagRulesToJson(rules: HighlightTagRule[]): string {
  const list: string[] = [];
  for (let i = 0; i < rules.length; i++) {
    const r: HighlightTagRule = rules[i];
    list.push(JSON.stringify({
      title: r.title, pattern: r.pattern, enabled: r.enabled, order: r.order
    }));
  }
  return `[\n${list.join(',\n')}\n]`;
}

export function parseHighlightTagRulesJson(text: string): SmallRuleParseResult<HighlightTagRule> {
  const out: SmallRuleParseResult<HighlightTagRule> = new SmallRuleParseResult<HighlightTagRule>();
  const raw: SmallRuleParseResult<ESObject> = new SmallRuleParseResult<ESObject>();
  extractArray(text, raw);
  if (!raw.ok) {
    out.error = raw.error;
    return out;
  }
  for (let i = 0; i < raw.rules.length; i++) {
    const obj: ESObject = raw.rules[i];
    if (obj === null || typeof obj !== 'object') {
      out.skipped++;
      continue;
    }
    const title: string = typeof obj.title === 'string' ? obj.title as string : '';
    const pattern: string = typeof obj.pattern === 'string' ? obj.pattern as string : '';
    if (title.length === 0 || pattern.length === 0) {
      out.skipped++;
      continue;
    }
    const r: HighlightTagRule = new HighlightTagRule();
    r.title = title;
    r.pattern = pattern;
    r.enabled = typeof obj.enabled === 'boolean' ? obj.enabled as boolean : true;
    r.order = typeof obj.order === 'number' ? obj.order as number : 0;
    out.rules.push(r);
  }
  if (out.rules.length === 0) {
    out.error = '没有可导入的高亮规则（每条都要有 title 和 pattern）';
  }
  return out;
}
