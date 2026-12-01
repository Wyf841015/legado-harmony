/**
 * 替换规则的导入解析（**纯函数、不碰数据库与文件系统**）。
 *
 * 导出格式见 ReplaceRuleViewModel.exportJson()：13 字段的 JSON 数组。
 * 解析侧必须能吃下自己的导出，同时容忍上游 legado 导出的旧格式差异：
 *   · order vs sortOrder —— 上游字段叫 order
 *   · timeoutMillisecond 可能缺失
 *   · scopeTitle / scopeContent / excludeScope 在早期备份里没有
 *   · 整份文件可能是单个对象而不是数组（手工整理的规则常这样）
 *
 * 解析失败不抛异常，返回带 error 的结果对象 —— 导入入口要把原因原样展示给用户，
 * 抛异常只会变成一句「导入失败」，用户不知道该改哪儿。
 */
import { ReplaceRuleRow, REPLACE_RULE_DEFAULT_TIMEOUT } from '../data/dao/ReplaceRuleDao';

export class ReplaceRuleParseResult {
  /** 解析成功的规则（可能为空） */
  rules: ReplaceRuleRow[] = [];
  /** 跳过的条目数（不是规则 / 缺少必要字段） */
  skipped: number = 0;
  /** 错误或提示文案，'' 表示没问题 */
  error: string = '';

  get ok(): boolean {
    return this.error.length === 0;
  }
}

/** 读字符串字段，类型不对时用默认值（不因单个字段脏掉整条规则） */
function readStr(obj: Record<string, Object>, key: string, def: string): string {
  const v: Object | undefined = obj[key];
  if (v === undefined || v === null) {
    return def;
  }
  if (typeof v === 'string') {
    return v as string;
  }
  if (typeof v === 'number' || typeof v === 'boolean') {
    return `${v}`;
  }
  return def;
}

/** 读布尔字段（上游导出有 true/false，也可能被存成 '1'/'true'） */
function readBool(obj: Record<string, Object>, key: string, def: boolean): boolean {
  const v: Object | undefined = obj[key];
  if (v === undefined || v === null) {
    return def;
  }
  if (typeof v === 'boolean') {
    return v as boolean;
  }
  if (typeof v === 'number') {
    return (v as number) !== 0;
  }
  if (typeof v === 'string') {
    const s: string = (v as string).trim().toLowerCase();
    return s === '1' || s === 'true';
  }
  return def;
}

/** 读整数字段 */
function readInt(obj: Record<string, Object>, key: string, def: number): number {
  const v: Object | undefined = obj[key];
  if (v === undefined || v === null) {
    return def;
  }
  if (typeof v === 'number') {
    const n: number = v as number;
    return Number.isFinite(n) ? Math.floor(n) : def;
  }
  if (typeof v === 'string') {
    const n: number = Number.parseInt((v as string).trim(), 10);
    return Number.isFinite(n) ? n : def;
  }
  return def;
}

/** 单个对象 → 规则；缺 name 或 pattern 视为不是一条规则，返回 null */
function toRule(obj: Record<string, Object>): ReplaceRuleRow | null {
  const name: string = readStr(obj, 'name', '').trim();
  const pattern: string = readStr(obj, 'pattern', '');
  if (name.length === 0 || pattern.length === 0) {
    return null;
  }
  const r: ReplaceRuleRow = new ReplaceRuleRow();
  // id 一律不沿用文件里的值：覆盖导入时沿用旧 id 会把库里无关的行顶掉
  r.id = 0;
  r.name = name;
  r.group = readStr(obj, 'group', '');
  r.pattern = pattern;
  r.replacement = readStr(obj, 'replacement', '');
  r.scope = readStr(obj, 'scope', '');
  r.scopeTitle = readBool(obj, 'scopeTitle', false);
  r.scopeContent = readBool(obj, 'scopeContent', true);
  r.excludeScope = readStr(obj, 'excludeScope', '');
  r.isRegex = readBool(obj, 'isRegex', true);
  r.isEnabled = readBool(obj, 'isEnabled', true);
  r.timeoutMillisecond = readInt(obj, 'timeoutMillisecond', REPLACE_RULE_DEFAULT_TIMEOUT);
  // 上游字段叫 order，自己导出叫 order（见 exportJson），两个都认
  const order: number = readInt(obj, 'order', readInt(obj, 'sortOrder', 0));
  r.sortOrder = order;
  return r;
}

/**
 * 解析导入文本。
 *
 * 接受三种形态：对象数组、单个对象、以及被包在 `{"rules": [...]}` 里的对象。
 */
export function parseReplaceRulesJson(text: string): ReplaceRuleParseResult {
  const out: ReplaceRuleParseResult = new ReplaceRuleParseResult();
  const raw: string = text.trim();
  if (raw.length === 0) {
    out.error = '内容为空';
    return out;
  }
  let parsed: Object | null = null;
  try {
    parsed = JSON.parse(raw) as Object;
  } catch (raw2) {
    out.error = '不是合法的 JSON';
    return out;
  }
  if (parsed === null || parsed === undefined) {
    out.error = '解析结果为空';
    return out;
  }

  const items: Object[] = [];
  if (Array.isArray(parsed)) {
    const arr: Object[] = parsed as Object[];
    for (let i = 0; i < arr.length; i++) {
      items.push(arr[i]);
    }
  } else {
    const obj: Record<string, Object> = parsed as Record<string, Object>;
    const inner: Object | undefined = obj['rules'] !== undefined ? obj['rules'] : obj['replaceRules'];
    if (inner !== undefined && Array.isArray(inner)) {
      const arr: Object[] = inner as Object[];
      for (let i = 0; i < arr.length; i++) {
        items.push(arr[i]);
      }
    } else {
      // 单条规则
      items.push(parsed);
    }
  }

  if (items.length === 0) {
    out.error = '文件里没有规则';
    return out;
  }

  for (let i = 0; i < items.length; i++) {
    const item: Object = items[i];
    if (item === null || item === undefined || Array.isArray(item) || typeof item !== 'object') {
      out.skipped++;
      continue;
    }
    const rule: ReplaceRuleRow | null = toRule(item as Record<string, Object>);
    if (rule === null) {
      out.skipped++;
      continue;
    }
    out.rules.push(rule);
  }

  if (out.rules.length === 0) {
    out.error = '没有可导入的规则（每条都需要 name 和 pattern）';
    return out;
  }
  return out;
}

/**
 * 同名规则的处理方式（对齐书源 BookSourceMergeMode）。
 * 替换规则没有 url 那种天然主键，判重只能按 name，因此三种模式语义是：
 * - OVERWRITE：同名就覆盖（默认，现有行为）
 * - SKIP：同名就跳过不导入
 * - DUPLICATE：同名则改名「原名(副本)」作为新规则插入，原有规则不动
 */
export enum ReplaceRuleMergeMode {
  OVERWRITE = 0,
  SKIP = 1,
  DUPLICATE = 2
}

/** 导入预览的一条（对齐书源页 SourceImportItem 的 New/Update/Existing 分类） */
export class ReplaceRuleImportItem {
  rule: ReplaceRuleRow;
  name: string = '';
  /** '新增' | '更新' | '已存在' | '跳过' | '副本' */
  status: string = '';
  /** 副本模式下的落库名字（与原名不同）；其他模式等于 rule.name */
  targetName: string = '';
  selected: boolean = false;

  constructor(rule: ReplaceRuleRow, status: string, targetName: string = '') {
    this.rule = rule;
    this.name = rule.name;
    this.status = status;
    this.targetName = targetName.length > 0 ? targetName : rule.name;
    this.selected = status !== '已存在' && status !== '跳过';
  }
}

/** 副本命名：base → base(副本) → base(副本2)…，避开已占用的名字 */
export function makeCopyRuleName(base: string, takenNames: Set<string>): string {
  let candidate: string = `${base}(副本)`;
  let seq: number = 2;
  while (takenNames.has(candidate)) {
    candidate = `${base}(副本${seq})`;
    seq++;
  }
  takenNames.add(candidate);
  return candidate;
}

/**
 * 把解析结果与库内已有规则做比对，生成预览条目。
 *
 * 判「更新」还是「已存在」用的是**内容是否不同**，而不是时间戳：替换规则没有
 * lastUpdateTime 字段（书源才有），拿不到可靠的新旧判断，只能比内容 ——
 * 内容有变化才值得默认勾上「更新」，完全一样就归到「已存在」默认不勾。
 */
export function buildImportPreview(parsed: ReplaceRuleRow[], existing: ReplaceRuleRow[],
  mode: ReplaceRuleMergeMode = ReplaceRuleMergeMode.OVERWRITE): ReplaceRuleImportItem[] {
  const out: ReplaceRuleImportItem[] = [];
  // 副本命名要避开库里已有名字，也避开本批次已经生成的副本名
  const takenNames: Set<string> = new Set<string>();
  for (let j = 0; j < existing.length; j++) {
    takenNames.add(existing[j].name);
  }
  for (let i = 0; i < parsed.length; i++) {
    const rule: ReplaceRuleRow = parsed[i];
    let match: ReplaceRuleRow | null = null;
    for (let j = 0; j < existing.length; j++) {
      // 同名视为同一条规则（上游允许同名，这里取第一条匹配，与导入语义一致）
      if (existing[j].name === rule.name) {
        match = existing[j];
        break;
      }
    }
    let status: string = '新增';
    let targetName: string = rule.name;
    if (match !== null) {
      if (mode === ReplaceRuleMergeMode.SKIP) {
        status = '跳过';
      } else if (mode === ReplaceRuleMergeMode.DUPLICATE) {
        // 副本：改名后作为新规则插入，原有不动
        status = '副本';
        targetName = makeCopyRuleName(rule.name, takenNames);
      } else {
        const same: boolean = match.pattern === rule.pattern
          && match.replacement === rule.replacement
          && match.group === rule.group
          && match.isRegex === rule.isRegex
          && match.isEnabled === rule.isEnabled;
        status = same ? '已存在' : '更新';
      }
    }
    out.push(new ReplaceRuleImportItem(rule, status, targetName));
  }
  return out;
}
