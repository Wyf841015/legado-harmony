/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/TagGroupRule.kt（563 字节）
 * 表：tag_group_rules（见 data/db/Schema.ets 的 SQL_CREATE_TAG_GROUP_RULE，4 列，主键 id）
 *
 * 差异：
 *   · Kotlin data class + Room @Entity → 普通 class，无参 + 字段全默认值
 *   · 主键 `id: Long = System.currentTimeMillis()` → `id: number = nextId()`（毫秒时间戳）。
 *     nextId() 额外保证单调递增 —— 同一毫秒内连续新建多条会撞主键（Kotlin 侧就是这样，
 *     后者覆盖前者），这里让后一条顺延 1 ms。
 *   · Kotlin 的 `: SelectableItem`（UI 列表选中态接口）不迁移，理由同 HighlightTagRule.ets
 *   · hashCode/equals 按 id（与 Kotlin 覆写一致）
 *
 * 本文件零 import。
 */

/** 上一条规则占用的 id，用于保证同一毫秒内连续新建时主键不撞 */
let lastIssuedId: number = 0;

/**
 * 取一个新的主键：毫秒时间戳，若与上一条相同（或时钟回拨）则顺延到 lastIssuedId + 1。
 * 见文件头对 Kotlin System.currentTimeMillis() 默认值的差异说明。
 */
function nextId(): number {
  let id = Date.now();
  if (id <= lastIssuedId) {
    id = lastIssuedId + 1;
  }
  lastIssuedId = id;
  return id;
}

/**
 * 书籍分类分组规则：把书籍的分类（kind / customTag）按正则归到自定义分组名下，
 * 阅读器的「分类 → 分组」树就是按本表 order 排出来的。
 */
export class TagGroupRule {
  /** 主键（INTEGER）。毫秒时间戳，新建即取当前时间（同毫秒顺延，见 nextId()） */
  id: number = nextId();

  /** 分类名匹配正则 */
  pattern: string = '';

  /** 归入的分组名（展示用） */
  groupName: string = '';

  /** 分组排序，值小的在前 */
  order: number = 0;

  hashCode(): number {
    // 对应 Kotlin id.hashCode()：Long → number，取低 32 位即可满足「同值同哈希」
    return this.id | 0;
  }

  equals(other: TagGroupRule): boolean {
    return other.id === this.id;
  }
}
