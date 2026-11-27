/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/Cache.kt（328 B）
 * 差异：
 *   · Room @Entity(tableName = "caches", unique index on `key`) → relationalStore 表 caches
 *     建表 DDL 见 data/db/Schema.ets 的 SQL_CREATE_CACHE：key / value / deadline 三列，字段一一对应
 *   · 主键是业务字段 **key**（不是自增 id），与上游 @PrimaryKey val key 一致
 *   · `key` 是 SQL 关键字，写 SQL 时必须加反引号
 *   · value: String? → string，'' 等价于 null（查不到与存空串在调用侧同义）
 *   · deadline: Long（毫秒）→ number。语义严格对齐 CacheDao：
 *       deadline = 0        → 永不过期
 *       0 < deadline <= now → 已过期（SQL 是 `deadline = 0 or deadline > :now` 才算命中）
 *   · 键名格式沿用上游原文（core/BaseSource.ets 目前手写这些前缀，本类提供 key*() 收敛出处）
 */

/** 表名。与 legado Room @Entity(tableName = "caches") 一致 */
export const CACHE_TABLE: string = 'caches';

/** 永不过期标记（deadline = 0） */
export const CACHE_NEVER_EXPIRE: number = 0;

/** 书源登录头缓存键前缀（CacheDao.deleteSourceVariables 点名要删的四种之一） */
export const CACHE_PREFIX_LOGIN_HEADER: string = 'loginHeader_';
/** 书源登录信息缓存键前缀 */
export const CACHE_PREFIX_USER_INFO: string = 'userInfo_';
/** 书源变量（整份 JSON）缓存键前缀 */
export const CACHE_PREFIX_SOURCE_VARIABLE: string = 'sourceVariable_';
/** 书源单个变量值缓存键前缀：`v_<书源key>_<变量名>` */
export const CACHE_PREFIX_SOURCE_VAR_VALUE: string = 'v_';

/** 通用键值缓存（书源登录态、变量、发现分类等短生命周期数据都落这里） */
export class Cache {
  /** **主键**：缓存键，见 CACHE_PREFIX_* */
  key: string = '';

  /** 缓存值（一律字符串；结构化数据由调用方自行 JSON 序列化） */
  value: string = '';

  /** 过期时间（毫秒时间戳）；CACHE_NEVER_EXPIRE(0) = 永不过期 */
  deadline: number = CACHE_NEVER_EXPIRE;

  /** 是否永不过期 */
  isNeverExpire(): boolean {
    return this.deadline <= CACHE_NEVER_EXPIRE;
  }

  /** 是否已过期（等价于 CacheDao `deadline = 0 or deadline > :now` 的取反） */
  isExpired(nowMs: number): boolean {
    if (this.isNeverExpire()) {
      return false;
    }
    return this.deadline <= nowMs;
  }

  /** 是否仍可用（未过期且值非空） */
  isAlive(nowMs: number): boolean {
    return !this.isExpired(nowMs) && this.value.length > 0;
  }

  /** 主键比较 */
  hasSameKey(other: Cache): boolean {
    return this.key === other.key;
  }

  // ── 键名工厂（上游是手写字符串拼接，这里统一出处） ──

  /** 书源登录头缓存键 */
  static loginHeaderKey(sourceKey: string): string {
    return `${CACHE_PREFIX_LOGIN_HEADER}${sourceKey}`;
  }

  /** 书源登录信息缓存键 */
  static userInfoKey(sourceKey: string): string {
    return `${CACHE_PREFIX_USER_INFO}${sourceKey}`;
  }

  /** 书源变量（整份）缓存键 */
  static sourceVariableKey(sourceKey: string): string {
    return `${CACHE_PREFIX_SOURCE_VARIABLE}${sourceKey}`;
  }

  /** 书源单个变量值缓存键：`v_<书源key>_<变量名>`（CacheDao.deleteSourceVariables 按前缀批量删） */
  static sourceVarValueKey(sourceKey: string, varName: string): string {
    return `${CACHE_PREFIX_SOURCE_VAR_VALUE}${sourceKey}_${varName}`;
  }

  /** 拷贝（全字段都是基本类型/不可变字符串，逐字段复制即为深拷） */
  clone(): Cache {
    const cache = new Cache();
    cache.key = this.key;
    cache.value = this.value;
    cache.deadline = this.deadline;
    return cache;
  }

  /** 序列化成本实体的 JSON（备份导入导出 / 跨页传参用） */
  cacheToJson(): string {
    return JSON.stringify(this);
  }

  /** 解析失败返回 null（旧备份里可能存着损坏/半截 JSON，不该让整个导入失败） */
  static cacheFromJson(json: string): Cache | null {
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
    const cache = new Cache();
    if (typeof obj.key === 'string') {
      cache.key = obj.key as string;
    }
    if (typeof obj.value === 'string') {
      cache.value = obj.value as string;
    }
    if (typeof obj.deadline === 'number') {
      cache.deadline = obj.deadline as number;
    }
    return cache;
  }
}
