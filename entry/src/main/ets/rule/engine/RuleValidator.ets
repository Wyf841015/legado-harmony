/**
 * 书源规则语法校验器（对应实验室设置 `lab.strictRuleCheck`）。
 *
 * 上游 legado 的 SourceValidator 会在导入时跑一遍规则解析。本工程此前没有这一层，
 * 坏规则只有到搜索/抓章时才暴露。开启严格校验后，导入书源时先做静态检查：
 *   · @xpath: 后的表达式用 XPath.validate 校验；
 *   · 括号/方括号配对检查（复合规则里常见笔误）；
 *   · @js: 段的括号配对检查。
 *
 * 只报"确定是错"的问题，`//div[@class]` 这类没有 @xpath: 前缀的裸 XPath 不校验
 * （可能是 CSS 或普通文本），避免误拒正常书源。
 */
import { XPath } from '../xpath/XPath';

export class RuleValidationResult {
  ok: boolean = true;
  errors: string[] = [];

  addError(msg: string): void {
    this.ok = false;
    this.errors.push(msg);
  }
}

/** 校验一条规则字符串，返回错误列表（空数组 = 通过） */
export function validateRule(rule: string, fieldName: string = '规则'): string[] {
  const errors: string[] = [];
  if (rule === null || rule === undefined || rule.length === 0) {
    return errors;
  }
  // 括号配对（忽略单/双引号内的字符，简单状态机）
  checkBrackets(rule, fieldName, errors);
  // 显式 @xpath: 段的表达式校验
  const marker: string = '@xpath:';
  let from: number = 0;
  while (true) {
    const at: number = rule.indexOf(marker, from);
    if (at < 0) {
      break;
    }
    let exprStart: number = at + marker.length;
    let exprEnd: number = rule.length;
    // 表达式到下一个 @xxx: 标记或规则分隔符为止
    for (let i = exprStart; i < rule.length; i++) {
      if (rule[i] === '@' && i + 1 < rule.length && rule[i + 1] !== '@') {
        // 可能是下一段规则；只在形如 @js: / @css: / @xpath: 时截断
        const rest: string = rule.substring(i);
        if (/^@(js|css|xpath|jsonpath|text|html|regex|eval):/.test(rest)) {
          exprEnd = i;
          break;
        }
      }
    }
    const expr: string = rule.substring(exprStart, exprEnd).trim();
    if (expr.length > 0) {
      const err: string = XPath.validate(expr);
      if (err.length > 0) {
        errors.push(`${fieldName} 的 XPath 表达式「${clip(expr)}」无效：${err}`);
      }
    }
    from = exprEnd > at ? exprEnd : at + marker.length;
  }
  return errors;
}

/** 括号/方括号配对检查（跳过引号内字符） */
function checkBrackets(rule: string, fieldName: string, errors: string[]): void {
  const stack: string[] = [];
  let quote: string = '';
  for (let i = 0; i < rule.length; i++) {
    const ch: string = rule[i];
    if (quote.length > 0) {
      if (ch === quote && rule[i - 1] !== '\\') {
        quote = '';
      }
      continue;
    }
    if (ch === '\'' || ch === '"' || ch === '`') {
      quote = ch;
      continue;
    }
    if (ch === '(' || ch === '[' || ch === '{') {
      stack.push(ch);
    } else if (ch === ')' || ch === ']' || ch === '}') {
      const open: string | undefined = stack.pop();
      const expect: string = ch === ')' ? '(' : (ch === ']' ? '[' : '{');
      if (open !== expect) {
        errors.push(`${fieldName} 括号不配对：位置 ${i} 的「${ch}」没有匹配的「${expect}」`);
        break;
      }
    }
  }
  if (stack.length > 0) {
    errors.push(`${fieldName} 有 ${stack.length} 个未闭合的括号`);
  }
}

function clip(s: string): string {
  return s.length > 40 ? s.substring(0, 40) + '…' : s;
}

/**
 * 校验整本书源的规则字段（递归收集字符串值）。
 * 只检查规则对象（ruleSearch/ruleToc/...），不检查 URL、名称等普通字段。
 */
export function validateBookSourceRules(source: Object): string[] {
  const errors: string[] = [];
  const ruleFields: string[] = [
    'ruleSearch', 'ruleExplore', 'ruleBookInfo', 'ruleToc', 'ruleContent', 'ruleReview'
  ];
  const record: Record<string, Object> = source as Record<string, Object>;
  for (let i = 0; i < ruleFields.length; i++) {
    const field: string = ruleFields[i];
    const value: Object | undefined = record[field];
    if (value === undefined || value === null) {
      continue;
    }
    collectAndValidate(value, field, errors);
  }
  return errors;
}

function collectAndValidate(value: Object, path: string, errors: string[]): void {
  if (typeof value === 'string') {
    const found: string[] = validateRule(value as string, path);
    for (let i = 0; i < found.length; i++) {
      errors.push(found[i]);
    }
    return;
  }
  if (Array.isArray(value)) {
    const arr: Object[] = value as Object[];
    for (let i = 0; i < arr.length; i++) {
      collectAndValidate(arr[i], `${path}[${i}]`, errors);
    }
    return;
  }
  if (typeof value === 'object') {
    const rec: Record<string, Object> = value as Record<string, Object>;
    const keys: string[] = Object.keys(rec);
    for (let i = 0; i < keys.length; i++) {
      const k: string = keys[i];
      collectAndValidate(rec[k], `${path}.${k}`, errors);
    }
  }
}
