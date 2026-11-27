/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/HomepageModule.kt（709 B）
 * 差异：
 *   · Room @Entity(tableName = "homepage_modules") → relationalStore 表 homepage_modules
 *     建表 DDL 见 data/db/Schema.ets 的 SQL_CREATE_HOMEPAGE_MODULE：16 列，字段与列**逐列对应**
 *   · 主键是 **TEXT 型业务 id**（不是自增 id，也不是数字）：上游 `@PrimaryKey var id: String`，
 *     由「书源 URL + moduleKey」派生的稳定串或用户自定义模块的 UUID 充当
 *   · 上游 8 个 `String?` 列（args / layoutConfig / url / customSetId / customTitle /
 *     customSetTitle / sourceJsonHash）→ 一律 string，'' 等价于 null
 *   · args / layoutConfig 是 **JSON 文本列**（不是嵌套对象）：沿用 core/Book.ets 里 ReadConfig 的处理方式，
 *     原样存字符串；需要动态键值时用 argsMap() 取（ArkTS 禁动态属性，Map 是唯一合法出口）
 *   · isEnabled / isUserCreated → 布尔列（Room INTEGER 0/1）
 *   · syncedAt 是毫秒时间戳（上游 Long）
 *
 * 用途：首页「书源模块」配置表。用户调整顺序/标题/所属自定义集都写这张表，
 * 与书源的 moduleKey 一一对应；sourceJsonHash 记录同步时的书源 JSON 指纹，用于判断书源变了要不要重算。
 */

/** 表名。与 legado Room @Entity(tableName = "homepage_modules") 一致 */
export const HOMEPAGE_MODULE_TABLE: string = 'homepage_modules';

/** 首页模块配置 */
export class HomepageModule {
  /** **主键**：模块稳定 id（书源派生串 或 用户模块 UUID） */
  id: string = '';

  /** 来源书源 URL；用户自建模块为空串 */
  sourceUrl: string = '';

  /** 书源内模块键（同一书源内唯一） */
  moduleKey: string = '';

  /** 模块类型（如 'discover' / 'rank' / 'custom'，由 UI 层解释） */
  type: string = '';

  /** 书源给的标题 */
  title: string = '';

  /** 模块参数（JSON 文本列）；'' 等价于上游 null */
  args: string = '';

  /** 布局配置（JSON 文本列，含嵌套结构，UI 层自行解析）；'' 等价于上游 null */
  layoutConfig: string = '';

  /** 模块直达 URL；'' 等价于上游 null */
  url: string = '';

  /** 是否在首页显示 */
  isEnabled: boolean = true;

  /** 首页排序号，越小越靠前 */
  sortOrder: number = 0;

  /** 所属自定义集 id（HomepageCustomSet.id）；'' 等价于上游 null = 不属于任何自定义集 */
  customSetId: string = '';

  /** 是否是用户自建模块（书源里没有） */
  isUserCreated: boolean = false;

  /** 用户改过的标题；'' 等价于上游 null = 用书源标题 */
  customTitle: string = '';

  /** 用户改过的自定义集名；'' 等价于上游 null */
  customSetTitle: string = '';

  /** 同步时书源 JSON 的指纹（书源变了要不要重算模块靠它）；'' 等价于上游 null */
  sourceJsonHash: string = '';

  /** 最后同步时间（毫秒）；0 = 从未同步 */
  syncedAt: number = 0;

  // ── 派生访问 ──

  /** 展示标题：用户改过的优先 */
  displayTitle(): string {
    return this.customTitle.length > 0 ? this.customTitle : this.title;
  }

  /** 是否属于某个自定义集 */
  hasCustomSet(): boolean {
    return this.customSetId.length > 0;
  }

  /** 是否来自书源（非用户自建） */
  isFromSource(): boolean {
    return !this.isUserCreated && this.sourceUrl.length > 0;
  }

  /**
   * 解析 args 列（扁平 JSON 对象）成 Map。
   * ArkTS 禁止动态属性，动态键值只能走 Map；非字符串的标量值统一转成字符串。
   * 解析失败 / 空串 → 返回空 Map（不抛异常）。
   */
  argsMap(): Map<string, string> {
    const out = new Map<string, string>();
    if (this.args.length === 0) {
      return out;
    }
    let obj: Record<string, ESObject>;
    try {
      obj = JSON.parse(this.args) as Record<string, ESObject>;
    } catch (e) {
      return out;
    }
    if (obj === null || obj === undefined) {
      return out;
    }
    const keys: string[] = Object.keys(obj);
    for (let i = 0; i < keys.length; i++) {
      const k: string = keys[i];
      const v: ESObject = obj[k];
      if (typeof v === 'string') {
        out.set(k, v as string);
      } else if (typeof v === 'number') {
        out.set(k, String(v as number));
      } else if (typeof v === 'boolean') {
        out.set(k, (v as boolean) ? 'true' : 'false');
      }
    }
    return out;
  }

  /** 拷贝（全字段都是基本类型/不可变字符串，逐字段复制即为深拷） */
  clone(): HomepageModule {
    const homepageModule = new HomepageModule();
    homepageModule.id = this.id;
    homepageModule.sourceUrl = this.sourceUrl;
    homepageModule.moduleKey = this.moduleKey;
    homepageModule.type = this.type;
    homepageModule.title = this.title;
    homepageModule.args = this.args;
    homepageModule.layoutConfig = this.layoutConfig;
    homepageModule.url = this.url;
    homepageModule.isEnabled = this.isEnabled;
    homepageModule.sortOrder = this.sortOrder;
    homepageModule.customSetId = this.customSetId;
    homepageModule.isUserCreated = this.isUserCreated;
    homepageModule.customTitle = this.customTitle;
    homepageModule.customSetTitle = this.customSetTitle;
    homepageModule.sourceJsonHash = this.sourceJsonHash;
    homepageModule.syncedAt = this.syncedAt;
    return homepageModule;
  }

  /** 序列化成本实体的 JSON（备份导入导出 / 跨页传参用） */
  homepageModuleToJson(): string {
    return JSON.stringify(this);
  }

  /** 解析失败返回 null（旧备份里可能存着损坏/半截 JSON） */
  static homepageModuleFromJson(json: string): HomepageModule | null {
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
    const homepageModule = new HomepageModule();
    if (typeof obj.id === 'string') {
      homepageModule.id = obj.id as string;
    }
    if (typeof obj.sourceUrl === 'string') {
      homepageModule.sourceUrl = obj.sourceUrl as string;
    }
    if (typeof obj.moduleKey === 'string') {
      homepageModule.moduleKey = obj.moduleKey as string;
    }
    if (typeof obj.type === 'string') {
      homepageModule.type = obj.type as string;
    }
    if (typeof obj.title === 'string') {
      homepageModule.title = obj.title as string;
    }
    if (typeof obj.args === 'string') {
      homepageModule.args = obj.args as string;
    }
    if (typeof obj.layoutConfig === 'string') {
      homepageModule.layoutConfig = obj.layoutConfig as string;
    }
    if (typeof obj.url === 'string') {
      homepageModule.url = obj.url as string;
    }
    if (typeof obj.isEnabled === 'boolean') {
      homepageModule.isEnabled = obj.isEnabled as boolean;
    }
    if (typeof obj.sortOrder === 'number') {
      homepageModule.sortOrder = obj.sortOrder as number;
    }
    if (typeof obj.customSetId === 'string') {
      homepageModule.customSetId = obj.customSetId as string;
    }
    if (typeof obj.isUserCreated === 'boolean') {
      homepageModule.isUserCreated = obj.isUserCreated as boolean;
    }
    if (typeof obj.customTitle === 'string') {
      homepageModule.customTitle = obj.customTitle as string;
    }
    if (typeof obj.customSetTitle === 'string') {
      homepageModule.customSetTitle = obj.customSetTitle as string;
    }
    if (typeof obj.sourceJsonHash === 'string') {
      homepageModule.sourceJsonHash = obj.sourceJsonHash as string;
    }
    if (typeof obj.syncedAt === 'number') {
      homepageModule.syncedAt = obj.syncedAt as number;
    }
    return homepageModule;
  }
}
