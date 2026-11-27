/**
 * 迁移自 legado（app/src/main/java/io/legado/app/utils/）：
 *   · JsonExtensions.kt  → JsonObject 的 getString / getInt / getFloat / getBoolean（带默认值），
 *                          ReadContext 的 readString / readBool / readInt / readLong（jsonpath 取值）
 *   · GsonExtensions.kt  → INITIAL_GSON 的解析策略（ToNumberPolicy.LONG_OR_DOUBLE、
 *                          MapDeserializerDoubleAsIntFix、disableHtmlEscaping、prettyPrinting），
 *                          fromJsonObject / fromJsonArray 的 Result 语义，writeToOutputStream 的格式化输出
 *
 * 与 Kotlin 侧的差异：
 *   · Gson 的反射反序列化（TypeToken + registerTypeAdapter）在 ArkTS 没有对应物，也不再需要：
 *     实体类各自写 fromJson()。本文件只负责**动态 JSON**（书源规则、变量、缓存），
 *     故用 `Record<string, ESObject>` / `ESObject[]`，这是 CONVENTIONS §1 允许的 ESObject 用途。
 *   · com.jayway.jsonpath → 自实现 `getByPath()`，支持 `a.b[0].c`、`$.a['b'][1]`、`a.0.c` 三种写法。
 *     jsonpath 的全量语法（过滤器、递归下降、函数）不在覆盖范围内，遇到会返回 null 而不是乱猜。
 *   · Gson 的 Result<T> → JsonResult（ok / value / error），避免 ArkTS 里的异常穿层。
 *   · Gson disableHtmlEscaping：JSON.stringify 本来就不转义 <>&，语义天然一致；
 *     反过来也不做 HTML 转义，输出可直接入 data: / <script> 前需调用方自行处理。
 *   · JsonParseException 的报错信息保留成中文，便于直接展示在书源调试面板。
 */

/** 解析结果，对应 GsonExtensions 里的 `Result<T>`（runCatching + 中文报错信息） */
export interface JsonResult {
  /** 是否成功 */
  ok: boolean;
  /** 解析出的值（失败时为 null） */
  value: ESObject;
  /** 失败原因（成功时为空串） */
  error: string;
}

/** 书源里常见的标量类型，供 toScalarString 归一化时判断 */
const TYPE_STRING: string = 'string';
const TYPE_NUMBER: string = 'number';
const TYPE_BOOLEAN: string = 'boolean';
const TYPE_OBJECT: string = 'object';

/**
 * 动态 JSON 工具：安全解析、深拷贝、路径取值、宽松取值。
 * 全部静态方法，不持有状态。
 */
export class JsonUtils {
  // ────────────────────────── 安全解析 ──────────────────────────

  /** 解析成 JSON 对象；失败或顶层不是对象时返回 null（不会抛） */
  static parseObject(text: string): Record<string, ESObject> | null {
    const value: ESObject = JsonUtils.parseValue(text);
    if (value === null || !JsonUtils.isPlainObject(value)) {
      return null;
    }
    return value as Record<string, ESObject>;
  }

  /** 解析成 JSON 数组；失败或顶层不是数组时返回 null */
  static parseArray(text: string): ESObject[] | null {
    const value: ESObject = JsonUtils.parseValue(text);
    if (value === null || !Array.isArray(value)) {
      return null;
    }
    return value as ESObject[];
  }

  /** 解析任意 JSON 值（对象/数组/标量）；失败返回 null */
  static parseValue(text: string): ESObject {
    if (text === null || text === undefined) {
      return null;
    }
    const src: string = text.trim();
    if (src.length === 0) {
      return null;
    }
    try {
      return JSON.parse(src) as ESObject;
    } catch (e) {
      return null;
    }
  }

  /** 带错误原因的解析（对应 fromJsonObject 的 Result 语义，调试面板要用 error 文案） */
  static safeParse(text: string): JsonResult {
    const fail: JsonResult = { ok: false, value: null, error: '' };
    if (text === null || text === undefined) {
      fail.error = '解析字符串为空';
      return fail;
    }
    const src: string = text.trim();
    if (src.length === 0) {
      fail.error = '解析字符串为空';
      return fail;
    }
    try {
      const value: ESObject = JSON.parse(src) as ESObject;
      const ok: JsonResult = { ok: true, value: value, error: '' };
      return ok;
    } catch (e) {
      const err: JsonResult = { ok: false, value: null, error: JsonUtils.errorText(e) };
      return err;
    }
  }

  /** 安全解析成对象，失败时给出空对象而不是 null（书源规则里到处要遍历字段，少一层判空） */
  static parseObjectOrEmpty(text: string): Record<string, ESObject> {
    const obj: Record<string, ESObject> | null = JsonUtils.parseObject(text);
    return obj === null ? {} : obj;
  }

  /** 安全解析成数组，失败时给空数组 */
  static parseArrayOrEmpty(text: string): ESObject[] {
    const arr: ESObject[] | null = JsonUtils.parseArray(text);
    return arr === null ? [] : arr;
  }

  /** 是否 JSON 文本（只看首尾字符，对应 StringExtensions.isJson 的宽松判定） */
  static isJson(text: string): boolean {
    const s: string = text.trim();
    if (s.length < 2) {
      return false;
    }
    const first: string = s.charAt(0);
    const last: string = s.charAt(s.length - 1);
    return (first === '{' && last === '}') || (first === '[' && last === ']');
  }

  // ────────────────────────── 序列化 ──────────────────────────

  /** 紧凑输出；不可序列化（循环引用）时返回空串，不抛 */
  static stringify(value: ESObject): string {
    return JsonUtils.stringifyPretty(value, 0);
  }

  /** 格式化输出；indent <= 0 表示紧凑。对应 GSON.setPrettyPrinting() 的两种用法 */
  static stringifyPretty(value: ESObject, indent: number): string {
    if (value === null || value === undefined) {
      return 'null';
    }
    try {
      if (indent > 0) {
        return JSON.stringify(value, null, indent);
      }
      return JSON.stringify(value);
    } catch (e) {
      // 循环引用 / BigInt 之类会让 stringify 抛 TypeError
      return '';
    }
  }

  // ────────────────────────── 深拷贝 ──────────────────────────

  /**
   * 深拷贝任意 JSON 值：对象/数组逐层重建，标量原样返回。
   * 用 Map 记录已访问节点，循环引用会原样指回（行为同 Gson 的 fromJson(toJson) 但不会爆栈）。
   */
  static deepCopy(value: ESObject): ESObject {
    return JsonUtils.copyValue(value, new Map<ESObject, ESObject>(), 0);
  }

  /** 深拷贝一个对象（返回新 Record），null/非对象返回空对象 */
  static deepCopyObject(obj: Record<string, ESObject> | null): Record<string, ESObject> {
    if (obj === null || obj === undefined) {
      return {};
    }
    const copied: ESObject = JsonUtils.deepCopy(obj);
    return JsonUtils.isPlainObject(copied) ? copied as Record<string, ESObject> : {};
  }

  /** 深拷贝一个数组，null/非数组返回空数组 */
  static deepCopyArray(arr: ESObject[] | null): ESObject[] {
    if (arr === null || arr === undefined) {
      return [];
    }
    const copied: ESObject = JsonUtils.deepCopy(arr);
    return Array.isArray(copied) ? copied as ESObject[] : [];
  }

  /** 递归实现；depth 上限防止畸形嵌套把调用栈打穿 */
  private static copyValue(value: ESObject, seen: Map<ESObject, ESObject>, depth: number): ESObject {
    if (value === null || value === undefined) {
      return null;
    }
    const kind: string = typeof value;
    if (kind !== TYPE_OBJECT) {
      // string / number / boolean 都是不可变标量，直接复用
      return value;
    }
    if (depth > 64) {
      return null;
    }
    const hit: ESObject | undefined = seen.get(value);
    if (hit !== undefined) {
      return hit;
    }
    if (Array.isArray(value)) {
      const src: ESObject[] = value as ESObject[];
      const out: ESObject[] = [];
      seen.set(value, out);
      for (let i = 0; i < src.length; i++) {
        out.push(JsonUtils.copyValue(src[i], seen, depth + 1));
      }
      return out;
    }
    const srcObj: Record<string, ESObject> = value as Record<string, ESObject>;
    const outObj: Record<string, ESObject> = {};
    seen.set(value, outObj);
    const keys: string[] = Object.keys(srcObj);
    for (const key of keys) {
      outObj[key] = JsonUtils.copyValue(srcObj[key], seen, depth + 1);
    }
    return outObj;
  }

  /**
   * 把整数值的浮点归整（对应 GsonExtensions 的 MapDeserializerDoubleAsIntFix：
   * JSON 里 `"count": 3.0` 解析后应得 3 而不是 3.0，否则页面显示成 "3.0 章"）。
   * 递归处理整棵树，返回新树（不改原值）。
   */
  static normalizeNumbers(value: ESObject): ESObject {
    if (value === null || value === undefined) {
      return null;
    }
    const kind: string = typeof value;
    if (kind === TYPE_NUMBER) {
      const n: number = value as number;
      if (Number.isFinite(n) && Math.trunc(n) === n) {
        return Math.trunc(n);
      }
      return n;
    }
    if (kind !== TYPE_OBJECT) {
      return value;
    }
    if (Array.isArray(value)) {
      const src: ESObject[] = value as ESObject[];
      const out: ESObject[] = [];
      for (let i = 0; i < src.length; i++) {
        out.push(JsonUtils.normalizeNumbers(src[i]));
      }
      return out;
    }
    const srcObj: Record<string, ESObject> = value as Record<string, ESObject>;
    const outObj: Record<string, ESObject> = {};
    const keys: string[] = Object.keys(srcObj);
    for (const key of keys) {
      outObj[key] = JsonUtils.normalizeNumbers(srcObj[key]);
    }
    return outObj;
  }

  // ────────────────────────── 路径取值 ──────────────────────────

  /**
   * 按路径取值。支持：
   *   `data.list[0].name`、`$.data.list[0]['name']`、`data.0.name`（数组下标用点号）
   * 取不到（任一层缺失/类型不匹配）返回 null，绝不抛。
   */
  static getByPath(root: ESObject, path: string): ESObject {
    if (root === null || root === undefined) {
      return null;
    }
    const segments: string[] = JsonUtils.parsePath(path);
    let cur: ESObject = root;
    for (let i = 0; i < segments.length; i++) {
      if (cur === null || cur === undefined) {
        return null;
      }
      const seg: string = segments[i];
      if (Array.isArray(cur)) {
        const idx: number = JsonUtils.toArrayIndex(seg);
        if (idx < 0) {
          return null;
        }
        const arr: ESObject[] = cur as ESObject[];
        if (idx >= arr.length) {
          return null;
        }
        cur = arr[idx];
        continue;
      }
      if (typeof cur !== TYPE_OBJECT) {
        return null;
      }
      const rec: Record<string, ESObject> = cur as Record<string, ESObject>;
      if (!Object.prototype.hasOwnProperty.call(rec, seg)) {
        return null;
      }
      cur = rec[seg];
    }
    return cur;
  }

  /** 路径是否存在（值本身是 null 也算存在，与"取不到"区分开） */
  static hasPath(root: ESObject, path: string): boolean {
    const segments: string[] = JsonUtils.parsePath(path);
    if (segments.length === 0) {
      return false;
    }
    let cur: ESObject = root;
    for (let i = 0; i < segments.length; i++) {
      if (cur === null || cur === undefined) {
        return false;
      }
      const seg: string = segments[i];
      if (Array.isArray(cur)) {
        const idx: number = JsonUtils.toArrayIndex(seg);
        const arr: ESObject[] = cur as ESObject[];
        if (idx < 0 || idx >= arr.length) {
          return false;
        }
        cur = arr[idx];
        continue;
      }
      if (typeof cur !== TYPE_OBJECT) {
        return false;
      }
      const rec: Record<string, ESObject> = cur as Record<string, ESObject>;
      if (!Object.prototype.hasOwnProperty.call(rec, seg)) {
        return false;
      }
      cur = rec[seg];
    }
    return true;
  }

  /** 按路径取字符串；缺失/非标量返回 def（字符串化时数字也算，符合书源里的宽松预期） */
  static getStringAt(root: ESObject, path: string, def: string): string {
    return JsonUtils.toStringValue(JsonUtils.getByPath(root, path), def);
  }

  /** 按路径取整数；缺失/非数字返回 def */
  static getIntAt(root: ESObject, path: string, def: number): number {
    return JsonUtils.toIntValue(JsonUtils.getByPath(root, path), def);
  }

  /** 按路径取小数 */
  static getFloatAt(root: ESObject, path: string, def: number): number {
    return JsonUtils.toFloatValue(JsonUtils.getByPath(root, path), def);
  }

  /** 按路径取布尔；字符串 "true"/"1" 也认 */
  static getBooleanAt(root: ESObject, path: string, def: boolean): boolean {
    return JsonUtils.toBooleanValue(JsonUtils.getByPath(root, path), def);
  }

  /** 按路径取对象；不是对象返回 null */
  static getObjectAt(root: ESObject, path: string): Record<string, ESObject> | null {
    const v: ESObject = JsonUtils.getByPath(root, path);
    return JsonUtils.isPlainObject(v) ? v as Record<string, ESObject> : null;
  }

  /** 按路径取数组；不是数组返回 null */
  static getArrayAt(root: ESObject, path: string): ESObject[] | null {
    const v: ESObject = JsonUtils.getByPath(root, path);
    return Array.isArray(v) ? v as ESObject[] : null;
  }

  /** 按路径取字符串数组（元素逐个字符串化，null 元素跳过） */
  static getStringListAt(root: ESObject, path: string): string[] {
    const arr: ESObject[] | null = JsonUtils.getArrayAt(root, path);
    const out: string[] = [];
    if (arr === null) {
      return out;
    }
    for (let i = 0; i < arr.length; i++) {
      const item: ESObject = arr[i];
      if (item === null || item === undefined) {
        continue;
      }
      out.push(JsonUtils.toStringValue(item, ''));
    }
    return out;
  }

  /**
   * 把路径拆成段。规则与 jsonpath 的简写一致：
   *   `$` 开头忽略；`.` 分隔；`[n]` 与 `['k']` / `["k"]` 都算一段；连续 `..` 折叠。
   */
  static parsePath(path: string): string[] {
    const segments: string[] = [];
    if (path === null || path === undefined) {
      return segments;
    }
    let src: string = path.trim();
    if (src.length === 0) {
      return segments;
    }
    if (src.startsWith('$')) {
      src = src.substring(1);
      if (src.startsWith('.')) {
        src = src.substring(1);
      }
    }
    let i: number = 0;
    let buf: string = '';
    while (i < src.length) {
      const ch: string = src.charAt(i);
      if (ch === '.') {
        if (buf.length > 0) {
          segments.push(buf);
          buf = '';
        }
        i++;
        continue;
      }
      if (ch === '[') {
        if (buf.length > 0) {
          segments.push(buf);
          buf = '';
        }
        const close: number = src.indexOf(']', i);
        if (close < 0) {
          // 方括号没闭合：把剩下的当普通键，不猜
          buf = src.substring(i);
          break;
        }
        let inner: string = src.substring(i + 1, close).trim();
        if (inner.length >= 2) {
          const first: string = inner.charAt(0);
          const last: string = inner.charAt(inner.length - 1);
          if ((first === '\'' && last === '\'') || (first === '"' && last === '"')) {
            inner = inner.substring(1, inner.length - 1);
          }
        }
        if (inner.length > 0) {
          segments.push(inner);
        }
        i = close + 1;
        continue;
      }
      buf += ch;
      i++;
    }
    if (buf.length > 0) {
      segments.push(buf);
    }
    return segments;
  }

  // ────────────────────────── 宽松取值（JsonExtensions.kt 的四个扩展） ──────────────────────────

  /** 对应 JsonObject.getString(name, default)：字符串与数字都按字符串返回，其他类型回默认值 */
  static getString(obj: Record<string, ESObject>, name: string, def: string): string {
    if (obj === null || obj === undefined) {
      return def;
    }
    if (!Object.prototype.hasOwnProperty.call(obj, name)) {
      return def;
    }
    return JsonUtils.toStringValue(obj[name], def);
  }

  /** 对应 JsonObject.getInt(name, default)：只有 number 才取，字符串 "12" 视为非法（Gson 行为） */
  static getInt(obj: Record<string, ESObject>, name: string, def: number): number {
    if (obj === null || obj === undefined) {
      return def;
    }
    if (!Object.prototype.hasOwnProperty.call(obj, name)) {
      return def;
    }
    return JsonUtils.toIntValue(obj[name], def);
  }

  /** 对应 JsonObject.getFloat(name, default) */
  static getFloat(obj: Record<string, ESObject>, name: string, def: number): number {
    if (obj === null || obj === undefined) {
      return def;
    }
    if (!Object.prototype.hasOwnProperty.call(obj, name)) {
      return def;
    }
    return JsonUtils.toFloatValue(obj[name], def);
  }

  /** 对应 JsonObject.getBoolean(name, default) */
  static getBoolean(obj: Record<string, ESObject>, name: string, def: boolean): boolean {
    if (obj === null || obj === undefined) {
      return def;
    }
    if (!Object.prototype.hasOwnProperty.call(obj, name)) {
      return def;
    }
    return JsonUtils.toBooleanValue(obj[name], def);
  }

  /** 取子对象；缺失或不是对象返回 null */
  static getObject(obj: Record<string, ESObject>, name: string): Record<string, ESObject> | null {
    if (obj === null || obj === undefined) {
      return null;
    }
    const v: ESObject = obj[name];
    return JsonUtils.isPlainObject(v) ? v as Record<string, ESObject> : null;
  }

  /** 取子数组；缺失或不是数组返回 null */
  static getArray(obj: Record<string, ESObject>, name: string): ESObject[] | null {
    if (obj === null || obj === undefined) {
      return null;
    }
    const v: ESObject = obj[name];
    return Array.isArray(v) ? v as ESObject[] : null;
  }

  /** 键列表（保持插入顺序，JS 对象的键序规则与 LinkedTreeMap 一致） */
  static keys(obj: Record<string, ESObject>): string[] {
    if (obj === null || obj === undefined) {
      return [];
    }
    return Object.keys(obj);
  }

  /** 字段数 */
  static size(obj: Record<string, ESObject>): number {
    return JsonUtils.keys(obj).length;
  }

  /** 是否普通对象（排除 null 与数组） */
  static isPlainObject(value: ESObject): boolean {
    if (value === null || value === undefined) {
      return false;
    }
    if (typeof value !== TYPE_OBJECT) {
      return false;
    }
    return !Array.isArray(value);
  }

  // ────────────────────────── 标量转换 ──────────────────────────

  /** 值 → 字符串：字符串原样，数字/布尔转字面量，对象/数组/缺失回 def */
  static toStringValue(value: ESObject, def: string): string {
    if (value === null || value === undefined) {
      return def;
    }
    const kind: string = typeof value;
    if (kind === TYPE_STRING) {
      return value as string;
    }
    if (kind === TYPE_NUMBER) {
      const n: number = value as number;
      // 整数不显示 .0（Gson 的 LONG_OR_DOUBLE 策略在字符串化时不带尾零）
      if (Math.trunc(n) === n && Number.isFinite(n)) {
        return Math.trunc(n).toString();
      }
      return n.toString();
    }
    if (kind === TYPE_BOOLEAN) {
      return (value as boolean) ? 'true' : 'false';
    }
    return def;
  }

  /** 值 → 整数：只认 number（与 Gson IntJsonDeserializer 一致：非数字返回 null，这里回 def） */
  static toIntValue(value: ESObject, def: number): number {
    if (value === null || value === undefined) {
      return def;
    }
    if (typeof value !== TYPE_NUMBER) {
      return def;
    }
    const n: number = value as number;
    if (!Number.isFinite(n)) {
      return def;
    }
    return Math.trunc(n);
  }

  /** 值 → 小数 */
  static toFloatValue(value: ESObject, def: number): number {
    if (value === null || value === undefined) {
      return def;
    }
    if (typeof value !== TYPE_NUMBER) {
      return def;
    }
    const n: number = value as number;
    return Number.isFinite(n) ? n : def;
  }

  /** 值 → 布尔：只认 boolean；字符串按真假词表判（书源里常出现 "true"/"1"/"yes"） */
  static toBooleanValue(value: ESObject, def: boolean): boolean {
    if (value === null || value === undefined) {
      return def;
    }
    const kind: string = typeof value;
    if (kind === TYPE_BOOLEAN) {
      return value as boolean;
    }
    if (kind === TYPE_STRING) {
      const s: string = (value as string).trim().toLowerCase();
      if (s === 'true' || s === '1' || s === 'yes' || s === 'on') {
        return true;
      }
      if (s === 'false' || s === '0' || s === 'no' || s === 'off' || s === '') {
        return false;
      }
      return def;
    }
    if (kind === TYPE_NUMBER) {
      return (value as number) !== 0;
    }
    return def;
  }

  // ────────────────────────── 内部 ──────────────────────────

  /** 段名 → 数组下标；非纯数字返回 -1 */
  private static toArrayIndex(seg: string): number {
    if (seg.length === 0) {
      return -1;
    }
    for (let i = 0; i < seg.length; i++) {
      const c: number = seg.charCodeAt(i);
      if (c < 48 || c > 57) {
        return -1;
      }
    }
    const n: number = Number.parseInt(seg, 10);
    return Number.isNaN(n) ? -1 : n;
  }

  /** 异常 → 可展示文案 */
  private static errorText(e: ESObject): string {
    if (e === null || e === undefined) {
      return '解析失败';
    }
    const err: Error = e as Error;
    const msg: string = err.message === undefined ? '' : err.message;
    if (msg.length === 0) {
      return 'JSON 解析失败';
    }
    return 'JSON 解析失败: ' + msg;
  }
}
