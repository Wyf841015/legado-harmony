/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/Server.kt（1254 字节）
 * 表：servers（见 data/db/Schema.ets 的 SQL_CREATE_SERVER，5 列，主键 id）
 *
 * 用途：同步用的服务器条目（目前只有 WebDAV 一种 type）。配置内容整体存成 JSON 字符串列 config，
 * 由 getWebDavConfig() 解析成强类型对象。
 *
 * 差异（逐条对照 Kotlin）：
 *   · Room @Entity + @Parcelize data class → 普通 class，无参 + 字段全默认值（ArkTS 无 parcelize）
 *   · 主键 `id: Long = System.currentTimeMillis()` → `id: number = 0`，由调用方 ensureId(now) 补；
 *     实体层不读系统时间（无参构造 + 纯函数，方便测试）
 *   · `type: TYPE`（Kotlin enum，Room 以 TEXT 存枚举名）→ 导出的字符串常量 SERVER_TYPE_*，
 *     列里真正的值就是 'WEBDAV'（写 enum 会逼 DAO 层每处都做 number↔string 转换，
 *     而这一列在 schema 里就是 TEXT）
 *   · `config: String?`（JSON 文本）→ `string`，'' ≡ Kotlin null（= 还没配置）
 *   · Kotlin `getConfigJsonObject()` 返回 org.json.JSONObject → 这里返回
 *     `Record<string, ESObject> | null`（ArkTS 无 org.json；解析失败返回 null，不抛）
 *   · Kotlin 内嵌 `WebDavConfig` 的字段名**保持上游 JSON 键不变**（url / username / password），
 *     这样才能直接吃 legado 导出的备份 JSON。注意它与 backup/BackupManager.ets 里的
 *     WebDavConfig（baseUrl / remoteDir / 超时）**不是同一个类型**：那个是运行期客户端配置，
 *     本文件这个是**落库的原始配置**，两者由同步层做转换
 *   · Kotlin equals/hashCode 只按 id → 本层 hasSameKey() / keyHash()
 *   · `xxxToJson()` + `static xxxFromJson()`：备份导出 / 跨页传参
 *
 * 本文件零 import。
 */

/** 服务器类型：WebDAV（servers.type 列的合法值，目前只有这一个） */
export const SERVER_TYPE_WEBDAV: string = 'WEBDAV';

/** 全部合法 type（UI 下拉与校验用） */
export const ALL_SERVER_TYPES: string[] = [SERVER_TYPE_WEBDAV];

// ─────────────────────────── 嵌套配置（servers.config 列的 JSON 结构） ───────────────────────────

/**
 * WebDAV 配置，对应 Kotlin `Server.WebDavConfig`。
 * 字段名即 config 列里的 JSON 键，与 legado 备份格式逐字一致，**不要改名**。
 */
export interface ServerWebDavConfig {
  /** 服务地址（含路径），如 https://dav.jianguoyun.com/dav/ */
  url: string;
  username: string;
  password: string;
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

/**
 * 同步服务器条目。
 */
export class Server {
  /** 主键（上游默认当前毫秒时间戳；这里默认 0，写入前调 ensureId） */
  id: number = 0;

  /** 展示名 */
  name: string = '';

  /** 类型，见 SERVER_TYPE_*（列类型 TEXT） */
  type: string = SERVER_TYPE_WEBDAV;

  /** 配置 JSON 文本；'' = 未配置（≡ Kotlin null） */
  config: string = '';

  /** 手动排序号，小的在前 */
  sortNumber: number = 0;

  /** 主键为空时用给定时间戳补上（等价 Kotlin 默认值 System.currentTimeMillis()） */
  ensureId(nowMillis: number): void {
    if (this.id === 0) {
      this.id = nowMillis;
    }
  }

  /** 是否已填配置 */
  hasConfig(): boolean {
    return this.config.trim().length > 0;
  }

  /**
   * config 列解析成对象；空串 / 脏 JSON / 非对象 → null（对应 Kotlin getConfigJsonObject()）
   */
  getConfigJsonObject(): Record<string, ESObject> | null {
    if (!this.hasConfig()) {
      return null;
    }
    try {
      const parsed: ESObject = JSON.parse(this.config) as ESObject;
      if (parsed === null || parsed === undefined) {
        return null;
      }
      const obj = parsed as Record<string, ESObject>;
      return obj;
    } catch (e) {
      return null;
    }
  }

  /**
   * 解析 WebDAV 配置；非 WebDAV 类型、未配置、JSON 不合法一律返回 null
   * （对应 Kotlin `if (type == TYPE.WEBDAV) GSON.fromJsonObject<WebDavConfig>(config) else null`）。
   */
  getWebDavConfig(): ServerWebDavConfig | null {
    if (this.type !== SERVER_TYPE_WEBDAV) {
      return null;
    }
    const obj: Record<string, ESObject> | null = this.getConfigJsonObject();
    if (obj === null) {
      return null;
    }
    const cfg: ServerWebDavConfig = {
      url: readStr(obj, 'url'),
      username: readStr(obj, 'username'),
      password: readStr(obj, 'password')
    };
    return cfg;
  }

  /** 写入 WebDAV 配置（键名与上游 JSON 一致） */
  setWebDavConfig(cfg: ServerWebDavConfig): void {
    const obj: ServerWebDavConfig = {
      url: cfg.url,
      username: cfg.username,
      password: cfg.password
    };
    this.config = JSON.stringify(obj);
  }

  /** 配置是否可用（有 url + 用户名；密码可空，少数 WebDAV 允许匿名读） */
  isConfigured(): boolean {
    const cfg: ServerWebDavConfig | null = this.getWebDavConfig();
    if (cfg === null) {
      return false;
    }
    return cfg.url.trim().length > 0 && cfg.username.length > 0;
  }

  /** 主键判等（Kotlin equals 只看 id） */
  hasSameKey(other: Server): boolean {
    return this.id === other.id;
  }

  /** 等价 Kotlin hashCode()：Long.hashCode() = id xor (id ushr 32) */
  keyHash(): number {
    const low: number = this.id % 4294967296;
    const high: number = Math.floor(this.id / 4294967296);
    return (low ^ high) | 0;
  }

  /** 序列化成本实体的 JSON */
  serverToJson(): string {
    return JSON.stringify(this);
  }

  /** 解析失败返回 null；缺失字段保留默认值 */
  static serverFromJson(json: string): Server | null {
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
    const s = new Server();
    s.id = readNum(obj, 'id', 0);
    s.name = readStr(obj, 'name');
    s.type = readStr(obj, 'type');
    s.config = readStr(obj, 'config');
    s.sortNumber = readNum(obj, 'sortNumber', 0);
    return s;
  }

  /** 批量解析（JSON 数组字符串 → 列表；脏元素跳过，整体脏则空数组） */
  static serverListFromJson(json: string): Server[] {
    const out: Server[] = [];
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
        const one: Server | null = Server.serverFromJson(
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
