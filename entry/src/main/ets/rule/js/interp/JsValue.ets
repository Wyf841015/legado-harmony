/**
 * @js 解释器 · 值模型与类型转换。
 *
 * ArkTS 严格模式不允许 `any`/动态属性，所以这里用**一个显式包装类** JsValue 表示所有
 * JS 值，转换规则严格照 ECMAScript（书源作者写 `'1'+1 === '11'`、`[] == false` 这类
 * 都要得到正确结果，否则规则会静默算错）。
 *
 * 三条容易被忽略的真相：
 *   ① 加法是唯一「看类型」的算术运算符：任一侧是字符串 → 字符串拼接
 *      （`1 + '2' = '12'`，但 `1 - '2' = -1`）
 *   ② `==` 会做类型转换而 `===` 不会；书源里两种都用
 *   ③ `null == undefined` 为 true，但 `null == 0` 为 false（很多实现写错这条）
 */

/** JS 值类型 */
export enum JsType {
  UNDEFINED = 0,
  NULL = 1,
  BOOLEAN = 2,
  NUMBER = 3,
  STRING = 4,
  ARRAY = 5,
  OBJECT = 6,
  FUNCTION = 7,
  REGEX = 8
}

/** 用户定义的函数（AST 函数节点 + 定义时的作用域，用于闭包） */
export class JsClosure {
  /** 函数 AST 节点（JsNodeType.FUNCTION / ARROW） */
  node: ESObject = null;
  /** 定义时的作用域（闭包捕获） */
  scope: ESObject = null;
  /** 函数名（具名函数/声明用） */
  name: string = '';
}

/**
 * JS 值。
 *
 * 不同 type 只用对应字段，其余保持默认 —— 简化实现但避免了 any。
 */
export class JsValue {
  type: JsType = JsType.UNDEFINED;
  bool: boolean = false;
  num: number = 0;
  str: string = '';
  arr: JsValue[] = [];
  obj: Map<string, JsValue> = new Map<string, JsValue>();
  /** 用户函数 */
  closure: JsClosure | null = null;
  /** 内置函数名（如 'parseInt' / 'String.trim' / 'Array.map'） */
  native: string = '';
  /** 正则（含 flags） */
  regex: RegExp | null = null;
  /** 正则原文与 flags（RegExp 对象无法反查，单独存） */
  regexSource: string = '';
  regexFlags: string = '';
  /** bind() 产生的绑定函数：原函数、绑定的 this 与预置参数 */
  boundFn: JsValue | null = null;
  boundThis: JsValue | null = null;
  boundArgs: JsValue[] = [];

  static undefined(): JsValue {
    return new JsValue();
  }

  static null(): JsValue {
    const v: JsValue = new JsValue();
    v.type = JsType.NULL;
    return v;
  }

  static ofBool(b: boolean): JsValue {
    const v: JsValue = new JsValue();
    v.type = JsType.BOOLEAN;
    v.bool = b;
    return v;
  }

  static ofNum(n: number): JsValue {
    const v: JsValue = new JsValue();
    v.type = JsType.NUMBER;
    v.num = n;
    return v;
  }

  static ofStr(s: string): JsValue {
    const v: JsValue = new JsValue();
    v.type = JsType.STRING;
    v.str = s === null || s === undefined ? '' : s;
    return v;
  }

  static ofArray(items: JsValue[]): JsValue {
    const v: JsValue = new JsValue();
    v.type = JsType.ARRAY;
    v.arr = items;
    return v;
  }

  static ofObject(map: Map<string, JsValue>): JsValue {
    const v: JsValue = new JsValue();
    v.type = JsType.OBJECT;
    v.obj = map;
    return v;
  }

  static ofNative(name: string): JsValue {
    const v: JsValue = new JsValue();
    v.type = JsType.FUNCTION;
    v.native = name;
    return v;
  }

  static ofClosure(closure: JsClosure): JsValue {
    const v: JsValue = new JsValue();
    v.type = JsType.FUNCTION;
    v.closure = closure;
    return v;
  }

  static ofRegex(source: string, flags: string): JsValue {
    const v: JsValue = new JsValue();
    v.type = JsType.REGEX;
    v.regexSource = source;
    v.regexFlags = flags;
    // 正则对象由 JsBuiltins 统一经 safeCompile 延迟编译；这里不预编译，
    // 避免书源里的高危正则绕过 SafeRegex。
    v.regex = null;
    return v;
  }

  isUndefined(): boolean {
    return this.type === JsType.UNDEFINED;
  }

  isNullish(): boolean {
    return this.type === JsType.UNDEFINED || this.type === JsType.NULL;
  }

  isPrimitive(): boolean {
    return this.type === JsType.UNDEFINED || this.type === JsType.NULL
      || this.type === JsType.BOOLEAN || this.type === JsType.NUMBER || this.type === JsType.STRING;
  }
}

/** JS 的 truthy 判定（照 ECMAScript：0/NaN/''/null/undefined 为假） */
export function isTruthy(v: JsValue): boolean {
  switch (v.type) {
    case JsType.UNDEFINED:
    case JsType.NULL:
      return false;
    case JsType.BOOLEAN:
      return v.bool;
    case JsType.NUMBER:
      return !(v.num === 0 || Number.isNaN(v.num));
    case JsType.STRING:
      return v.str.length > 0;
    default:
      return true; // 对象/数组/函数/正则恒为真（含空数组，这是 JS 的坑但必须照做）
  }
}

/**
 * Date 实例的毫秒时间戳；非 Date 返回 null。
 * 本解释器的 Date 是带 `__isDate` + `__ms` 的普通对象（见 JsInterp.newBuiltin 的 Date 分支）。
 * 用 `__isDate` 布尔标记而不是只认 `__ms`，避免把用户自己写的 `{__ms: 1}` 误当 Date。
 */
export function dateMsOf(v: JsValue): number | null {
  if (v.type !== JsType.OBJECT) {
    return null;
  }
  const flag: JsValue | undefined = v.obj.get('__isDate');
  const slot: JsValue | undefined = v.obj.get('__ms');
  if (flag === undefined || !flag.bool || slot === undefined || slot.type !== JsType.NUMBER) {
    return null;
  }
  return slot.num;
}

/** → number（`+'abc'` = NaN、`null` → 0、`undefined` → NaN） */
export function toNumber(v: JsValue): number {
  // Date 参与数值运算取毫秒时间戳：`Math.round(new Date())`、`+new Date()`、`new Date() - 0`
  const dms: number | null = dateMsOf(v);
  if (dms !== null) {
    return dms;
  }
  switch (v.type) {
    case JsType.NUMBER:
      return v.num;
    case JsType.BOOLEAN:
      return v.bool ? 1 : 0;
    case JsType.NULL:
      return 0;
    case JsType.UNDEFINED:
      return NaN;
    case JsType.STRING:
      return stringToNumber(v.str);
    case JsType.ARRAY: {
      // 单元素数组按元素转（`[5] * 2 = 10`）
      if (v.arr.length === 0) {
        return 0;
      }
      if (v.arr.length === 1) {
        return toNumber(v.arr[0]);
      }
      return NaN;
    }
    default:
      return NaN;
  }
}

/** 字符串 → 数字（严格照 Number() 的空白裁剪与十六进制规则） */
export function stringToNumber(raw: string): number {
  const s: string = raw.trim();
  if (s.length === 0) {
    return 0; // Number('') === 0
  }
  const lower: string = s.toLowerCase();
  if (lower === 'infinity' || lower === '+infinity') {
    return Infinity;
  }
  if (lower === '-infinity') {
    return -Infinity;
  }
  if (/^0x[0-9a-f]+$/.test(lower)) {
    return parseInt(s.substring(2), 16);
  }
  if (/^0b[01]+$/.test(lower)) {
    return parseInt(s.substring(2), 2);
  }
  if (/^0o[0-7]+$/.test(lower)) {
    return parseInt(s.substring(2), 8);
  }
  // 只接受完整数字串（'12abc' 必须是 NaN）
  if (!/^[+-]?(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?$/.test(s)) {
    return NaN;
  }
  return parseFloat(s);
}

/** → string（数字格式化要与 JS 一致：整数不带小数点、NaN/Infinity 有专门写法） */
export function toJsString(v: JsValue): string {
  // Date 转字符串走标准日期串，不能是 '[object Object]'（`String(new Date())` 书源会用）
  const dms: number | null = dateMsOf(v);
  if (dms !== null) {
    const d: Date = new Date(dms);
    return Number.isNaN(d.getTime()) ? 'Invalid Date' : d.toString();
  }
  switch (v.type) {
    case JsType.UNDEFINED:
      return 'undefined';
    case JsType.NULL:
      return 'null';
    case JsType.BOOLEAN:
      return v.bool ? 'true' : 'false';
    case JsType.NUMBER:
      return numberToJsString(v.num);
    case JsType.STRING:
      return v.str;
    case JsType.ARRAY:
      return arrayJoin(v.arr, ',');
    case JsType.REGEX:
      return `/${v.regexSource}/${v.regexFlags}`;
    case JsType.FUNCTION:
      return 'function () { [native code] }';
    case JsType.OBJECT:
      return '[object Object]';
    default:
      return '';
  }
}

/** 数字 → 字符串（与 JS 的 Number.prototype.toString 对齐） */
export function numberToJsString(n: number): string {
  if (Number.isNaN(n)) {
    return 'NaN';
  }
  if (n === Infinity) {
    return 'Infinity';
  }
  if (n === -Infinity) {
    return '-Infinity';
  }
  if (Number.isInteger(n)) {
    // 超过 1e21 的整数 JS 用指数记法
    if (Math.abs(n) >= 1e21) {
      return n.toExponential();
    }
    return `${n}`;
  }
  const s: string = `${n}`;
  return s;
}

/** 数组 → 字符串（含 undefined/null 变空串的 join 语义） */
export function arrayJoin(items: JsValue[], sep: string): string {
  const parts: string[] = [];
  for (let i = 0; i < items.length; i++) {
    const item: JsValue = items[i];
    if (item.isNullish()) {
      parts.push('');
    } else {
      parts.push(toJsString(item));
    }
  }
  return parts.join(sep);
}

/** 输出到规则结果时的字符串化：null/undefined 都当空串（书源拼接用） */
export function toResultString(v: JsValue): string {
  if (v.isNullish()) {
    return '';
  }
  return toJsString(v);
}

/** 深拷贝（防止脚本把绑定变量改坏，影响后续规则段） */
export function cloneValue(v: JsValue): JsValue {
  switch (v.type) {
    case JsType.ARRAY: {
      const out: JsValue[] = [];
      for (let i = 0; i < v.arr.length; i++) {
        out.push(cloneValue(v.arr[i]));
      }
      return JsValue.ofArray(out);
    }
    case JsType.OBJECT: {
      const m: Map<string, JsValue> = new Map<string, JsValue>();
      v.obj.forEach((val: JsValue, key: string): void => {
        m.set(key, cloneValue(val));
      });
      return JsValue.ofObject(m);
    }
    case JsType.REGEX:
      return JsValue.ofRegex(v.regexSource, v.regexFlags);
    default: {
      const copy: JsValue = new JsValue();
      copy.type = v.type;
      copy.bool = v.bool;
      copy.num = v.num;
      copy.str = v.str;
      copy.closure = v.closure;
      copy.native = v.native;
      copy.regex = v.regex;
      copy.regexSource = v.regexSource;
      copy.regexFlags = v.regexFlags;
      copy.boundFn = v.boundFn;
      copy.boundThis = v.boundThis;
      copy.boundArgs = v.boundArgs;
      return copy;
    }
  }
}

/** 相等比较：`strict=true` 为 === 语义 */
export function jsEquals(a: JsValue, b: JsValue, strict: boolean): boolean {
  if (strict) {
    if (a.type !== b.type) {
      return false;
    }
    switch (a.type) {
      case JsType.UNDEFINED:
      case JsType.NULL:
        return true;
      case JsType.BOOLEAN:
        return a.bool === b.bool;
      case JsType.NUMBER:
        return a.num === b.num;
      case JsType.STRING:
        return a.str === b.str;
      default:
        // 对象比较引用：我们的模型里没有稳定引用，退化为「同一对象」判定
        return a === b;
    }
  }
  // == 语义
  if (a.type === b.type) {
    return jsEquals(a, b, true);
  }
  // null == undefined
  if (a.isNullish() && b.isNullish()) {
    return true;
  }
  if (a.isNullish() || b.isNullish()) {
    // null/undefined 只与彼此相等（null == 0 为 false）
    return false;
  }
  if (a.type === JsType.BOOLEAN) {
    return jsEquals(JsValue.ofNum(toNumber(a)), b, false);
  }
  if (b.type === JsType.BOOLEAN) {
    return jsEquals(a, JsValue.ofNum(toNumber(b)), false);
  }
  const numericTypes: JsType[] = [JsType.NUMBER];
  if (a.type === JsType.NUMBER && b.type === JsType.STRING) {
    return a.num === stringToNumber(b.str);
  }
  if (a.type === JsType.STRING && b.type === JsType.NUMBER) {
    return stringToNumber(a.str) === b.num;
  }
  if (numericTypes.indexOf(a.type) >= 0) {
    return a.num === toNumber(b);
  }
  if (numericTypes.indexOf(b.type) >= 0) {
    return toNumber(a) === b.num;
  }
  // 其余（对象 vs 原始）转字符串比较
  return toJsString(a) === toJsString(b);
}

/** 值类型名（typeof 结果） */
export function typeOf(v: JsValue): string {
  switch (v.type) {
    case JsType.UNDEFINED:
      return 'undefined';
    case JsType.NULL:
      return 'object'; // JS 的历史遗留
    case JsType.BOOLEAN:
      return 'boolean';
    case JsType.NUMBER:
      return 'number';
    case JsType.STRING:
      return 'string';
    case JsType.FUNCTION:
      return 'function';
    default:
      return 'object';
  }
}
