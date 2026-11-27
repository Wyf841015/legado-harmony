/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/readRecord/ReadRecordSession.kt
 * 差异：
 *   · Room @Entity(tableName = "readRecordSession")，@PrimaryKey(autoGenerate = true) id: Long
 *     → relationalStore 表 readRecordSession，id 由库自增（插入时置 0 交给库）
 *   · Long → number；Kotlin 计算属性 stableFingerprint/get + 成员函数 matchesBook() → 普通方法
 *   · 顶层 internal const CONTINUOUS_READ_SESSION_GAP_MILLIS → 本文件 export const
 */

/** 相邻两次会话间隔不超过 20 分钟视为「连续阅读」同一个 session */
export const CONTINUOUS_READ_SESSION_GAP_MILLIS: number = 20 * 60 * 1000;

/** 表名，与 legado 保持一致 */
export const READ_RECORD_SESSION_TABLE: string = 'readRecordSession';

/** 会话字段分隔符（U+0001），与 Kotlin 侧 joinToString("\u0001") 保持一致，保证指纹跨端可比 */
export const READ_RECORD_SESSION_KEY_SEPARATOR: string = '\u0001';

/**
 * 单次阅读会话（一次连续阅读的开始/结束区间）。
 *
 * 书架允许书名作者相同的作品共存，而 readRecord 汇总表以 (书名, 作者) 为主键，
 * 因此同一份汇总记录下可能挂着多个副本，必须按 bookUrl 记账让每个副本各自计时。
 * bookUrl 为空串表示「未归属」，只会是迁移之前写入的历史会话：它们按作品维度参与统计，
 * 保证旧时长不丢失，但不计入任何单个副本。
 */
export class ReadRecordSession {
  /** 自增主键（插入时置 0） */
  id: number = 0;

  /** 设备标识 */
  deviceId: string = '';

  /** 书名 */
  bookName: string = '';

  /** 作者 */
  bookAuthor: string = '';

  /** 会话所属书籍副本（Book.bookUrl）；空串 = 未归属的历史会话 */
  bookUrl: string = '';

  /** 本次阅读开始时间（毫秒） */
  startTime: number = 0;

  /** 本次阅读结束时间（毫秒） */
  endTime: number = 0;

  /** 本次阅读结束时所在章节序号（durChapterIndex），用于时间线定位章节标题；不是字数 */
  words: number = 0;

  /** 跨设备稳定身份，不依赖数据库自增行 ID；字段顺序必须与 Kotlin 侧一致 */
  stableFingerprint(): string {
    const parts: string[] = [
      this.deviceId,
      this.bookName,
      this.bookAuthor,
      this.bookUrl,
      `${this.startTime}`,
      `${this.endTime}`,
      `${this.words}`
    ];
    return parts.join(READ_RECORD_SESSION_KEY_SEPARATOR);
  }

  /** 会话是否属于指定书籍副本：副本 URL、书名、作者三者必须全等 */
  matchesBook(url: string, name: string, author: string): boolean {
    return this.bookUrl === url && this.bookName === name && this.bookAuthor === author;
  }

  /** 会话时长（毫秒），时间倒挂或未结束时返回 0 */
  duration(): number {
    const d = this.endTime - this.startTime;
    return d > 0 ? d : 0;
  }

  /**
   * 是否可与 next 合并成同一段连续阅读：
   * 同一副本、同一设备，且 next 开始时间与本次结束时间间隔不超过 20 分钟。
   */
  isContinuousWith(next: ReadRecordSession): boolean {
    if (this.deviceId !== next.deviceId || this.bookUrl !== next.bookUrl) {
      return false;
    }
    const gap = next.startTime - this.endTime;
    return gap >= 0 && gap <= CONTINUOUS_READ_SESSION_GAP_MILLIS;
  }

  /** 浅拷贝（id 归零，便于另存为新会话） */
  copyAsNew(): ReadRecordSession {
    const s = new ReadRecordSession();
    s.id = 0;
    s.deviceId = this.deviceId;
    s.bookName = this.bookName;
    s.bookAuthor = this.bookAuthor;
    s.bookUrl = this.bookUrl;
    s.startTime = this.startTime;
    s.endTime = this.endTime;
    s.words = this.words;
    return s;
  }
}
