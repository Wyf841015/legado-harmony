/**
 * Android 版 Legado 网络 TTS 源（`url,{json}`）导入解析 —— 纯函数，无 @kit 依赖。
 *
 * 为什么需要它：
 *   Android 版把「URL 模板 + 选项 JSON」压成一行分享，模板里允许
 *   `{{java.encodeURI(java.encodeURI(speakText))}}` 函数调用与
 *   `{{(speakSpeed + 5) / 25+ 4}}` 四则运算；本工程的 TtsTemplate 只做固定占位符
 *   替换（不执行脚本），直接粘贴会把表达式当字面文本发给服务器。
 *
 * 本模块做「导入期一次性翻译」，把 Android 原文转成 App 原生模板：
 *   · `{{java.encodeURI(speakText)}}`                    → `{{speakTextEncoded}}`
 *   · `{{java.encodeURI(java.encodeURI(speakText))}}`    → `{{speakTextDoubleEncoded}}`
 *   · `{{(speakSpeed + 5) / 25+ 4}}`                     → `{{speakSpeed}}`（直连用户倍速）
 *   · 不含 speakSpeed 的纯常量算术表达式                 → 按 Java 语义求值成整数字面量
 *   · `method` / `body` / `header` / `contentType`       → 拆到对应配置字段
 *
 * 无法识别的表达式原样保留，并在 hint 里提示用户手改，绝不静默吞掉。
 */
import { JsonUtils, JsonResult } from '../utils/JsonUtils';
import {
  TtsTemplate,
  TTS_PLACEHOLDER_TEXT,
  TTS_PLACEHOLDER_TEXT_ENCODED,
  TTS_PLACEHOLDER_TEXT_DOUBLE_ENCODED,
  TTS_PLACEHOLDER_SPEED
} from './TtsEngine';

/** 解析结果（供 TtsEnginePage 直接填编辑浮层） */
export class AndroidTtsImportResult {
  ok: boolean = false;
  error: string = '';
  name: string = '';
  urlTemplate: string = '';
  method: string = 'GET';
  headerText: string = '';
  bodyTemplate: string = '';
  contentType: string = '';
  /** 纯常量算术表达式求值数量 */
  evaluatedCount: number = 0;
  /** 依赖 speakSpeed 的表达式直连到 {{speakSpeed}} 的数量 */
  speedLinkedCount: number = 0;
  hint: string = '';
}

/** 剥掉 java.encodeURI 后的内核表达式与层数 */
class StrippedEncode {
  core: string = '';
  depth: number = 0;
}

/** url,{json} 拆分结果 */
class SourceSplit {
  url: string = '';
  json: string = '';
}

/** 表达式翻译计数（用对象而非返回值，避免多处累加传参） */
class TranslateStats {
  evaluated: number = 0;
  speedLinked: number = 0;
}

/**
 * 极简 Java 风格算术求值器：+ - * / 括号、整数/小数、speakSpeed 变量。
 * 两操作数均为整数时 `/` 按 Java 整数除法截断（与 Android 版 `(speakSpeed+5)/25` 一致）。
 */
class ArithParser {
  private src: string = '';
  private pos: number = 0;
  private speed: number = 5;
  valid: boolean = true;

  parse(expr: string, speed: number): number {
    this.src = expr;
    this.pos = 0;
    this.speed = speed;
    this.valid = true;
    const value: number = this.termExpr();
    this.skipSpace();
    if (!this.valid || this.pos !== this.src.length) {
      this.valid = false;
      return 0;
    }
    return value;
  }

  private peek(): string {
    return this.pos < this.src.length ? this.src.charAt(this.pos) : '';
  }

  private skipSpace(): void {
    while (this.pos < this.src.length && this.src.charAt(this.pos) === ' ') {
      this.pos++;
    }
  }

  private termExpr(): number {
    let left: number = this.factor();
    while (this.valid) {
      this.skipSpace();
      const op: string = this.peek();
      if (op !== '+' && op !== '-') {
        break;
      }
      this.pos++;
      const right: number = this.factor();
      left = op === '+' ? left + right : left - right;
    }
    return left;
  }

  private factor(): number {
    let left: number = this.unary();
    while (this.valid) {
      this.skipSpace();
      const op: string = this.peek();
      if (op !== '*' && op !== '/') {
        break;
      }
      this.pos++;
      const right: number = this.unary();
      if (op === '/') {
        if (right === 0) {
          this.valid = false;
          return 0;
        }
        left = Number.isInteger(left) && Number.isInteger(right)
          ? Math.trunc(left / right) : left / right;
      } else {
        left = left * right;
      }
    }
    return left;
  }

  private unary(): number {
    this.skipSpace();
    const ch: string = this.peek();
    if (ch === '+') {
      this.pos++;
      return this.unary();
    }
    if (ch === '-') {
      this.pos++;
      return -this.unary();
    }
    if (ch === '(') {
      this.pos++;
      const value: number = this.termExpr();
      this.skipSpace();
      if (this.peek() !== ')') {
        this.valid = false;
        return 0;
      }
      this.pos++;
      return value;
    }
    if (ch >= '0' && ch <= '9') {
      let value: number = 0;
      let frac: number = 0;
      let seenDot: boolean = false;
      while (this.pos < this.src.length) {
        const c: string = this.src.charAt(this.pos);
        if (c >= '0' && c <= '9') {
          value = value * 10 + (c.charCodeAt(0) - 48);
          if (seenDot) {
            frac++;
          }
          this.pos++;
        } else if (c === '.' && !seenDot) {
          seenDot = true;
          this.pos++;
        } else {
          break;
        }
      }
      return seenDot ? value / Math.pow(10, frac) : value;
    }
    const rest: string = this.src.substring(this.pos).toLowerCase();
    if (rest.indexOf('speakspeed') === 0) {
      this.pos += 10;
      return this.speed;
    }
    this.valid = false;
    return 0;
  }
}

/** 逐个剥掉外层 `java.encodeURI(...)`，返回内核表达式与层数 */
function stripEncodeUri(expr: string): StrippedEncode {
  let core: string = expr.trim();
  let depth: number = 0;
  const head: string = 'java.encodeURI(';
  while (core.startsWith(head) && core.endsWith(')')) {
    const openAt: number = head.length - 1;
    let level: number = 0;
    let matched: boolean = false;
    for (let i: number = openAt; i < core.length; i++) {
      const c: string = core.charAt(i);
      if (c === '(') {
        level++;
      } else if (c === ')') {
        level--;
        if (level === 0) {
          matched = i === core.length - 1;
          break;
        }
      }
    }
    if (!matched) {
      break;
    }
    core = core.substring(head.length, core.length - 1).trim();
    depth++;
  }
  const out: StrippedEncode = new StrippedEncode();
  out.core = core;
  out.depth = depth;
  return out;
}

/** 单个 `{{...}}` 表达式 → 本工程模板片段 */
function translateExpression(expr: string, refSpeed: number, stats: TranslateStats): string {
  const stripped: StrippedEncode = stripEncodeUri(expr);
  const core: string = stripped.core;
  const depth: number = stripped.depth;
  if (core === 'speakText') {
    if (depth >= 2) {
      return TTS_PLACEHOLDER_TEXT_DOUBLE_ENCODED;
    }
    if (depth === 1) {
      return TTS_PLACEHOLDER_TEXT_ENCODED;
    }
    return TTS_PLACEHOLDER_TEXT;
  }
  const parser: ArithParser = new ArithParser();
  const value: number = parser.parse(core, refSpeed);
  if (parser.valid) {
    if (core.toLowerCase().indexOf('speakspeed') >= 0) {
      // 依赖朗读语速：直连 {{speakSpeed}}，由 TtsTemplate 按用户倍速实时换算。
      // 本工程的 0..80 口径与 Android 版 speakSpeed 一致，若求值成导入那一刻的
      // 常量（如 spd=4），朗读页调语速就完全不起作用。
      stats.speedLinked++;
      return TTS_PLACEHOLDER_SPEED;
    }
    const literal: string = `${Math.trunc(value)}`;
    stats.evaluated++;
    return depth > 0 ? TtsTemplate.encodeComponent(literal) : literal;
  }
  // 不认识的表达式原样保留，不静默丢弃
  return '{{' + expr + '}}';
}

/** 扫描模板里的 `{{...}}` 并逐段翻译 */
export function translateAndroidTemplate(template: string, refSpeed: number,
  stats: TranslateStats): string {
  let out: string = '';
  let from: number = 0;
  while (true) {
    const start: number = template.indexOf('{{', from);
    if (start < 0) {
      break;
    }
    const end: number = template.indexOf('}}', start + 2);
    if (end < 0) {
      break;
    }
    out += template.substring(from, start);
    out += translateExpression(template.substring(start + 2, end), refSpeed, stats);
    from = end + 2;
  }
  return out + template.substring(from);
}

function optStr(opts: Record<string, ESObject>, key: string): string {
  const v: ESObject = opts[key];
  return typeof v === 'string' ? v as string : '';
}

/** 拆分 `url,{json}`（按顶层逗号 + 后接 `{` 定位，URL 里的逗号不会误切） */
function splitSource(raw: string): SourceSplit {
  let cut: number = -1;
  let brace: number = 0;
  let inString: boolean = false;
  for (let i: number = 0; i < raw.length; i++) {
    const c: string = raw.charAt(i);
    if (c === '"' && (i === 0 || raw.charAt(i - 1) !== '\\')) {
      inString = !inString;
      continue;
    }
    if (inString) {
      continue;
    }
    if (c === '{') {
      brace++;
    } else if (c === '}') {
      brace--;
    } else if (c === ',' && brace === 0 && raw.substring(i + 1).trim().startsWith('{')) {
      cut = i;
      break;
    }
  }
  const out: SourceSplit = new SourceSplit();
  if (cut < 0) {
    out.url = raw.trim();
    out.json = '';
    return out;
  }
  out.url = raw.substring(0, cut).trim();
  out.json = raw.substring(cut + 1).trim();
  return out;
}

/** 从 URL 提取主机名作为默认引擎名 */
function defaultNameOf(url: string): string {
  const m: RegExpExecArray | null = /^https?:\/\/([^/?#]+)/i.exec(url);
  const host: string = m === null ? '' : m[1].replace(/^www\./i, '');
  return host.length > 0 ? 'Android 导入 · ' + host : 'Android 导入';
}

/** 检测 URL 查询串里重复的参数名；只提示不替用户选，避免静默改错音色 */
function duplicateQueryKeys(url: string): string[] {
  const qAt: number = url.indexOf('?');
  if (qAt < 0) {
    return [];
  }
  const hashAt: number = url.indexOf('#', qAt);
  const query: string = hashAt < 0 ? url.substring(qAt + 1) : url.substring(qAt + 1, hashAt);
  const parts: string[] = query.split('&');
  const seen: Set<string> = new Set<string>();
  const dup: Set<string> = new Set<string>();
  for (let i = 0; i < parts.length; i++) {
    const part: string = parts[i];
    const eqAt: number = part.indexOf('=');
    const key: string = (eqAt < 0 ? part : part.substring(0, eqAt)).trim();
    if (key.length === 0) {
      continue;
    }
    if (seen.has(key)) {
      dup.add(key);
    } else {
      seen.add(key);
    }
  }
  const out: string[] = [];
  dup.forEach((k: string): void => {
    out.push(k);
  });
  return out;
}

/**
 * 解析 Android 版一行配置，返回可直接填进编辑浮层的字段。
 * @param raw 用户粘贴的 `url,{...}` 原文，或仅 URL
 * @param refSpeed 表达式求值参考语速（默认 5 = Android 版标准语速）
 */
export function parseAndroidTtsSource(raw: string, refSpeed: number = 5): AndroidTtsImportResult {
  const out: AndroidTtsImportResult = new AndroidTtsImportResult();
  const trimmed: string = raw === null || raw === undefined ? '' : raw.trim();
  if (trimmed.length === 0) {
    out.error = '请先粘贴 Android 版引擎配置';
    return out;
  }
  const split: SourceSplit = splitSource(trimmed);
  if (split.url.length === 0) {
    out.error = '缺少接口 URL';
    return out;
  }
  if (split.url.startsWith('{')) {
    out.error = '不是 url,{json} 格式：缺少前面的接口 URL';
    return out;
  }
  let opts: Record<string, ESObject> = {};
  if (split.json.length > 0) {
    const parsed: JsonResult = JsonUtils.safeParse(split.json);
    if (!parsed.ok) {
      out.error = '配置里的 JSON 解析失败：' + parsed.error;
      return out;
    }
    const obj: Record<string, ESObject> | null = JsonUtils.parseObject(split.json);
    if (obj === null) {
      out.error = '配置里的 JSON 必须是对象';
      return out;
    }
    opts = obj;
  }
  const stats: TranslateStats = new TranslateStats();
  out.urlTemplate = translateAndroidTemplate(split.url, refSpeed, stats);
  out.bodyTemplate = translateAndroidTemplate(optStr(opts, 'body'), refSpeed, stats);
  const rawHeader: ESObject = opts['header'];
  let headerText: string = '';
  if (typeof rawHeader === 'string') {
    headerText = rawHeader as string;
  } else if (rawHeader !== null && rawHeader !== undefined) {
    headerText = JSON.stringify(rawHeader);
  }
  out.headerText = translateAndroidTemplate(headerText, refSpeed, stats);
  out.contentType = optStr(opts, 'contentType');
  out.method = optStr(opts, 'method').trim().toUpperCase();
  if (out.method.length === 0) {
    out.method = out.bodyTemplate.length > 0 ? 'POST' : 'GET';
  }
  if (out.method !== 'GET' && out.method !== 'POST'
    && out.method !== 'PUT' && out.method !== 'DELETE') {
    out.error = '不支持的请求方法：' + out.method;
    return out;
  }
  out.name = defaultNameOf(split.url);
  out.evaluatedCount = stats.evaluated;
  out.speedLinkedCount = stats.speedLinked;
  if (stats.speedLinked > 0) {
    out.hint = '已把 ' + stats.speedLinked + ' 处依赖语速的表达式直连到 {{speakSpeed}}，'
      + '朗读页调语速会同步生效';
    if (stats.evaluated > 0) {
      out.hint += '；另有 ' + stats.evaluated + ' 处常量表达式已求值';
    }
  } else if (stats.evaluated > 0) {
    out.hint = '已按默认语速求值 ' + stats.evaluated
      + ' 处算术表达式；如需随朗读语速联动，可将对应参数改为 {{speakSpeed}}';
  }
  const dupKeys: string[] = duplicateQueryKeys(out.urlTemplate);
  if (dupKeys.length > 0) {
    const warn: string = '检测到查询参数重复：' + dupKeys.join('、')
      + '；部分服务会直接返回 400，请只保留其中一个';
    out.hint = out.hint.length > 0 ? out.hint + '；' + warn : warn;
  }
  out.ok = true;
  return out;
}
