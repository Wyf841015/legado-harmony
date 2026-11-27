/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/HomepageCustomSet.kt（270 B）
 * 差异：
 *   · Room @Entity(tableName = "homepage_custom_sets") → relationalStore 表 homepage_custom_sets
 *     建表 DDL 见 data/db/Schema.ets 的 SQL_CREATE_HOMEPAGE_CUSTOM_SET：三列，字段与列一一对应
 *   · 主键是 **TEXT 型业务 id**（上游 `@PrimaryKey var id: String`，UUID 或派生串），不是自增 id
 *   · 与 HomepageModule 的关系：HomepageModule.customSetId 指向本表 id（字符串关联，无外键约束）
 *
 * 用途：首页自定义分组的元数据（分组名 + 排序）；成员关系在 homepage_modules.customSetId 上。
 */

/** 表名。与 legado Room @Entity(tableName = "homepage_custom_sets") 一致 */
export const HOMEPAGE_CUSTOM_SET_TABLE: string = 'homepage_custom_sets';

/** 首页自定义集（把模块分组展示） */
export class HomepageCustomSet {
  /** **主键**：自定义集 id */
  id: string = '';

  /** 自定义集名称（首页分组标题） */
  name: string = '';

  /** 排序号，越小越靠前 */
  sortOrder: number = 0;

  /** 展示名：名称为空时给个兜底，避免首页出现空白分组标题 */
  displayName(): string {
    return this.name.trim().length > 0 ? this.name : '未命名分组';
  }

  /** 主键比较（等价于 Kotlin data class 的 id 唯一语义） */
  hasSameKey(other: HomepageCustomSet): boolean {
    return this.id === other.id;
  }

  /** 拷贝（全字段都是基本类型/不可变字符串，逐字段复制即为深拷） */
  clone(): HomepageCustomSet {
    const homepageCustomSet = new HomepageCustomSet();
    homepageCustomSet.id = this.id;
    homepageCustomSet.name = this.name;
    homepageCustomSet.sortOrder = this.sortOrder;
    return homepageCustomSet;
  }

  /** 序列化成本实体的 JSON（备份导入导出 / 跨页传参用） */
  homepageCustomSetToJson(): string {
    return JSON.stringify(this);
  }

  /** 解析失败返回 null（旧备份里可能存着损坏/半截 JSON） */
  static homepageCustomSetFromJson(json: string): HomepageCustomSet | null {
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
    const homepageCustomSet = new HomepageCustomSet();
    if (typeof obj.id === 'string') {
      homepageCustomSet.id = obj.id as string;
    }
    if (typeof obj.name === 'string') {
      homepageCustomSet.name = obj.name as string;
    }
    if (typeof obj.sortOrder === 'number') {
      homepageCustomSet.sortOrder = obj.sortOrder as number;
    }
    return homepageCustomSet;
  }
}
