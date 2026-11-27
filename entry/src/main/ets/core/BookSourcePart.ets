/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/BookSourcePart.kt（2568 字节）
 *
 * ⚠️ 上游这里是 **@DatabaseView**，不是 @Entity —— 它没有自己的表：
 *
 *   @DatabaseView("""select bookSourceUrl, bookSourceName, bookSourceGroup, customOrder,
 *                    enabled, enabledExplore, (loginUrl is not null and trim(loginUrl) <> '') hasLoginUrl,
 *                    lastUpdateTime, respondTime, weight,
 *                    (exploreUrl is not null and trim(exploreUrl) <> '') hasExploreUrl
 *                    from book_sources""", viewName = "book_sources_part")
 *
 * 对应的视图 DDL 在 data/db/Schema.ets 的 SQL_CREATE_VIEW_BOOK_SOURCE_PART（book_sources_part，
 * 11 个投影列）——表结构真理源里 **只有视图，没有建表语句**，所以本文件是只读投影（DTO），
 * 不负责任何 CREATE TABLE。写回一律走 BookSource（core/BookSource.ets）落 book_sources 全表。
 *
 * 存在的意义：书源列表页 / 发现页 / 搜索页只需要这 11 列，用整行 33 列的大表会把
 * jsLib、ruleSearch 这类几十 KB 的规则文本一起捞进内存。
 *
 * 差异（逐条对照 Kotlin）：
 *   · Room @DatabaseView + data class → 普通 class，无参构造 + 字段全默认值
 *   · 视图计算列 `(loginUrl is not null and trim(loginUrl) <> '')` 在 SQLite 里产出 0/1 INTEGER，
 *     读出时按 boolean 语义处理（hasLoginUrl / hasExploreUrl）——见 data/dao/BookSourceDao.ets 的 readPart
 *   · bookSourceGroup: String? → string，'' ≡ Kotlin null / 未分组
 *   · addGroup / removeGroup 在 Kotlin 里直接改内存中的对象字段（视图行本身不落库），
 *     本层行为相同：**只改本对象**，持久化必须显式调 BookSourceDao 的 update*Group 方法
 *   · Kotlin getBookSource() 依赖 appDb 全局单例，本层不持有 DAO：
 *     需要回读整行时由调用方注入 BookSourceDao（实体层不 import 其他实体，防循环依赖）
 *   · Kotlin 的 equals/hashCode 只按 bookSourceUrl → 本层 hasSameKey() / keyHash()
 *   · 分组切分正则与 core/BookSource.ets 的 GROUP_SPLIT_REGEX 保持一致（[,，;；]），
 *     本文件不 import 它以守「实体不互相 import」的约定，故本地定义一份
 *   · `xxxToJson()` + `static xxxFromJson()`：跨页传参 / 列表缓存快照
 *
 * 本文件零 import。
 */

/** 视图名（与 data/db/Schema.ets 的 VIEW_BOOK_SOURCE_PART 一致） */
export const BOOK_SOURCE_PART_VIEW: string = 'book_sources_part';

/** 智能排序的默认响应时间（毫秒），上游 respondTime 默认 180000L；与 core/BookSource.ets 同值 */
export const BOOK_SOURCE_PART_DEFAULT_RESPOND_TIME: number = 180000;

/** 分组分隔符（逗号/中文逗号/分号/中文分号），与 core/BookSource.ets 的 GROUP_SPLIT_REGEX 同值 */
const GROUP_SPLIT_REGEX: RegExp = /[,，;；]/;

/** 按分组分隔符切分并去掉空白项 */
function splitNotBlank(text: string): string[] {
  const out: string[] = [];
  const parts: string[] = text.split(GROUP_SPLIT_REGEX);
  for (let i: number = 0; i < parts.length; i++) {
    const s: string = parts[i].trim();
    if (s.length > 0) {
      out.push(s);
    }
  }
  return out;
}

/** 从 JSON 对象里取字符串；缺失/类型不符返回 '' */
function readStr(obj: Record<string, ESObject>, key: string): string {
  const v: ESObject = obj[key];
  return typeof v === 'string' ? v as string : '';
}

/** 取数值；缺失/类型不符返回 def */
function readNum(obj: Record<string, ESObject>, key: string, def: number): number {
  const v: ESObject = obj[key];
  return typeof v === 'number' ? v as number : def;
}

/** 取布尔；缺失/类型不符返回 def（视图计算列可能被读成 0/1，两个都认） */
function readBool(obj: Record<string, ESObject>, key: string, def: boolean): boolean {
  const v: ESObject = obj[key];
  if (typeof v === 'boolean') {
    return v as boolean;
  }
  if (typeof v === 'number') {
    return (v as number) !== 0;
  }
  return def;
}

/**
 * 书源轻量投影（book_sources_part 视图的一行）。只读。
 *
 * 字段顺序与视图 SELECT 列表一致，DAO 反序列化按列名取，不依赖顺序。
 */
export class BookSourcePart {
  /** 地址，包括 http/https（视图里就是唯一键，BookSource 的主键） */
  bookSourceUrl: string = '';

  /** 名称 */
  bookSourceName: string = '';

  /** 分组（逗号/分号分隔）；'' = 未分组（≡ Kotlin null） */
  bookSourceGroup: string = '';

  /** 手动排序编号 */
  customOrder: number = 0;

  /** 是否启用 */
  enabled: boolean = true;

  /** 启用发现（探索） */
  enabledExplore: boolean = true;

  /** 是否有登录地址（视图计算列：loginUrl 非空即 true） */
  hasLoginUrl: boolean = false;

  /** 最后更新时间（毫秒），用于排序 */
  lastUpdateTime: number = 0;

  /** 响应时间（毫秒），用于智能排序；默认 180000 */
  respondTime: number = BOOK_SOURCE_PART_DEFAULT_RESPOND_TIME;

  /** 智能排序权重，越大越优先 */
  weight: number = 0;

  /** 是否有发现地址/规则（视图计算列：exploreUrl 非空即 true） */
  hasExploreUrl: boolean = false;

  // ── 派生 ──

  /** 展示名：有分组拼成 "名称 (分组)"，否则只给名称 */
  getDisPlayNameGroup(): string {
    if (this.bookSourceGroup.trim().length === 0) {
      return this.bookSourceName;
    }
    return `${this.bookSourceName} (${this.bookSourceGroup})`;
  }

  /** 分组列表（按分隔符切开，去空白）；未分组返回空数组 */
  groups(): string[] {
    return splitNotBlank(this.bookSourceGroup);
  }

  /** 是否属于某分组 */
  hasGroup(group: string): boolean {
    const list: string[] = this.groups();
    for (let i: number = 0; i < list.length; i++) {
      if (list[i] === group) {
        return true;
      }
    }
    return false;
  }

  /**
   * 追加分组（去重后按逗号回写 bookSourceGroup）。
   * ⚠️ 只改本对象；视图列不落库，持久化要显式走 BookSourceDao。
   */
  addGroup(groups: string): BookSourcePart {
    if (this.bookSourceGroup.trim().length > 0) {
      const set = new Set<string>();
      const old: string[] = splitNotBlank(this.bookSourceGroup);
      for (let i: number = 0; i < old.length; i++) {
        set.add(old[i]);
      }
      const added: string[] = splitNotBlank(groups);
      for (let i: number = 0; i < added.length; i++) {
        set.add(added[i]);
      }
      this.bookSourceGroup = Array.from(set).join(',');
    }
    if (this.bookSourceGroup.trim().length === 0) {
      this.bookSourceGroup = groups;
    }
    return this;
  }

  /**
   * 移除分组（按逗号回写剩余分组）。
   * ⚠️ 只改本对象，同 addGroup。
   */
  removeGroup(groups: string): BookSourcePart {
    if (this.bookSourceGroup.trim().length > 0) {
      const set = new Set<string>();
      const old: string[] = splitNotBlank(this.bookSourceGroup);
      for (let i: number = 0; i < old.length; i++) {
        set.add(old[i]);
      }
      const removed: string[] = splitNotBlank(groups);
      for (let i: number = 0; i < removed.length; i++) {
        set.delete(removed[i]);
      }
      this.bookSourceGroup = Array.from(set).join(',');
    }
    return this;
  }

  /** 可用于搜索/展示（启用 + 有发现地址），发现页筛选用 */
  isExploreUsable(): boolean {
    return this.enabled && this.enabledExplore && this.hasExploreUrl;
  }

  /**
   * 唯一键判等（Kotlin equals 只看 bookSourceUrl）。
   * 视图行和 BookSource 行共用同一把键，便于把投影结果映射回整行。
   */
  hasSameKey(other: BookSourcePart): boolean {
    return this.bookSourceUrl === other.bookSourceUrl;
  }

  /** 等价于 Kotlin hashCode()：bookSourceUrl 的哈希 */
  keyHash(): number {
    let h: number = 0;
    for (let i: number = 0; i < this.bookSourceUrl.length; i++) {
      h = (h * 31 + this.bookSourceUrl.charCodeAt(i)) | 0;
    }
    return h;
  }

  /** 序列化成本实体的 JSON（列表快照 / 跨页传参） */
  bookSourcePartToJson(): string {
    return JSON.stringify(this);
  }

  /** 解析失败返回 null；缺失字段保留默认值（视图新增列时老 JSON 仍可读） */
  static bookSourcePartFromJson(json: string): BookSourcePart | null {
    if (json.length === 0) {
      return null;
    }
    let obj: Record<string, ESObject>;
    try {
      obj = JSON.parse(json) as Record<string, ESObject>;
    } catch (e) {
      return null;
    }
    if (obj === null || obj === undefined) {
      return null;
    }
    const p = new BookSourcePart();
    p.bookSourceUrl = readStr(obj, 'bookSourceUrl');
    p.bookSourceName = readStr(obj, 'bookSourceName');
    p.bookSourceGroup = readStr(obj, 'bookSourceGroup');
    p.customOrder = readNum(obj, 'customOrder', 0);
    p.enabled = readBool(obj, 'enabled', true);
    p.enabledExplore = readBool(obj, 'enabledExplore', true);
    p.hasLoginUrl = readBool(obj, 'hasLoginUrl', false);
    p.lastUpdateTime = readNum(obj, 'lastUpdateTime', 0);
    p.respondTime = readNum(obj, 'respondTime', BOOK_SOURCE_PART_DEFAULT_RESPOND_TIME);
    p.weight = readNum(obj, 'weight', 0);
    p.hasExploreUrl = readBool(obj, 'hasExploreUrl', false);
    return p;
  }

  /** 批量解析（JSON 数组字符串 → 列表；脏元素跳过，整体脏则空数组） */
  static bookSourcePartListFromJson(json: string): BookSourcePart[] {
    const out: BookSourcePart[] = [];
    if (json.trim().length === 0) {
      return out;
    }
    try {
      const parsed: ESObject = JSON.parse(json) as ESObject;
      if (!Array.isArray(parsed)) {
        return out;
      }
      const items: ESObject[] = parsed as ESObject[];
      for (let i: number = 0; i < items.length; i++) {
        const one: BookSourcePart | null = BookSourcePart.bookSourcePartFromJson(
          JSON.stringify(items[i] as Record<string, ESObject>)
        );
        if (one !== null) {
          out.push(one);
        }
      }
    } catch (e) {
      return out;
    }
    return out;
  }
}
