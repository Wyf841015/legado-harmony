/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/readRecord/ReadRecord.kt
 * 差异：
 *   · Room @Entity(tableName = "readRecord", primaryKeys = ["deviceId", "bookName", "bookAuthor"])
 *     → relationalStore 表 readRecord。**主键是 deviceId + bookName + bookAuthor 三字段联合主键，
 *       不存在自增 id**（这是全项目唯一偏离「主键统一 id」约定的实体，勿擅自加 id）
 *   · Kotlin data class → 普通 class，字段全给默认值（relationalStore 反序列化需要）
 *   · Long → number（毫秒时间戳，远小于 2^53 安全整数上限）
 *   · Kotlin 默认值 System.currentTimeMillis() → Date.now()
 *   · data class 自动生成的 equals/hashCode → 显式 hasSameKey()/primaryKey()（写入 upsert 与去重都靠它）
 */

/** 联合主键拼接分隔符（U+0001），避免书名/作者里出现普通分隔符导致串键 */
export const READ_RECORD_KEY_SEPARATOR: string = '\u0001';

/** 表名，与 legado 保持一致，便于备份互导 */
export const READ_RECORD_TABLE: string = 'readRecord';

/**
 * 阅读记录汇总行：一台设备 × 一本书（书名+作者）一条，只累计总时长与最后阅读时间。
 * 单次会话的明细在 ReadRecordSession，按天汇总在 ReadRecordDetail。
 */
export class ReadRecord {
  /** 设备标识（联合主键 1/3） */
  deviceId: string = '';

  /** 书名（联合主键 2/3） */
  bookName: string = '';

  /** 作者，空串表示未知（联合主键 3/3） */
  bookAuthor: string = '';

  /** 累计阅读时长（毫秒） */
  readTime: number = 0;

  /** 最后一次阅读时间（毫秒） */
  lastRead: number = Date.now();

  /** 联合主键拼接串，Map/Set 去重与 upsert 定位用 */
  primaryKey(): string {
    const parts: string[] = [this.deviceId, this.bookName, this.bookAuthor];
    return parts.join(READ_RECORD_KEY_SEPARATOR);
  }

  /** 三字段是否完全一致（等价于 Kotlin data class 的主键语义比较） */
  hasSameKey(other: ReadRecord): boolean {
    return this.deviceId === other.deviceId
      && this.bookName === other.bookName
      && this.bookAuthor === other.bookAuthor;
  }

  /** 浅拷贝，供 UI 列表做不可变更新 */
  copy(): ReadRecord {
    const r = new ReadRecord();
    r.deviceId = this.deviceId;
    r.bookName = this.bookName;
    r.bookAuthor = this.bookAuthor;
    r.readTime = this.readTime;
    r.lastRead = this.lastRead;
    return r;
  }

  /** 累计时长（分钟，向下取整），阅读统计页展示用 */
  readMinutes(): number {
    return Math.floor(this.readTime / 60000);
  }

  /** 累计时长文本：分钟数 ≥ 60 显示「x小时y分」，否则「y分钟」 */
  readTimeText(): string {
    const minutes = this.readMinutes();
    if (minutes < 60) {
      return `${minutes}分钟`;
    }
    const h = Math.floor(minutes / 60);
    const m = minutes % 60;
    return m === 0 ? `${h}小时` : `${h}小时${m}分`;
  }
}
