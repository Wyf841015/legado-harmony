/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/HighlightTagRule.kt（604 字节）
 * 表：highlight_tag_rules（见 data/db/Schema.ets 的 SQL_CREATE_HIGHLIGHT_TAG_RULE，5 列，主键 id）
 *
 * 差异：
 *   · Kotlin data class + Room @Entity → 普通 class，无参 + 字段全默认值
 *   · 主键 `id: Long = System.currentTimeMillis()` → `id: number = nextId()`（毫秒时间戳，
 *     double 安全整数范围内不需要 BigInt）。nextId() 在取当前时间戳之外**额外保证单调递增**：
 *     同一毫秒内连续新建多条规则时，Kotlin 侧会撞主键（两条记录同 id、后者覆盖前者），
 *     这里让后一条顺延 1 ms 规避；批量新建/导入时不必再依赖 DAO 层兜底。
 *   · Kotlin 的 `: SelectableItem`（UI 列表选中态接口）不迁移：那是 ui/ 层契约，
 *     实体层不 import 任何 UI 类型，选中态由列表组件自己维护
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

/** 高亮标签规则：把书名/章节名/正文里匹配到的文本当成「标签」，供阅读页角标展示与筛选 */
export class HighlightTagRule {
  /** 主键（INTEGER）。毫秒时间戳，新建即取当前时间（同毫秒顺延，见 nextId()） */
  id: number = nextId();

  /** 标签标题（展示用） */
  title: string = '';

  /** 命中正则 */
  pattern: string = '';

  /** 是否启用 */
  enabled: boolean = true;

  /** 展示排序，值小的在前 */
  order: number = 0;

  hashCode(): number {
    // 对应 Kotlin id.hashCode()：Long → number，取低 32 位即可满足「同值同哈希」
    return this.id | 0;
  }

  equals(other: HighlightTagRule): boolean {
    return other.id === this.id;
  }
}
