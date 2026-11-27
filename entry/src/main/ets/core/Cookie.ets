/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/Cookie.kt（299 B）
 * 差异：
 *   · Room @Entity(tableName = "cookies", unique index on url) → relationalStore 表 cookies
 *     建表 DDL 见 data/db/Schema.ets 的 SQL_CREATE_COOKIE：只有 url / cookie 两列，字段一一对应
 *   · 主键是业务字段 **url**（不是自增 id），与上游 @PrimaryKey var url 一致
 *   · cookie 存整条 Cookie 请求头原文（`k1=v1; k2=v2`）；domain/path/expires 的解析与合并
 *     在 net/CookieStore，本实体只负责持久化两列
 *   · Kotlin data class 的 equals/hashCode 比 url → hasSameKey()
 */

/** 表名。与 legado Room @Entity(tableName = "cookies") 一致 */
export const COOKIE_TABLE: string = 'cookies';

/** 站点 Cookie（按 url 去重覆盖） */
export class Cookie {
  /** **主键**：站点根 URL 或其子域（net/CookieStore.subDomain 的产物） */
  url: string = '';

  /** 整条 Cookie 请求头原文，如 `token=abc; sid=xyz` */
  cookie: string = '';

  /** 是否有实际内容（空串视为无 Cookie，等价于上游「查不到行」） */
  hasCookie(): boolean {
    return this.cookie.trim().length > 0;
  }

  /** 主键比较（等价于 Kotlin data class 的 url 唯一语义） */
  hasSameKey(other: Cookie): boolean {
    return this.url === other.url;
  }

  /** 拷贝（全字段都是基本类型/不可变字符串，逐字段复制即为深拷） */
  clone(): Cookie {
    const cookie = new Cookie();
    cookie.url = this.url;
    cookie.cookie = this.cookie;
    return cookie;
  }

  /** 序列化成本实体的 JSON（备份导入导出 / 跨页传参用） */
  cookieToJson(): string {
    return JSON.stringify(this);
  }

  /** 解析失败返回 null（旧备份里可能存着损坏/半截 JSON，不该让整个导入失败） */
  static cookieFromJson(json: string): Cookie | null {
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
    const cookie = new Cookie();
    if (typeof obj.url === 'string') {
      cookie.url = obj.url as string;
    }
    if (typeof obj.cookie === 'string') {
      cookie.cookie = obj.cookie as string;
    }
    return cookie;
  }
}
