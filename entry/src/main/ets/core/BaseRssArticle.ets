/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/BaseRssArticle.kt（752 字节）
 * 对应契约：io.legado.app.model.analyzeRule.RuleDataInterface（Kotlin 带默认实现的接口）
 *
 * 差异（重要，先看这里）：
 *   · Kotlin 侧 BaseRssArticle 是 **interface**，RssArticle / RssStar 各自 `: BaseRssArticle`
 *     并 override `val variableMap by lazy { … }`。ArkTS 的 interface 不能带方法体，
 *     所以这里落成 **abstract class**，字段与 variableMap 的实现放在基类一处，
 *     子类只需 `extends BaseRssArticle`（RssArticle / RssStar 都这么做）。
 *   · `putBigVariable / getBigVariable` 在 Kotlin 里转调 `RuleBigDataHelp.putRssVariable(origin, link, key, value)`。
 *     RuleBigDataHelp 是 Room 里的大变量表（data/ 层，本批禁止 import），
 *     故端口化成 RssBigVariableStore + 默认内存实现，落盘实现由装配层调用
 *     setRssBigVariableStore() 注入 —— 与 core/BaseBook.ets 里 BigVariableHub 同一套做法。
 *   · `putVariable(key, value: String?)` 的 `value == null` 语义（= 删除）按项目口径写成 `''`；
 *     10000 字符阈值照抄 RuleDataInterface（>= 阈值进大变量表，< 阈值留在 variable JSON 里）。
 *     Kotlin 的 BaseRssArticle 覆写把返回值硬写成 `true`（丢掉 keyExist），这里返回真实结果。
 *   · `variable: String?` → `string`，'' ≡ null。
 *   · 判等/哈希由子类按各自主键实现（Kotlin 子类就是各写一份）。
 *
 * 为什么本文件还放共享常量与快照类型：
 *   本批硬要求「实体之间互不 import，只有 BaseRssArticle 这一条继承关系」。
 *   RSS 三兄弟（RssArticle / RssStar / RssReadRecord）都要用同一套 type/分组默认值，
 *   彼此的 toStar()/toRecord()/toRssArticle() 又要互相 new —— 直接把常量与中转快照放在
 *   基类模块里，子类只 import 本文件，既不互相 import，也不假造实现。
 *
 * 本文件零 import。
 */

// ═══════════════════════ RSS 簇共享常量 ═══════════════════════

/** 未分组/默认分组名，对应 Kotlin RssArticle/RssStar 的 @ColumnInfo(defaultValue = "默认分组") */
export const RSS_GROUP_DEFAULT: string = '默认分组';

/** 内容类型：网页，对应 Kotlin 注释「类型 0网页，1图片，2视频」 */
export const RSS_TYPE_WEB: number = 0;
/** 内容类型：图片 */
export const RSS_TYPE_IMAGE: number = 1;
/** 内容类型：视频 */
export const RSS_TYPE_VIDEO: number = 2;

/** 单条变量超过这个长度就落到大变量表，对应 RuleDataInterface 里的 10000 字面量 */
export const BIG_VARIABLE_THRESHOLD: number = 10000;

/** 分组分隔符，对应 legado AppPattern.splitGroupRegex（RssSource 的 addGroup/removeGroup 用） */
export const RSS_GROUP_SPLIT_REGEX: RegExp = /[,，;；]/;

// ═══════════════════════ 变量 JSON 编解码（GSON 等价物） ═══════════════════════

/**
 * variable 列（JSON 对象字符串）→ 键值表。
 * 脏 JSON / 非对象 → 空表（对应 Kotlin `GSON.fromJsonObject<HashMap<..>>(variable).getOrNull() ?: hashMapOf()`）。
 * 只收 string 值：legado 这张表就是 HashMap<String, String>。
 */
export function parseRssVariableMap(variable: string): Map<string, string> {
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
      if (typeof v === 'string') {
        map.set(k, v as string);
      }
    }
  } catch (e) {
    return new Map<string, string>();
  }
  return map;
}

/** 键值表 → JSON 对象串；空表返回 ''（'' ≡ null，与 variable 列的可空口径一致） */
export function serializeRssVariableMap(map: Map<string, string>): string {
  if (map.size === 0) {
    return '';
  }
  const parts: string[] = [];
  const keys = Array.from(map.keys());
  for (let i = 0; i < keys.length; i++) {
    const k = keys[i];
    const v = map.get(k);
    parts.push(`${JSON.stringify(k)}:${JSON.stringify(v === undefined ? '' : v)}`);
  }
  return '{' + parts.join(',') + '}';
}

// ═══════════════════════ 大变量端口（RuleBigDataHelp 的 rss 三方法） ═══════════════════════

/**
 * 大变量存取端口，对应 RuleBigDataHelp 里按 (origin, link) 定位的 rss 变量表。
 * `''` 表示删除该键（对应 Kotlin 传 null）。
 */
export interface RssBigVariableStore {
  putRssVariable(origin: string, link: string, key: string, value: string): void;

  getRssVariable(origin: string, link: string, key: string): string;

  /** 删除某篇文章的全部大变量（文章被删除/取消收藏时调） */
  removeRssVariable(origin: string, link: string): void;
}

/** 默认内存实现；进程退出即丢，仅供单测与未注入持久实现时兜底 */
export class MemoryRssBigVariableStore implements RssBigVariableStore {
  private store: Map<string, Map<string, string>> = new Map<string, Map<string, string>>();

  putRssVariable(origin: string, link: string, key: string, value: string): void {
    const scopeKey = bigVariableScopeKey(origin, link);
    if (value.length === 0) {
      const inner = this.store.get(scopeKey);
      if (inner !== undefined) {
        inner.delete(key);
        if (inner.size === 0) {
          this.store.delete(scopeKey);
        }
      }
      return;
    }
    let inner = this.store.get(scopeKey);
    if (inner === undefined) {
      inner = new Map<string, string>();
      this.store.set(scopeKey, inner);
    }
    inner.set(key, value);
  }

  getRssVariable(origin: string, link: string, key: string): string {
    const inner = this.store.get(bigVariableScopeKey(origin, link));
    if (inner === undefined) {
      return '';
    }
    const v = inner.get(key);
    return v === undefined ? '' : v;
  }

  removeRssVariable(origin: string, link: string): void {
    this.store.delete(bigVariableScopeKey(origin, link));
  }
}

let gRssBigVariableStore: RssBigVariableStore = new MemoryRssBigVariableStore();

/** 装配层注入持久化实现（relationalStore 大变量表 / KV 存储） */
export function setRssBigVariableStore(store: RssBigVariableStore): void {
  gRssBigVariableStore = store;
}

export function getRssBigVariableStore(): RssBigVariableStore {
  return gRssBigVariableStore;
}

/** 大变量作用域键：origin + link（Kotlin 的 putRssVariable 就是按这两个字段定位） */
function bigVariableScopeKey(origin: string, link: string): string {
  return `${origin}\u0000${link}`;
}

// ═══════════════════════ 跨实体中转类型 ═══════════════════════

/**
 * 文章字段快照：RssArticle 与 RssStar 共有的 12 个字段（顺序对齐两表的 Room 列序）。
 *
 * 用途：Kotlin 里三兄弟互相 new（RssArticle.toStar / RssStar.toRssArticle / RssReadRecord.toRssArticle），
 * 那是实体间直接依赖。本批硬要求实体互不 import，所以改成「源实体 snapshot() → 目标实体
 * fromSnapshot(s)」两段式，中转类型放在基类模块，谁都能引用而不产生实体间耦合：
 *
 *   const s = article.snapshot();
 *   const star = RssStar.fromSnapshot(s);   // 装配层来写这一行
 */
export interface RssArticleSnapshot {
  origin: string;
  sort: string;
  title: string;
  link: string;
  /** '' ≡ Kotlin null */
  pubDate: string;
  description: string;
  content: string;
  image: string;
  group: string;
  variable: string;
  /** 见 RSS_TYPE_* */
  type: number;
  /** 阅读进度（字符下标） */
  durPos: number;
}

/** 空快照；group 取默认分组，type 取网页，其余 '' / 0 */
export function createRssArticleSnapshot(): RssArticleSnapshot {
  const s: RssArticleSnapshot = {
    origin: '',
    sort: '',
    title: '',
    link: '',
    pubDate: '',
    description: '',
    content: '',
    image: '',
    group: RSS_GROUP_DEFAULT,
    variable: '',
    type: RSS_TYPE_WEB,
    durPos: 0
  };
  return s;
}

/**
 * 阅读记录字段包：RssReadRecord 的 10 个字段。
 * 同样是中转类型 —— 文章/收藏要写阅读记录时产出这个包，由装配层交给 RssReadRecord.fromData()。
 */
export interface RssReadRecordData {
  /** 主键，legado 里 = 文章 link */
  record: string;
  /** '' ≡ Kotlin null */
  title: string;
  /** 毫秒时间戳；0 = 未设置（对应 Kotlin Long? = null） */
  readTime: number;
  read: boolean;
  origin: string;
  sort: string;
  image: string;
  type: number;
  durPos: number;
  pubDate: string;
}

/** 空字段包；read = true（与 Kotlin 默认一致） */
export function createRssReadRecordData(): RssReadRecordData {
  const d: RssReadRecordData = {
    record: '',
    title: '',
    readTime: 0,
    read: true,
    origin: '',
    sort: '',
    image: '',
    type: RSS_TYPE_WEB,
    durPos: 0,
    pubDate: ''
  };
  return d;
}

// ═══════════════════════ 基类 ═══════════════════════

/**
 * RSS 文章/收藏的公共基类，对应 legado `interface BaseRssArticle : RuleDataInterface`。
 *
 * 三列字段（origin / link / variable）在三张表里同名同义：
 *   · rssArticles：origin、link 是联合主键的一部分，variable 可空
 *   · rssStars：origin、link 是联合主键，variable 可空
 *   · rssReadRecords：**不继承本类**（它没有 variable 列，也没有 link 而叫 record）
 */
export abstract class BaseRssArticle {
  /** RSS 源 URL（等于 rssSources.sourceUrl） */
  origin: string = '';

  /** 文章链接（联合主键的一部分） */
  link: string = '';

  /** 规则变量，JSON 对象字符串。入库列 */
  variable: string = '';

  /** 解析 variable 成键值表；脏 JSON 返回空表（对应 Kotlin `variableMap by lazy`） */
  variableMap(): Map<string, string> {
    return parseRssVariableMap(this.variable);
  }

  /**
   * 写单个变量，语义照抄 RuleDataInterface：
   *   · value 为 '' → 从 variable 删掉 + 删大变量，返回「原来是否存在」
   *   · 长度 < 10000 → 清掉同名大变量，值留在 variable JSON 里，返回 true
   *   · 长度 >= 10000 → 从 variable 删掉，值进大变量表，返回「原来是否存在」
   * Kotlin 的 BaseRssArticle 覆写只是做完这些后把 variable 回写成 JSON、返回值硬写成 true；
   * 这里保留真实返回值（见文件头差异说明）。
   */
  putVariable(key: string, value: string): boolean {
    if (key.length === 0) {
      return false;
    }
    const map = this.variableMap();
    const keyExist = map.has(key);
    if (value.length === 0) {
      map.delete(key);
      this.putBigVariable(key, '');
      this.variable = serializeRssVariableMap(map);
      return keyExist;
    }
    if (value.length < BIG_VARIABLE_THRESHOLD) {
      this.putBigVariable(key, '');
      map.set(key, value);
      this.variable = serializeRssVariableMap(map);
      return true;
    }
    map.delete(key);
    this.putBigVariable(key, value);
    this.variable = serializeRssVariableMap(map);
    return keyExist;
  }

  /** 读单个变量：先 variable JSON，再大变量表，都没有返回 '' */
  getVariable(key: string): string {
    if (key.length === 0) {
      return '';
    }
    const v = this.variableMap().get(key);
    if (v !== undefined) {
      return v;
    }
    return this.getBigVariable(key);
  }

  /** 删单个变量（等价 Kotlin putVariable(key, null)） */
  removeVariable(key: string): boolean {
    if (key.length === 0) {
      return false;
    }
    return this.putVariable(key, '');
  }

  /** 写大变量（KB 级以上）；value 为 '' 表示删除 */
  putBigVariable(key: string, value: string): void {
    if (key.length === 0) {
      return;
    }
    gRssBigVariableStore.putRssVariable(this.origin, this.link, key, value);
  }

  /** 读大变量；没有返回 '' */
  getBigVariable(key: string): string {
    if (key.length === 0) {
      return '';
    }
    return gRssBigVariableStore.getRssVariable(this.origin, this.link, key);
  }

  /** 清掉本篇的全部大变量（文章被删/取消收藏时调） */
  removeBigVariables(): void {
    gRssBigVariableStore.removeRssVariable(this.origin, this.link);
  }
}
