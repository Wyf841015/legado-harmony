/**
 * @js 解释器 · 内置对象与方法。
 *
 * 单位置放「字符串/数组/对象方法 + JSON/Math + 全局函数」，解释器只负责分派。
 * 方法覆盖以**书源实际用法**为准（不是完整 ECMAScript）：
 *   · 字符串：replace/replaceAll/split/trim/substring/slice/indexOf/match/search……
 *   · 数组：join/map/filter/reduce/slice/concat/indexOf/includes/find/sort/reverse……
 *   · 全局：parseInt/parseFloat/isNaN/encodeURIComponent/String/Number/Array/Object/JSON/Math
 *
 * 关键约定：返回 null 表示「这个方法我没实现」，由解释器抛错。
 * **绝不静默返回 undefined** —— 书源里 `result.replace(...)` 若静默失败，
 * 规则会算出空串，用户看到的是"书源坏了"，比报错难查得多。
 */
import {
  JsValue, JsType, toNumber, toJsString, isTruthy, jsEquals, arrayJoin, typeOf, cloneValue,
  numberToJsString, stringToNumber
} from './JsValue';
import { JsInterp, JsEvalError } from './JsInterp';
import { safeCompile } from '../../SafeRegex';

/** 回调调用器（解释器注入：执行用户函数/箭头函数） */
export type JsCallbackInvoker = (fn: JsValue, args: JsValue[], thisArg?: JsValue) => JsValue;

/**
 * String#indexOf / #includes 在 ArkTS 上会把长字符串整段复制成连续 buffer。
 * 在线体检全扫时遇到病态书源，一次 indexOf 就会申请 300MB+ 直接 OOM 退出。
 * 超过 4M 字符（8MB 内存）的扫描直接按“未命中”返回并留日志，不让解释器
 * 把整个 App 拖死；真实章节正文不会到这个量级。
 */
const MAX_STRING_SCAN_CHARS: number = 4 * 1024 * 1024;

/** 方法表：字符串方法 */
const STRING_METHODS: string[] = [
  'charAt', 'charCodeAt', 'codePointAt', 'indexOf', 'lastIndexOf', 'includes',
  'startsWith', 'endsWith', 'slice', 'substring', 'substr', 'split', 'replace',
  'replaceAll', 'trim', 'trimStart', 'trimEnd', 'toUpperCase', 'toLowerCase',
  'toLocaleUpperCase', 'toLocaleLowerCase', 'repeat', 'padStart', 'padEnd',
  'match', 'matchAll', 'search', 'concat', 'toString', 'valueOf', 'at', 'localeCompare',
  // Kotlin `String.toCharArray()` 风格：书源里对字符串调 toArray() 取字符数组
  'toArray'
];

/** 方法表：数组方法 */
const ARRAY_METHODS: string[] = [
  'join', 'slice', 'concat', 'map', 'filter', 'forEach', 'reduce', 'reduceRight',
  'indexOf', 'lastIndexOf', 'includes', 'find', 'findIndex', 'some', 'every',
  'push', 'pop', 'shift', 'unshift', 'splice', 'sort', 'reverse', 'flat', 'flatMap', 'fill', 'at',
  'toString', 'keys', 'values', 'entries',
  // Java/Kotlin 集合风格：书源常把 result 当 ArrayList 用
  // （`list.size()` / `list.get(i)` / `list.isEmpty()` / `list.toArray()`）
  'size', 'toArray', 'get', 'isEmpty'
];

/** 方法表：对象方法 */
const OBJECT_METHODS: string[] = ['hasOwnProperty', 'toString', 'valueOf', 'propertyIsEnumerable',
  // Java Map/Set 风格：`map.size()`。注意 new Set()/new Map() 已把 size 做成**属性**，
  // 书源两种写法都有（`s.size` 与 `s.size()`），callObject 里两者都接受。
  'size',
  // Date 实例（本解释器的 Date 是一个带 __ms 的普通对象，见 JsInterp.newBuiltin 的 Date 分支）
  'getTime', 'getFullYear', 'getMonth', 'getDate', 'getDay', 'getHours', 'getMinutes',
  'getSeconds', 'getMilliseconds', 'toISOString', 'toJSON',
  'getUTCFullYear', 'getUTCMonth', 'getUTCDate', 'getUTCDay', 'getUTCHours',
  'getUTCMinutes', 'getUTCSeconds', 'getUTCMilliseconds', 'toUTCString', 'toGMTString',
  'toLocaleString', 'toLocaleDateString', 'toLocaleTimeString',
  // Set / Map（用带 __kind 的普通对象承载，方法在这里分派）
  'add', 'clear', 'delete', 'keys', 'values', 'entries', 'forEach', 'set', 'get', 'has'];

/** 方法表：数字方法（书源里 toFixed 常用于数值格式化，如字数/评分） */
const NUMBER_METHODS: string[] = ['toFixed', 'toPrecision', 'toExponential', 'toString',
  'valueOf', 'toLocaleString'];

/** 方法表：函数方法（call / apply / bind 都保留 thisArg） */
const FUNCTION_METHODS: string[] = ['call', 'apply', 'bind'];

export class JsBuiltins {
  private interp: JsInterp;

  constructor(interp: JsInterp) {
    this.interp = interp;
  }

  /** 是否认识这个「类型.方法」组合（解释器据此决定要不要报错） */
  knowsMethod(receiverType: JsType, method: string): boolean {
    if (receiverType === JsType.STRING) {
      return STRING_METHODS.indexOf(method) >= 0;
    }
    if (receiverType === JsType.ARRAY) {
      return ARRAY_METHODS.indexOf(method) >= 0;
    }
    if (receiverType === JsType.OBJECT) {
      return OBJECT_METHODS.indexOf(method) >= 0;
    }
    return false;
  }

  /* ═════════════ 属性读取（.length 等） ═════════════ */

  /** 读属性；没有该属性返回 undefined（不报错，与 JS 一致） */
  getProperty(receiver: JsValue, name: string): JsValue {
    if (receiver.type === JsType.STRING && name === 'length') {
      return JsValue.ofNum(receiver.str.length);
    }
    if (receiver.type === JsType.ARRAY && name === 'length') {
      return JsValue.ofNum(receiver.arr.length);
    }
    if (receiver.type === JsType.OBJECT) {
      const v: JsValue | undefined = receiver.obj.get(name);
      return v === undefined ? JsValue.undefined() : v;
    }
    if (receiver.type === JsType.ARRAY) {
      // 数组上的非方法属性（length 已处理）
      return JsValue.undefined();
    }
    if (receiver.type === JsType.STRING) {
      // 'abc'[0] 已由 INDEX 节点处理；.0 这种属性访问少见到不必支持
      return JsValue.undefined();
    }
    return JsValue.undefined();
  }

  /* ═════════════ 方法调用 ═════════════ */

  /**
   * 调用方法。不认识返回 null。
   * 数组的变异方法（push/pop/sort/reverse…）会**原地修改** receiver.arr，
   * 与 JS 语义一致（书源里 `arr.sort()` 之后直接用 arr 是常见写法）。
   */
  callMethod(receiver: JsValue, method: string, args: JsValue[],
    invoke: JsCallbackInvoker): JsValue | null {
    if (receiver.type === JsType.STRING) {
      if (STRING_METHODS.indexOf(method) >= 0) {
        return this.callString(receiver.str, method, args, invoke);
      }
      return null;
    }
    if (receiver.type === JsType.ARRAY) {
      if (ARRAY_METHODS.indexOf(method) >= 0) {
        return this.callArray(receiver, method, args, invoke);
      }
      return null;
    }
    if (receiver.type === JsType.OBJECT) {
      if (OBJECT_METHODS.indexOf(method) >= 0) {
        return this.callObject(receiver, method, args);
      }
      return null;
    }
    // 正则对象：书源里 /pattern/.test(str) 极常见（统计 110 个源用到）。
    // flags 里的 g 去掉 —— test/exec 每次都从字符串开头匹配，
    // 上游 Rhino 会维护 lastIndex，但书源几乎都是一次性判断，去掉 g 行为一致。
    if (receiver.type === JsType.REGEX) {
      const source: string = receiver.regexSource;
      const flags: string = receiver.regexFlags.replace(/g/g, '');
      const input: string = args.length > 0 ? toJsString(args[0]) : '';
      let re: RegExp;
      try {
        // P1-2: 书源 JS 的正则字面量必须走安全编译，高危结构降级为空结果
        const compiled: RegExp | null = safeCompile(source, flags);
        if (compiled === null) {
          return method === 'test' ? JsValue.ofBool(false) : JsValue.null();
        }
        re = compiled;
      } catch (e) {
        return null;
      }
      if (method === 'test') {
        return JsValue.ofBool(re.test(input));
      }
      if (method === 'exec') {
        const m: RegExpExecArray | null = re.exec(input);
        if (m === null) {
          return JsValue.null();
        }
        const out: JsValue[] = [];
        for (let i = 0; i < m.length; i++) {
          out.push(JsValue.ofStr(m[i] === undefined ? '' : m[i]));
        }
        if (m.index !== undefined) {
          out.push(JsValue.ofNum(m.index));
        }
        return JsValue.ofArray(out);
      }
      return null;
    }
    // 函数方法（call / apply）
    if (receiver.type === JsType.FUNCTION && FUNCTION_METHODS.indexOf(method) >= 0) {
      return this.callFunction(receiver, method, args, invoke);
    }
    // 数字方法：toFixed / toPrecision / toExponential / toString(radix) 等
    if (receiver.type === JsType.NUMBER && NUMBER_METHODS.indexOf(method) >= 0) {
      return this.callNumber(receiver.num, method, args);
    }
    // 数字/布尔的方法：toString/valueOf 兜底
    if ((receiver.type === JsType.NUMBER || receiver.type === JsType.BOOLEAN)
      && (method === 'toString' || method === 'valueOf')) {
      if (method === 'valueOf') {
        return receiver;
      }
      if (receiver.type === JsType.NUMBER) {
        const radix: number = args.length > 0 ? Math.round(toNumber(args[0])) : 10;
        if (radix === 10 || !Number.isFinite(radix) || radix < 2 || radix > 36) {
          return JsValue.ofStr(numberToJsString(receiver.num));
        }
        return JsValue.ofStr(receiver.num.toString(radix));
      }
      return JsValue.ofStr(toJsString(receiver));
    }
    return null;
  }

  /* ───────────────── 字符串 ───────────────── */

  private callString(s: string, method: string, args: JsValue[],
    invoke: JsCallbackInvoker): JsValue {
    switch (method) {
      // Kotlin `String.toCharArray()`：书源把字符串当字符集合用
      case 'toArray': {
        const out: JsValue[] = [];
        for (let i = 0; i < s.length; i++) {
          out.push(JsValue.ofStr(s.charAt(i)));
        }
        return JsValue.ofArray(out);
      }
      case 'charAt': {
        const i: number = args.length > 0 ? Math.trunc(toNumber(args[0])) : 0;
        return JsValue.ofStr(i >= 0 && i < s.length ? s.charAt(i) : '');
      }
      case 'charCodeAt': {
        const i: number = args.length > 0 ? Math.trunc(toNumber(args[0])) : 0;
        if (i < 0 || i >= s.length) {
          return JsValue.ofNum(NaN);
        }
        return JsValue.ofNum(s.charCodeAt(i));
      }
      case 'codePointAt': {
        const i: number = args.length > 0 ? Math.trunc(toNumber(args[0])) : 0;
        if (i < 0 || i >= s.length) {
          return JsValue.undefined();
        }
        const cp: number | undefined = s.codePointAt(i);
        return cp === undefined ? JsValue.undefined() : JsValue.ofNum(cp);
      }
      case 'indexOf': {
        const needle: string = toJsString(args.length > 0 ? args[0] : JsValue.undefined());
        if (s.length > MAX_STRING_SCAN_CHARS || needle.length > MAX_STRING_SCAN_CHARS) {
          console.warn('[JS-OOM-GUARD] indexOf 超长字符串已跳过: receiver=' + s.length
            + ' needle=' + needle.length);
          return JsValue.ofNum(-1);
        }
        const from: number = args.length > 1 ? Math.trunc(toNumber(args[1])) : 0;
        return JsValue.ofNum(s.indexOf(needle, from < 0 ? 0 : from));
      }
      case 'lastIndexOf': {
        const needle: string = toJsString(args.length > 0 ? args[0] : JsValue.undefined());
        if (s.length > MAX_STRING_SCAN_CHARS || needle.length > MAX_STRING_SCAN_CHARS) {
          console.warn('[JS-OOM-GUARD] lastIndexOf 超长字符串已跳过: receiver=' + s.length
            + ' needle=' + needle.length);
          return JsValue.ofNum(-1);
        }
        return JsValue.ofNum(s.lastIndexOf(needle));
      }
      case 'includes': {
        const needle: string = toJsString(args.length > 0 ? args[0] : JsValue.undefined());
        if (s.length > MAX_STRING_SCAN_CHARS || needle.length > MAX_STRING_SCAN_CHARS) {
          console.warn('[JS-OOM-GUARD] includes 超长字符串已跳过: receiver=' + s.length
            + ' needle=' + needle.length);
          return JsValue.ofBool(false);
        }
        return JsValue.ofBool(s.indexOf(needle) >= 0);
      }
      case 'startsWith': {
        const needle: string = toJsString(args.length > 0 ? args[0] : JsValue.undefined());
        return JsValue.ofBool(s.startsWith(needle));
      }
      case 'endsWith': {
        const needle: string = toJsString(args.length > 0 ? args[0] : JsValue.undefined());
        return JsValue.ofBool(s.endsWith(needle));
      }
      case 'slice': {
        const len: number = s.length;
        const start: number = normalizeIndex(args.length > 0 ? toNumber(args[0]) : 0, len);
        const end: number = args.length > 1 ? normalizeIndex(toNumber(args[1]), len) : len;
        if (end <= start) {
          return JsValue.ofStr('');
        }
        return JsValue.ofStr(s.substring(start, end));
      }
      case 'substring': {
        const len: number = s.length;
        let start: number = args.length > 0 ? clampIndex(toNumber(args[0]), len) : 0;
        let end: number = args.length > 1 ? clampIndex(toNumber(args[1]), len) : len;
        if (start > end) {
          const tmp: number = start;
          start = end;
          end = tmp;
        }
        return JsValue.ofStr(s.substring(start, end));
      }
      case 'substr': {
        const len: number = s.length;
        let start: number = args.length > 0 ? Math.trunc(toNumber(args[0])) : 0;
        if (start < 0) {
          start = Math.max(len + start, 0);
        }
        let count: number = args.length > 1 ? Math.trunc(toNumber(args[1])) : len - start;
        if (!Number.isFinite(count) || count < 0) {
          count = 0;
        }
        return JsValue.ofStr(s.substring(start, Math.min(start + count, len)));
      }
      case 'split': {
        if (args.length === 0 || args[0].isUndefined()) {
          return JsValue.ofArray([JsValue.ofStr(s)]);
        }
        const limit: number = args.length > 1 ? Math.trunc(toNumber(args[1])) : -1;
        const sep: JsValue = args[0];
        let parts: string[] = [];
        if (sep.type === JsType.REGEX) {
          const re: RegExp = this.makeRegex(sep.regexSource, sep.regexFlags, false);
          parts = s.split(re);
        } else {
          const sepStr: string = toJsString(sep);
          parts = sepStr.length === 0 ? splitIntoChars(s) : s.split(sepStr);
        }
        if (limit >= 0 && parts.length > limit) {
          parts = parts.slice(0, limit);
        }
        const out: JsValue[] = [];
        for (let i = 0; i < parts.length; i++) {
          out.push(JsValue.ofStr(parts[i]));
        }
        return JsValue.ofArray(out);
      }
      case 'replace': {
        if (args.length < 2) {
          return JsValue.ofStr(s);
        }
        const pattern: JsValue = args[0];
        const replacement: JsValue = args[1];
        return JsValue.ofStr(this.replaceCore(s, pattern, replacement, false, invoke));
      }
      case 'replaceAll': {
        if (args.length < 2) {
          return JsValue.ofStr(s);
        }
        return JsValue.ofStr(this.replaceCore(s, args[0], args[1], true, invoke));
      }
      case 'trim':
        return JsValue.ofStr(s.trim());
      case 'trimStart':
        return JsValue.ofStr(s.replace(/^\s+/, ''));
      case 'trimEnd':
        return JsValue.ofStr(s.replace(/\s+$/, ''));
      case 'toUpperCase':
      case 'toLocaleUpperCase':
        return JsValue.ofStr(s.toUpperCase());
      case 'toLowerCase':
      case 'toLocaleLowerCase':
        return JsValue.ofStr(s.toLowerCase());
      case 'repeat': {
        const n: number = args.length > 0 ? Math.trunc(toNumber(args[0])) : 0;
        if (!Number.isFinite(n) || n <= 0) {
          return JsValue.ofStr('');
        }
        return JsValue.ofStr(s.repeat(Math.min(n, 10000)));
      }
      case 'padStart': {
        const target: number = args.length > 0 ? Math.trunc(toNumber(args[0])) : 0;
        const pad: string = args.length > 1 ? toJsString(args[1]) : ' ';
        return JsValue.ofStr(padTo(s, target, pad, true));
      }
      case 'padEnd': {
        const target: number = args.length > 0 ? Math.trunc(toNumber(args[0])) : 0;
        const pad: string = args.length > 1 ? toJsString(args[1]) : ' ';
        return JsValue.ofStr(padTo(s, target, pad, false));
      }
      case 'match': {
        if (args.length === 0) {
          return JsValue.ofArray([]);
        }
        return this.matchCore(s, args[0]);
      }
      case 'matchAll': {
        if (args.length === 0) {
          return JsValue.ofArray([]);
        }
        return this.matchAllCore(s, args[0]);
      }
      case 'search': {
        if (args.length === 0) {
          return JsValue.ofNum(-1);
        }
        const pattern: JsValue = args[0];
        if (pattern.type === JsType.REGEX) {
          const re: RegExp = this.makeRegex(pattern.regexSource, pattern.regexFlags, false);
          return JsValue.ofNum(s.search(re));
        }
        return JsValue.ofNum(s.indexOf(toJsString(pattern)));
      }
      case 'concat': {
        let out: string = s;
        for (let i = 0; i < args.length; i++) {
          out += toJsString(args[i]);
        }
        return JsValue.ofStr(out);
      }
      case 'toString':
      case 'valueOf':
        return JsValue.ofStr(s);
      case 'at': {
        const i: number = args.length > 0 ? Math.trunc(toNumber(args[0])) : 0;
        const idx: number = i < 0 ? s.length + i : i;
        return JsValue.ofStr(idx >= 0 && idx < s.length ? s.charAt(idx) : '');
      }
      case 'localeCompare': {
        const other: string = args.length > 0 ? toJsString(args[0]) : '';
        return JsValue.ofNum(s < other ? -1 : (s > other ? 1 : 0));
      }
      default:
        return JsValue.undefined();
    }
  }

  /** replace / replaceAll 的实现（含 $1..$9、$&、函数回调） */
  private replaceCore(s: string, pattern: JsValue, replacement: JsValue, all: boolean,
    invoke: JsCallbackInvoker): string {
    const useRegex: boolean = pattern.type === JsType.REGEX;
    let flags: string = useRegex ? pattern.regexFlags : '';
    if (all && !useRegex) {
      // 字符串模式下 replaceAll 替换所有；用 split/join 避免正则转义问题
      const needle: string = toJsString(pattern);
      if (needle.length === 0) {
        return s;
      }
      if (replacement.type === JsType.FUNCTION) {
        let out: string = '';
        let from: number = 0;
        while (true) {
          const at: number = s.indexOf(needle, from);
          if (at < 0) {
            out += s.substring(from);
            break;
          }
          out += s.substring(from, at);
          const callArgs: JsValue[] = [JsValue.ofStr(needle), JsValue.ofNum(at), JsValue.ofStr(s)];
          out += toJsString(invoke(replacement, callArgs));
          from = at + needle.length;
        }
        return out;
      }
      return s.split(needle).join(toJsString(replacement));
    }
    if (!useRegex) {
      // replace 字符串模式：只替换第一个
      const needle: string = toJsString(pattern);
      const at: number = s.indexOf(needle);
      if (at < 0) {
        return s;
      }
      if (replacement.type === JsType.FUNCTION) {
        const callArgs: JsValue[] = [JsValue.ofStr(needle), JsValue.ofNum(at), JsValue.ofStr(s)];
        const value: string = toJsString(invoke(replacement, callArgs));
        return s.substring(0, at) + value + s.substring(at + needle.length);
      }
      return s.substring(0, at) + toJsString(replacement) + s.substring(at + needle.length);
    }
    // 正则模式
    const global: boolean = all || flags.indexOf('g') >= 0;
    const re: RegExp = this.makeRegex(pattern.regexSource, flags, global);
    if (replacement.type === JsType.FUNCTION) {
      return s.replace(re, (...matchArgs: ESObject[]): string => {
        const callArgs: JsValue[] = [];
        for (let i = 0; i < matchArgs.length; i++) {
          const a: ESObject = matchArgs[i];
          if (a === null || a === undefined) {
            callArgs.push(JsValue.undefined());
          } else if (typeof a === 'number') {
            callArgs.push(JsValue.ofNum(a as number));
          } else if (typeof a === 'string') {
            callArgs.push(JsValue.ofStr(a as string));
          } else {
            // 命名捕获组：回调最后多一个 groups 对象（ES2018）。
            // 原来这里直接 `${a}` 字符串化 → 「Cannot convert object to primitive value」，
            // 带命名组的 replace 回调整条规则直接炸。这里转成 JS 对象传进去。
            const rec: Record<string, ESObject> = a as Record<string, ESObject>;
            const m: Map<string, JsValue> = new Map<string, JsValue>();
            const keys: string[] = Object.keys(rec);
            for (let k = 0; k < keys.length; k++) {
              const v: ESObject = rec[keys[k]];
              m.set(keys[k], v === undefined || v === null
                ? JsValue.undefined() : JsValue.ofStr(`${v}`));
            }
            callArgs.push(JsValue.ofObject(m));
          }
        }
        return toJsString(invoke(replacement, callArgs));
      });
    }
    const repl: string = toJsString(replacement);
    // $& 在 ArkTS 的 replace 里可用；$1..$9 也可用，直接交给运行时
    return s.replace(re, repl);
  }

  /** match：返回数组（含捕获组）或 null */
  private matchCore(s: string, pattern: JsValue): JsValue {
    if (pattern.type === JsType.REGEX) {
      const global: boolean = pattern.regexFlags.indexOf('g') >= 0;
      if (global) {
        const re: RegExp = this.makeRegex(pattern.regexSource, pattern.regexFlags, true);
        const all: RegExpMatchArray | null = s.match(re);
        if (all === null) {
          return JsValue.null();
        }
        const out: JsValue[] = [];
        for (let i = 0; i < all.length; i++) {
          out.push(JsValue.ofStr(all[i]));
        }
        return JsValue.ofArray(out);
      }
      const re: RegExp = this.makeRegex(pattern.regexSource, pattern.regexFlags, false);
      const m: RegExpMatchArray | null = s.match(re);
      if (m === null) {
        return JsValue.null();
      }
      return this.matchArrayToValue(m);
    }
    // 字符串模式：等价于 new RegExp(转义).exec
    const needle: string = toJsString(pattern);
    const at: number = s.indexOf(needle);
    if (at < 0) {
      return JsValue.null();
    }
    return JsValue.ofArray([JsValue.ofStr(needle)]);
  }

  private matchAllCore(s: string, pattern: JsValue): JsValue {
    if (pattern.type !== JsType.REGEX) {
      const needle: string = toJsString(pattern);
      const out: JsValue[] = [];
      let from: number = 0;
      while (true) {
        const at: number = s.indexOf(needle, from);
        if (at < 0) {
          break;
        }
        out.push(JsValue.ofArray([JsValue.ofStr(needle)]));
        from = at + Math.max(1, needle.length);
      }
      return JsValue.ofArray(out);
    }
    const re: RegExp = this.makeRegex(pattern.regexSource, pattern.regexFlags, true);
    const out: JsValue[] = [];
    let m: RegExpExecArray | null = re.exec(s);
    let guard: number = 0;
    while (m !== null && guard < 10000) {
      out.push(this.matchArrayToValue(m));
      if (m[0].length === 0) {
        re.lastIndex += 1; // 防死循环
      }
      m = re.exec(s);
      guard += 1;
    }
    return JsValue.ofArray(out);
  }

  private matchArrayToValue(m: RegExpMatchArray | RegExpExecArray): JsValue {
    const out: JsValue[] = [];
    for (let i = 0; i < m.length; i++) {
      const g: string | undefined = m[i];
      out.push(g === undefined ? JsValue.undefined() : JsValue.ofStr(g));
    }
    // match 数组还带 index / input / groups
    const value: JsValue = JsValue.ofArray(out);
    value.obj = new Map<string, JsValue>();
    const index: number | undefined = m.index;
    value.obj.set('index', JsValue.ofNum(index === undefined ? -1 : index));
    value.obj.set('input', JsValue.ofStr(m.input === undefined ? '' : m.input));
    return value;
  }

  private makeRegex(source: string, flags: string, forceGlobal: boolean): RegExp {
    let f: string = flags.replace(/g/g, '');
    if (forceGlobal) {
      f += 'g';
    }
    // P1-2: 高危正则返回永不匹配的正则，4 个调用方签名不用改
    const compiled: RegExp | null = safeCompile(source, f);
    return compiled !== null ? compiled : /(?!)/;
  }

  /* ───────────────── 数组 ───────────────── */

  private callArray(receiver: JsValue, method: string, args: JsValue[],
    invoke: JsCallbackInvoker): JsValue {
    const items: JsValue[] = receiver.arr;
    switch (method) {
      // Java ArrayList 风格：`list.size()`。书源把 result 当 List 用时直接调方法，
      // 本解释器只有 `.length` 属性，会报「不支持的方法调用：array.size()」。
      case 'size':
        return JsValue.ofNum(items.length);
      // Java ArrayList.get(i)：越界返回 undefined（不抛错，书源普遍不判界）
      case 'get': {
        const idx: number = args.length > 0 ? Math.trunc(toNumber(args[0])) : 0;
        if (!Number.isFinite(idx) || idx < 0 || idx >= items.length) {
          return JsValue.undefined();
        }
        return items[idx];
      }
      case 'isEmpty':
        return JsValue.ofBool(items.length === 0);
      // Kotlin `List.toArray()` / `toTypedArray()`：返回自身内容的新数组（浅拷贝）
      case 'toArray':
        return JsValue.ofArray(items.slice());
      case 'join': {
        const sep: string = args.length > 0 && !args[0].isUndefined() ? toJsString(args[0]) : ',';
        return JsValue.ofStr(arrayJoin(items, sep));
      }
      case 'toString':
        return JsValue.ofStr(arrayJoin(items, ','));
      case 'slice': {
        const len: number = items.length;
        const start: number = normalizeIndex(args.length > 0 ? toNumber(args[0]) : 0, len);
        const end: number = args.length > 1 ? normalizeIndex(toNumber(args[1]), len) : len;
        return JsValue.ofArray(end <= start ? [] : items.slice(start, end));
      }
      case 'splice': {
        const len: number = items.length;
        const start: number = normalizeIndex(args.length > 0 ? toNumber(args[0]) : 0, len);
        let delCount: number = len - start;
        if (args.length > 1) {
          const raw: number = toNumber(args[1]);
          delCount = Number.isFinite(raw)
            ? Math.min(Math.max(Math.trunc(raw), 0), len - start) : 0;
        }
        const removed: JsValue[] = items.splice(start, delCount);
        if (args.length > 2) {
          const insert: JsValue[] = args.slice(2);
          const next: JsValue[] = items.slice(0, start).concat(insert, items.slice(start));
          items.length = 0;
          for (let i = 0; i < next.length; i++) {
            items.push(next[i]);
          }
        }
        return JsValue.ofArray(removed);
      }
      case 'concat': {
        const out: JsValue[] = items.slice();
        for (let i = 0; i < args.length; i++) {
          const a: JsValue = args[i];
          if (a.type === JsType.ARRAY) {
            for (let j = 0; j < a.arr.length; j++) {
              out.push(a.arr[j]);
            }
          } else {
            out.push(a);
          }
        }
        return JsValue.ofArray(out);
      }
      case 'map': {
        if (args.length === 0) {
          return JsValue.ofArray([]);
        }
        const fn: JsValue = args[0];
        const out: JsValue[] = [];
        for (let i = 0; i < items.length; i++) {
          out.push(invoke(fn, [items[i], JsValue.ofNum(i), receiver]));
        }
        return JsValue.ofArray(out);
      }
      case 'filter': {
        if (args.length === 0) {
          return JsValue.ofArray([]);
        }
        const fn: JsValue = args[0];
        const out: JsValue[] = [];
        for (let i = 0; i < items.length; i++) {
          if (isTruthy(invoke(fn, [items[i], JsValue.ofNum(i), receiver]))) {
            out.push(items[i]);
          }
        }
        return JsValue.ofArray(out);
      }
      case 'forEach': {
        if (args.length === 0) {
          return JsValue.undefined();
        }
        const fn: JsValue = args[0];
        for (let i = 0; i < items.length; i++) {
          invoke(fn, [items[i], JsValue.ofNum(i), receiver]);
        }
        return JsValue.undefined();
      }
      case 'reduce':
      case 'reduceRight': {
        if (args.length === 0) {
          return JsValue.undefined();
        }
        const fn: JsValue = args[0];
        const reverse: boolean = method === 'reduceRight';
        const order: number[] = [];
        for (let i = 0; i < items.length; i++) {
          order.push(reverse ? items.length - 1 - i : i);
        }
        let acc: JsValue;
        let startAt: number = 0;
        if (args.length > 1) {
          acc = args[1];
        } else {
          if (order.length === 0) {
            return JsValue.undefined();
          }
          acc = items[order[0]];
          startAt = 1;
        }
        for (let k = startAt; k < order.length; k++) {
          const idx: number = order[k];
          acc = invoke(fn, [acc, items[idx], JsValue.ofNum(idx), receiver]);
        }
        return acc;
      }
      case 'indexOf': {
        if (args.length === 0) {
          return JsValue.ofNum(-1);
        }
        for (let i = 0; i < items.length; i++) {
          if (jsEquals(items[i], args[0], true)) {
            return JsValue.ofNum(i);
          }
        }
        return JsValue.ofNum(-1);
      }
      case 'lastIndexOf': {
        if (args.length === 0) {
          return JsValue.ofNum(-1);
        }
        for (let i = items.length - 1; i >= 0; i--) {
          if (jsEquals(items[i], args[0], true)) {
            return JsValue.ofNum(i);
          }
        }
        return JsValue.ofNum(-1);
      }
      case 'includes': {
        if (args.length === 0) {
          return JsValue.ofBool(false);
        }
        for (let i = 0; i < items.length; i++) {
          if (jsEquals(items[i], args[0], true)) {
            return JsValue.ofBool(true);
          }
        }
        return JsValue.ofBool(false);
      }
      case 'find': {
        if (args.length === 0) {
          return JsValue.undefined();
        }
        const fn: JsValue = args[0];
        for (let i = 0; i < items.length; i++) {
          if (isTruthy(invoke(fn, [items[i], JsValue.ofNum(i), receiver]))) {
            return items[i];
          }
        }
        return JsValue.undefined();
      }
      case 'findIndex': {
        if (args.length === 0) {
          return JsValue.ofNum(-1);
        }
        const fn: JsValue = args[0];
        for (let i = 0; i < items.length; i++) {
          if (isTruthy(invoke(fn, [items[i], JsValue.ofNum(i), receiver]))) {
            return JsValue.ofNum(i);
          }
        }
        return JsValue.ofNum(-1);
      }
      case 'some': {
        if (args.length === 0) {
          return JsValue.ofBool(false);
        }
        const fn: JsValue = args[0];
        for (let i = 0; i < items.length; i++) {
          if (isTruthy(invoke(fn, [items[i], JsValue.ofNum(i), receiver]))) {
            return JsValue.ofBool(true);
          }
        }
        return JsValue.ofBool(false);
      }
      case 'every': {
        if (args.length === 0) {
          return JsValue.ofBool(true);
        }
        const fn: JsValue = args[0];
        for (let i = 0; i < items.length; i++) {
          if (!isTruthy(invoke(fn, [items[i], JsValue.ofNum(i), receiver]))) {
            return JsValue.ofBool(false);
          }
        }
        return JsValue.ofBool(true);
      }
      case 'push': {
        for (let i = 0; i < args.length; i++) {
          items.push(args[i]);
        }
        return JsValue.ofNum(items.length);
      }
      case 'pop': {
        const v: JsValue | undefined = items.pop();
        return v === undefined ? JsValue.undefined() : v;
      }
      case 'shift': {
        const v: JsValue | undefined = items.shift();
        return v === undefined ? JsValue.undefined() : v;
      }
      case 'unshift': {
        for (let i = args.length - 1; i >= 0; i--) {
          items.unshift(args[i]);
        }
        return JsValue.ofNum(items.length);
      }
      case 'sort': {
        // 无参：按字符串排序（JS 语义）；有参：用户比较函数
        if (args.length === 0 || args[0].isUndefined()) {
          items.sort((a: JsValue, b: JsValue): number => {
            const sa: string = toJsString(a);
            const sb: string = toJsString(b);
            return sa < sb ? -1 : (sa > sb ? 1 : 0);
          });
          return receiver;
        }
        const cmp: JsValue = args[0];
        items.sort((a: JsValue, b: JsValue): number => {
          const r: number = toNumber(invoke(cmp, [a, b]));
          return Number.isNaN(r) ? 0 : r;
        });
        return receiver;
      }
      case 'reverse': {
        items.reverse();
        return receiver;
      }
      case 'flat': {
        const depth: number = args.length > 0 ? Math.trunc(toNumber(args[0])) : 1;
        return JsValue.ofArray(flatten(items, depth <= 0 ? 0 : depth));
      }
      case 'flatMap': {
        if (args.length === 0 || args[0].type !== JsType.FUNCTION) {
          throw new JsEvalError('Array.prototype.flatMap 需要函数参数');
        }
        const out: JsValue[] = [];
        for (let i = 0; i < receiver.arr.length; i++) {
          const r: JsValue = invoke(args[0], [receiver.arr[i], JsValue.ofNum(i), receiver]);
          // flatMap = map 之后展开一层
          if (r.type === JsType.ARRAY) {
            for (const item of r.arr) {
              out.push(item);
            }
          } else {
            out.push(r);
          }
        }
        return JsValue.ofArray(out);
      }
      case 'fill': {
        if (args.length === 0) {
          return receiver;
        }
        const value: JsValue = args[0];
        const start: number = args.length > 1 ? Math.trunc(toNumber(args[1])) : 0;
        const end: number = args.length > 2 ? Math.trunc(toNumber(args[2])) : items.length;
        for (let i = Math.max(0, start); i < Math.min(items.length, end); i++) {
          items[i] = value;
        }
        return receiver;
      }
      case 'at': {
        const i: number = args.length > 0 ? Math.trunc(toNumber(args[0])) : 0;
        const idx: number = i < 0 ? items.length + i : i;
        return idx >= 0 && idx < items.length ? items[idx] : JsValue.undefined();
      }
      case 'keys': {
        const out: JsValue[] = [];
        for (let i = 0; i < items.length; i++) {
          out.push(JsValue.ofNum(i));
        }
        return JsValue.ofArray(out);
      }
      case 'values':
        return JsValue.ofArray(items.slice());
      case 'entries': {
        const out: JsValue[] = [];
        for (let i = 0; i < items.length; i++) {
          out.push(JsValue.ofArray([JsValue.ofNum(i), items[i]]));
        }
        return JsValue.ofArray(out);
      }
      default:
        return JsValue.undefined();
    }
  }

  /* ───────────────── Set / Map ───────────────── */

  /**
   * Set / Map 的方法。
   *
   * 用带 `__kind` 的普通对象承载（不新增 JsType），`size` 作为普通属性随改随更，
   * 所以 `s.size` 直接能读，不需要在成员访问里特判。
   *
   * 刻意没做的：`bind`、迭代器协议（`for (const x of set)` 需要 for-of 支持迭代器，
   * 本解释器的 for-of 只处理数组）。

   * @returns 已处理返回结果；不是集合方法返回 null（交回调用方按普通对象处理）
   */
  private callCollection(receiver: JsValue, kind: string, method: string, args: JsValue[]): JsValue | null {
    const itemsSlot: JsValue | undefined = receiver.obj.get('__items');
    const keysSlot: JsValue | undefined = receiver.obj.get('__keys');
    const valsSlot: JsValue | undefined = receiver.obj.get('__vals');
    if (kind === 'set') {
      if (itemsSlot === undefined || itemsSlot.type !== JsType.ARRAY) {
        return null;
      }
      const items: JsValue[] = itemsSlot.arr;
      if (method === 'add') {
        const v: JsValue = args.length > 0 ? args[0] : JsValue.undefined();
        let exists: boolean = false;
        for (let i = 0; i < items.length; i++) {
          if (jsEquals(items[i], v, false)) {
            exists = true;
            break;
          }
        }
        if (!exists) {
          items.push(v);
          receiver.obj.set('size', JsValue.ofNum(items.length));
        }
        return receiver;
      }
      if (method === 'has') {
        const v: JsValue = args.length > 0 ? args[0] : JsValue.undefined();
        for (let i = 0; i < items.length; i++) {
          if (jsEquals(items[i], v, false)) {
            return JsValue.ofBool(true);
          }
        }
        return JsValue.ofBool(false);
      }
      if (method === 'delete') {
        const v: JsValue = args.length > 0 ? args[0] : JsValue.undefined();
        for (let i = 0; i < items.length; i++) {
          if (jsEquals(items[i], v, false)) {
            items.splice(i, 1);
            receiver.obj.set('size', JsValue.ofNum(items.length));
            return JsValue.ofBool(true);
          }
        }
        return JsValue.ofBool(false);
      }
      if (method === 'clear') {
        items.length = 0;
        receiver.obj.set('size', JsValue.ofNum(0));
        return JsValue.undefined();
      }
      if (method === 'values' || method === 'keys') {
        return JsValue.ofArray(items.slice(0));
      }
      if (method === 'entries') {
        const out: JsValue[] = [];
        for (let i = 0; i < items.length; i++) {
          out.push(JsValue.ofArray([items[i], items[i]]));
        }
        return JsValue.ofArray(out);
      }
      return null;
    }
    if (kind === 'map') {
      if (keysSlot === undefined || keysSlot.type !== JsType.ARRAY
        || valsSlot === undefined || valsSlot.type !== JsType.ARRAY) {
        return null;
      }
      const keys: JsValue[] = keysSlot.arr;
      const vals: JsValue[] = valsSlot.arr;
      const indexOfKey = (v: JsValue): number => {
        for (let i = 0; i < keys.length; i++) {
          if (jsEquals(keys[i], v, false)) {
            return i;
          }
        }
        return -1;
      };
      if (method === 'set') {
        const k: JsValue = args.length > 0 ? args[0] : JsValue.undefined();
        const v: JsValue = args.length > 1 ? args[1] : JsValue.undefined();
        const idx: number = indexOfKey(k);
        if (idx >= 0) {
          vals[idx] = v;
        } else {
          keys.push(k);
          vals.push(v);
          receiver.obj.set('size', JsValue.ofNum(keys.length));
        }
        return receiver;
      }
      if (method === 'get') {
        const idx: number = indexOfKey(args.length > 0 ? args[0] : JsValue.undefined());
        return idx >= 0 ? vals[idx] : JsValue.undefined();
      }
      if (method === 'has') {
        return JsValue.ofBool(indexOfKey(args.length > 0 ? args[0] : JsValue.undefined()) >= 0);
      }
      if (method === 'delete') {
        const idx: number = indexOfKey(args.length > 0 ? args[0] : JsValue.undefined());
        if (idx < 0) {
          return JsValue.ofBool(false);
        }
        keys.splice(idx, 1);
        vals.splice(idx, 1);
        receiver.obj.set('size', JsValue.ofNum(keys.length));
        return JsValue.ofBool(true);
      }
      if (method === 'clear') {
        keys.length = 0;
        vals.length = 0;
        receiver.obj.set('size', JsValue.ofNum(0));
        return JsValue.undefined();
      }
      if (method === 'keys') {
        return JsValue.ofArray(keys.slice(0));
      }
      if (method === 'values') {
        return JsValue.ofArray(vals.slice(0));
      }
      if (method === 'entries') {
        const out: JsValue[] = [];
        for (let i = 0; i < keys.length; i++) {
          out.push(JsValue.ofArray([keys[i], vals[i]]));
        }
        return JsValue.ofArray(out);
      }
      return null;
    }
    return null;
  }

  /* ───────────────── Date ───────────────── */

  /**
   * Date 实例方法。书源里常见 `new Date().getTime()`、`new Date(ts).getFullYear()`。
   *
   * 注意时区：这里用设备本地时区（与 JS 默认一致）；上游书源的 `java.timeFormat`
   * 走的是同一套本地时区语义，所以两边对同一时间戳显示一致。
   */
  private callDate(ms: number, method: string): JsValue | null {
    const d: Date = new Date(ms);
    if (Number.isNaN(d.getTime())) {
      return method === 'getTime' ? JsValue.ofNum(NaN) : null;
    }
    if (method === 'getTime' || method === 'valueOf') {
      return JsValue.ofNum(ms);
    }
    if (method === 'getFullYear') {
      return JsValue.ofNum(d.getFullYear());
    }
    if (method === 'getMonth') {
      return JsValue.ofNum(d.getMonth());
    }
    if (method === 'getDate') {
      return JsValue.ofNum(d.getDate());
    }
    if (method === 'getDay') {
      return JsValue.ofNum(d.getDay());
    }
    if (method === 'getHours') {
      return JsValue.ofNum(d.getHours());
    }
    if (method === 'getMinutes') {
      return JsValue.ofNum(d.getMinutes());
    }
    if (method === 'getSeconds') {
      return JsValue.ofNum(d.getSeconds());
    }
    if (method === 'getMilliseconds') {
      return JsValue.ofNum(d.getMilliseconds());
    }
    if (method === 'getUTCFullYear') {
      return JsValue.ofNum(d.getUTCFullYear());
    }
    if (method === 'getUTCMonth') {
      return JsValue.ofNum(d.getUTCMonth());
    }
    if (method === 'getUTCDate') {
      return JsValue.ofNum(d.getUTCDate());
    }
    if (method === 'getUTCDay') {
      return JsValue.ofNum(d.getUTCDay());
    }
    if (method === 'getUTCHours') {
      return JsValue.ofNum(d.getUTCHours());
    }
    if (method === 'getUTCMinutes') {
      return JsValue.ofNum(d.getUTCMinutes());
    }
    if (method === 'getUTCSeconds') {
      return JsValue.ofNum(d.getUTCSeconds());
    }
    if (method === 'getUTCMilliseconds') {
      return JsValue.ofNum(d.getUTCMilliseconds());
    }
    if (method === 'toUTCString' || method === 'toGMTString') {
      try {
        return JsValue.ofStr(d.toUTCString());
      } catch (e) {
        return JsValue.ofStr('');
      }
    }
    if (method === 'toLocaleString' || method === 'toLocaleDateString'
      || method === 'toLocaleTimeString') {
      try {
        if (method === 'toLocaleDateString') {
          return JsValue.ofStr(d.toLocaleDateString());
        }
        if (method === 'toLocaleTimeString') {
          return JsValue.ofStr(d.toLocaleTimeString());
        }
        return JsValue.ofStr(d.toLocaleString());
      } catch (e) {
        return JsValue.ofStr(method === 'toLocaleTimeString' ? d.toTimeString()
          : method === 'toLocaleDateString' ? d.toDateString() : d.toString());
      }
    }
    if (method === 'toISOString' || method === 'toJSON') {
      try {
        return JsValue.ofStr(d.toISOString());
      } catch (e) {
        return JsValue.ofStr('');
      }
    }
    return null;
  }

  /* ───────────────── 数字 ───────────────── */

  /**
   * 数字方法。书源里最常用的是 `toFixed`（字数/评分格式化）与 `toString(radix)`。
   * 实现直接用 JS 原生能力（这段代码本身跑在 ArkTS/Node 的 JS 引擎里），
   * 所以舍入规则与真实 JS 完全一致，不需要自己写半进位。
   */
  private callNumber(value: number, method: string, args: JsValue[]): JsValue {
    if (method === 'toFixed') {
      const digits: number = args.length > 0 ? Math.trunc(toNumber(args[0])) : 0;
      return JsValue.ofStr(value.toFixed(Math.max(0, Math.min(20, digits))));
    }
    if (method === 'toPrecision') {
      if (args.length === 0) {
        return JsValue.ofStr(`${value}`);
      }
      const p: number = Math.max(1, Math.min(21, Math.trunc(toNumber(args[0]))));
      return JsValue.ofStr(value.toPrecision(p));
    }
    if (method === 'toExponential') {
      const digits: number = args.length > 0 ? Math.trunc(toNumber(args[0])) : 0;
      return JsValue.ofStr(value.toExponential(Math.max(0, Math.min(20, digits))));
    }
    if (method === 'toString') {
      const radix: number = args.length > 0 ? Math.trunc(toNumber(args[0])) : 10;
      if (!Number.isNaN(radix) && radix >= 2 && radix <= 36) {
        return JsValue.ofStr(value.toString(radix));
      }
      return JsValue.ofStr(`${value}`);
    }
    if (method === 'toLocaleString') {
      return JsValue.ofStr(`${value}`);
    }
    return JsValue.ofNum(value);
  }

  /* ───────────────── 函数 ───────────────── */

  /**
   * 函数方法：`call` / `apply` / `bind`。
   *
   * 书源里的典型用法是 `Math.max.apply(null, [1,2,3])`、`fn.call(this, x)`、
   * `fn.bind(this, x)`。thisArg 现在会真正传进 callClosure 的 `this` 作用域，
   * 让对象字面量里的 `function(){ return this.x }` 与压缩 jsLib 的 this 依赖生效。
   */
  private callFunction(fn: JsValue, method: string, args: JsValue[], invoke: JsCallbackInvoker): JsValue {
    const thisArg: JsValue = args.length > 0 ? args[0] : JsValue.undefined();
    if (method === 'call') {
      const callArgs: JsValue[] = args.length > 1 ? args.slice(1) : [];
      return invoke(fn, callArgs, thisArg);
    }
    if (method === 'apply') {
      const callArgs: JsValue[] = [];
      if (args.length > 1 && args[1].type === JsType.ARRAY) {
        for (let i = 0; i < args[1].arr.length; i++) {
          callArgs.push(args[1].arr[i]);
        }
      } else if (args.length > 1 && args[1].type === JsType.OBJECT) {
        // 类数组 apply(null, {length: n, 0: ...})
        const lenVal: JsValue | undefined = args[1].obj.get('length');
        if (lenVal !== undefined && lenVal.type === JsType.NUMBER) {
          const len: number = Math.min(Math.max(Math.trunc(lenVal.num), 0), 10000);
          for (let i = 0; i < len; i++) {
            const item: JsValue | undefined = args[1].obj.get(String(i));
            callArgs.push(item === undefined ? JsValue.undefined() : item);
          }
        }
      }
      return invoke(fn, callArgs, thisArg);
    }
    if (method === 'bind') {
      const bound: JsValue = new JsValue();
      bound.type = JsType.FUNCTION;
      bound.boundFn = fn;
      bound.boundThis = thisArg;
      bound.boundArgs = args.length > 1 ? args.slice(1) : [];
      return bound;
    }
    return JsValue.undefined();
  }

  /* ───────────────── 对象 ───────────────── */

  private callObject(receiver: JsValue, method: string, args: JsValue[]): JsValue {
    // Set / Map：__kind 标识类型
    const kindSlot: JsValue | undefined = receiver.obj.get('__kind');
    if (kindSlot !== undefined && kindSlot.type === JsType.STRING) {
      const handled: JsValue | null = this.callCollection(receiver, kindSlot.str, method, args);
      if (handled !== null) {
        return handled;
      }
    }
    // Date 实例：本解释器的 Date 是普通对象，时间戳放在 __ms
    const msSlot: JsValue | undefined = receiver.obj.get('__ms');
    if (msSlot !== undefined && msSlot.type === JsType.NUMBER) {
      const out: JsValue | null = this.callDate(msSlot.num, method);
      if (out !== null) {
        return out;
      }
    }
    // Java Map/Set 风格：`map.size()`。new Set()/new Map() 把 size 做成了**属性**，
    // 书源里 `s.size` 与 `s.size()` 两种写法都有，这里都要给结果。
    if (method === 'size') {
      const prop: JsValue | undefined = receiver.obj.get('size');
      if (prop !== undefined && prop.type === JsType.NUMBER) {
        return prop;
      }
      // 普通对象退化成 Java Map 语义：键个数（跳过 __ 开头的内部槽）
      let n: number = 0;
      receiver.obj.forEach((v: JsValue, k: string): void => {
        if (!k.startsWith('__')) {
          n += 1;
        }
      });
      return JsValue.ofNum(n);
    }
    if (method === 'hasOwnProperty') {
      const key: string = args.length > 0 ? toJsString(args[0]) : '';
      return JsValue.ofBool(receiver.obj.has(key));
    }
    if (method === 'toString') {
      return JsValue.ofStr('[object Object]');
    }
    if (method === 'valueOf') {
      return receiver;
    }
    return JsValue.ofBool(false);
  }
}

/** 负下标按 JS slice 语义处理 */
function normalizeIndex(index: number, len: number): number {
  if (!Number.isFinite(index)) {
    return 0;
  }
  const i: number = Math.trunc(index);
  if (i < 0) {
    return Math.max(len + i, 0);
  }
  return Math.min(i, len);
}

/** substring 用：裁剪到 [0, len] */
function clampIndex(index: number, len: number): number {
  if (!Number.isFinite(index)) {
    return 0;
  }
  return Math.min(Math.max(Math.trunc(index), 0), len);
}

function splitIntoChars(s: string): string[] {
  const out: string[] = [];
  for (let i = 0; i < s.length; i++) {
    out.push(s.charAt(i));
  }
  return out;
}

function padTo(s: string, target: number, pad: string, atStart: boolean): string {
  if (!Number.isFinite(target) || pad.length === 0 || s.length >= target) {
    return s;
  }
  let fill: string = '';
  while (fill.length < target - s.length) {
    fill += pad;
  }
  fill = fill.substring(0, target - s.length);
  return atStart ? fill + s : s + fill;
}

function flatten(items: JsValue[], depth: number): JsValue[] {
  const out: JsValue[] = [];
  for (let i = 0; i < items.length; i++) {
    const v: JsValue = items[i];
    if (v.type === JsType.ARRAY && depth > 0) {
      const inner: JsValue[] = flatten(v.arr, depth - 1);
      for (let j = 0; j < inner.length; j++) {
        out.push(inner[j]);
      }
    } else {
      out.push(v);
    }
  }
  return out;
}
