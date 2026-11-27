/**
 * 迁移自 legado:
 *   app/src/main/java/io/legado/app/data/entities/BaseBook.kt（1387 B）
 *   + app/src/main/java/io/legado/app/model/analyzeRule/RuleDataInterface.kt（被它继承的变量存取默认实现）
 * 差异：
 *   · Kotlin `interface BaseBook : RuleDataInterface` → ArkTS 普通 class。ArkTS 的 interface
 *     不能带方法体，故把 RuleDataInterface 的默认实现下沉成抽象基类 RuleVariableEntity，BaseBook 继承它
 *   · `var kind / wordCount / variable / infoHtml / tocHtml: String?` → string，默认 ''（null ≡ ''）
 *   · List<String> → string[]；utils.splitNotBlank 扩展函数 → 本文件顶层函数 splitNotBlank()
 *   · GSON.toJson / GSON.fromJsonObject → serializeVariableMap / parseVariableMap（只保留 string 值）
 *   · RuleBigDataHelp（Room 里的大变量表）→ BigVariableStore 端口 + 默认内存实现
 *     MemoryBigVariableStore；真持久化由 data/db 层注入，core 层不依赖 relationalStore
 *   · 空变量表序列化成 ''（legado 的 GSON 会给出 "{}"），避免持久层里写进无意义的空对象
 * 注：core/Book.ets 先于本文件成型且已自带同名同义字段，未改为继承 BaseBook；
 *     之后新增的书籍类实体（SearchBook 等）请直接 `extends BaseBook`。
 */

/** 自定义变量键，对应 BaseBook.putCustomVariable 里硬编码的 "custom" */
export const BASE_BOOK_CUSTOM_VARIABLE: string = 'custom';

/* ═══════════ 大变量（RuleBigDataHelp 的端口化） ═══════════ */

/**
 * 大变量存取端口，对应 legado app/help/RuleBigDataHelp.kt 的六个静态方法。
 * core 层只做路由，不认识 relationalStore；data/db 层实现本接口后经 BigVariableHub.setStore 注入。
 */
export interface BigVariableStore {
  putBookVariable(bookUrl: string, key: string, value: string): void;
  getBookVariable(bookUrl: string, key: string): string;
  removeBookVariable(bookUrl: string, key: string): void;
  putChapterVariable(bookUrl: string, chapterUrl: string, key: string, value: string): void;
  getChapterVariable(bookUrl: string, chapterUrl: string, key: string): string;
  removeChapterVariable(bookUrl: string, chapterUrl: string, key: string): void;
}

/** 默认实现：进程内内存表。APP 冷启动即丢，只用于未接入 DB 时的兜底与单测 */
export class MemoryBigVariableStore implements BigVariableStore {
  private table: Map<string, string> = new Map<string, string>();

  private bookKey(bookUrl: string, key: string): string {
    return 'b\u0001' + bookUrl + '\u0001' + key;
  }

  private chapterKey(bookUrl: string, chapterUrl: string, key: string): string {
    return 'c\u0001' + bookUrl + '\u0001' + chapterUrl + '\u0001' + key;
  }

  putBookVariable(bookUrl: string, key: string, value: string): void {
    if (key.length === 0) {
      return;
    }
    this.table.set(this.bookKey(bookUrl, key), value);
  }

  getBookVariable(bookUrl: string, key: string): string {
    const v = this.table.get(this.bookKey(bookUrl, key));
    return v === undefined ? '' : v;
  }

  removeBookVariable(bookUrl: string, key: string): void {
    this.table.delete(this.bookKey(bookUrl, key));
  }

  putChapterVariable(bookUrl: string, chapterUrl: string, key: string, value: string): void {
    if (key.length === 0) {
      return;
    }
    this.table.set(this.chapterKey(bookUrl, chapterUrl, key), value);
  }

  getChapterVariable(bookUrl: string, chapterUrl: string, key: string): string {
    const v = this.table.get(this.chapterKey(bookUrl, chapterUrl, key));
    return v === undefined ? '' : v;
  }

  removeChapterVariable(bookUrl: string, chapterUrl: string, key: string): void {
    this.table.delete(this.chapterKey(bookUrl, chapterUrl, key));
  }

  /** 当前缓存条数（调试用） */
  size(): number {
    return this.table.size;
  }

  clear(): void {
    this.table.clear();
  }
}

/** 全局端口注册表，宿主在启动时注入真实现（DB / SQLite） */
export class BigVariableHub {
  private static inner: BigVariableStore = new MemoryBigVariableStore();

  static setStore(store: BigVariableStore): void {
    BigVariableHub.inner = store;
  }

  static currentStore(): BigVariableStore {
    return BigVariableHub.inner;
  }

  static resetToMemoryStore(): void {
    BigVariableHub.inner = new MemoryBigVariableStore();
  }

  static putBookVariable(bookUrl: string, key: string, value: string): void {
    BigVariableHub.inner.putBookVariable(bookUrl, key, value);
  }

  static getBookVariable(bookUrl: string, key: string): string {
    return BigVariableHub.inner.getBookVariable(bookUrl, key);
  }

  static removeBookVariable(bookUrl: string, key: string): void {
    BigVariableHub.inner.removeBookVariable(bookUrl, key);
  }

  static putChapterVariable(bookUrl: string, chapterUrl: string, key: string, value: string): void {
    BigVariableHub.inner.putChapterVariable(bookUrl, chapterUrl, key, value);
  }

  static getChapterVariable(bookUrl: string, chapterUrl: string, key: string): string {
    return BigVariableHub.inner.getChapterVariable(bookUrl, chapterUrl, key);
  }

  static removeChapterVariable(bookUrl: string, chapterUrl: string, key: string): void {
    BigVariableHub.inner.removeChapterVariable(bookUrl, chapterUrl, key);
  }
}

/* ═══════════ 变量 JSON 编解码（GSON 等价物） ═══════════ */

/** 解析变量的 JSON 对象成键值表；脏 JSON / 非对象 → 空表（对应 GSON getOrNull() ?: hashMapOf()） */
export function parseVariableMap(variable: string): Map<string, string> {
  const map = new Map<string, string>();
  if (variable.length === 0) {
    return map;
  }
  try {
    const obj = JSON.parse(variable) as Record<string, ESObject>;
    const keys = Object.keys(obj);
    for (let i = 0; i < keys.length; i++) {
      const k = keys[i];
      const v: ESObject = obj[k];
      // 只收 string 值：书源变量表在 legado 里就是 HashMap<String, String>
      if (typeof v === 'string') {
        map.set(k, v as string);
      }
    }
  } catch (e) {
    return map;
  }
  return map;
}

/** 键值表序列化成 JSON 对象串；空表 → ''（见文件头差异说明） */
export function serializeVariableMap(map: Map<string, string>): string {
  if (map.size === 0) {
    return '';
  }
  let out: string = '{';
  let first: boolean = true;
  map.forEach((value: string, key: string) => {
    if (!first) {
      out += ',';
    }
    first = false;
    out += JSON.stringify(key) + ':' + JSON.stringify(value);
  });
  out += '}';
  return out;
}

/**
 * 对应 legado utils/StringExtensions.splitNotBlank(vararg separators)：按任一分隔符切分，
 * 丢弃切出来的空段与纯空白段。分隔符可为多字符（按 startsWith 匹配，不是单字符集合）。
 */
export function splitNotBlank(text: string, separators: string[]): string[] {
  const out: string[] = [];
  if (text.length === 0 || separators.length === 0) {
    if (text.trim().length > 0) {
      out.push(text.trim());
    }
    return out;
  }
  let cur: string = '';
  let i: number = 0;
  while (i < text.length) {
    let matched: number = 0;
    for (let j = 0; j < separators.length; j++) {
      const sep = separators[j];
      if (sep.length > 0 && text.startsWith(sep, i)) {
        matched = sep.length;
        break;
      }
    }
    if (matched > 0) {
      const piece = cur.trim();
      if (piece.length > 0) {
        out.push(piece);
      }
      cur = '';
      i += matched;
    } else {
      cur += text.charAt(i);
      i += 1;
    }
  }
  const tail = cur.trim();
  if (tail.length > 0) {
    out.push(tail);
  }
  return out;
}

/* ═══════════ RuleDataInterface 的 ArkTS 形态 ═══════════ */

/**
 * 对应 legado RuleDataInterface（Kotlin 接口带默认实现）。ArkTS 的 interface 只能声明签名，
 * 所以这里用抽象类承载 putVariable / getVariable / variableMap 的真实实现。
 * 大变量存取与作用域相关（书 / 章节），由子类实现。
 */
export abstract class RuleVariableEntity {
  /** 书源规则变量，JSON 字符串。入库列 */
  variable: string = '';

  /** 解析 variable 成键值表；脏 JSON 返回空表 */
  variableMap(): Map<string, string> {
    return parseVariableMap(this.variable);
  }

  /** 写入单个变量并回写 variable；value 为空串视为「不写入」（对应 Kotlin `value?.let { }`） */
  putVariable(key: string, value: string): boolean {
    if (key.length === 0) {
      return false;
    }
    const map = this.variableMap();
    if (value.length > 0) {
      map.set(key, value);
    }
    this.variable = serializeVariableMap(map);
    return true;
  }

  /** 读单个变量；缺省空串（对应 Kotlin `variableMap[key] ?: ""`） */
  getVariable(key: string): string {
    if (key.length === 0) {
      return '';
    }
    const v = this.variableMap().get(key);
    return v === undefined ? '' : v;
  }

  /** 删单个变量（legado 侧靠 putVariable(null) 的变体实现，这里给出显式方法） */
  removeVariable(key: string): boolean {
    if (key.length === 0) {
      return false;
    }
    const map = this.variableMap();
    if (!map.has(key)) {
      return false;
    }
    map.delete(key);
    this.variable = serializeVariableMap(map);
    return true;
  }

  /** 写大变量（KB 级以上，落在独立表）；作用域由子类决定 */
  abstract putBigVariable(key: string, value: string): void;

  /** 读大变量；缺省空串 */
  abstract getBigVariable(key: string): string;
}

/* ═══════════ BaseBook ═══════════ */

export class BaseBook extends RuleVariableEntity {
  /** 书名（书源获取）。入库列 */
  name: string = '';

  /** 作者（书源获取）。入库列 */
  author: string = '';

  /** 详情页 URL；与 core/Book.ets 一致，书籍主键 */
  bookUrl: string = '';

  /** 分类（书源获取），可能含多个分类，用 ',' 或换行分隔 */
  kind: string = '';

  /** 字数描述（书源常返回「100万字」这类字符串，故不是 number） */
  wordCount: string = '';

  /** 详情页 HTML 缓存。@Transient，不入库 */
  infoHtml: string = '';

  /** 目录页 HTML 缓存。@Transient，不入库 */
  tocHtml: string = '';

  /**
   * 写变量后立即回写 variable（与 Kotlin 覆写完全一致：super 写进 variableMap，
   * 再把整张表序列化回去）。
   */
  putVariable(key: string, value: string): boolean {
    if (!super.putVariable(key, value)) {
      return false;
    }
    this.variable = serializeVariableMap(this.variableMap());
    return true;
  }

  /** 写自定义变量（键固定为 "custom"） */
  putCustomVariable(value: string): void {
    this.putVariable(BASE_BOOK_CUSTOM_VARIABLE, value);
  }

  /** 读自定义变量 */
  getCustomVariable(): string {
    return this.getVariable(BASE_BOOK_CUSTOM_VARIABLE);
  }

  /** 书级大变量 */
  putBigVariable(key: string, value: string): void {
    BigVariableHub.putBookVariable(this.bookUrl, key, value);
  }

  /** 书级大变量 */
  getBigVariable(key: string): string {
    return BigVariableHub.getBookVariable(this.bookUrl, key);
  }

  /**
   * 分类列表。忠实照搬 legado：wordCount 非空时**排在第一位**（书籍详情页就是这么展示字数的），
   * 再把 kind 按 ',' 和换行切分追加。
   */
  getKindList(): string[] {
    const kindList: string[] = [];
    const wc = this.wordCount.trim();
    if (wc.length > 0) {
      kindList.push(wc);
    }
    const kinds = splitNotBlank(this.kind, [',', '\n']);
    for (let i = 0; i < kinds.length; i++) {
      kindList.push(kinds[i]);
    }
    return kindList;
  }
}
