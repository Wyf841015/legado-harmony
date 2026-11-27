/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/BookCastMemory.kt（745 字节）
 * 表：book_cast_memory（DDL 见 data/db/Schema.ets → SQL_CREATE_BOOK_CAST_MEMORY）
 *
 * 本书角色记忆：AI 分配角色跨章节读写的轻量人物档案
 * （主名｜别名/身份｜人物关系｜声音池），**主键 = bookUrl**，只属于本书、不是全局。
 *
 * 用途：把「同一个人的不同称呼」（特工化名、卧底代号、成长年龄阶段等）归并成同一个角色，
 * 避免 AI 因称呼不同而重复建档；分配悬浮窗可直接查看/编辑，AI 跑完一章后自动回写。
 *
 * 差异：
 *   · Kotlin data class + Room @Entity → 普通 class，无参构造 + 字段全默认值
 *   · 主键是 bookUrl（String），没有 id
 *   · Long → number
 *   · memory 是不定形的纯文本（上游就是 String），本层只承载：不规定格式、不做校验，
 *     只提供 isBlank / hasMemory / touch 这类与格式无关的小工具
 *
 * 本文件零 import。
 */

/* ══════════════════════════ JSON 读写工具 ══════════════════════════ */

/** 取字符串字段；缺失/类型不符 → def */
function readStr(o: Record<string, ESObject>, key: string, def: string): string {
  const v = o[key];
  return typeof v === 'string' ? v as string : def;
}

/** 取数值字段（Long 毫秒）；缺失/类型不符 → def */
function readNum(o: Record<string, ESObject>, key: string, def: number): number {
  const v = o[key];
  return typeof v === 'number' ? Math.round(v as number) : def;
}

/* ══════════════════════════ 实体 ══════════════════════════ */

/** 一本书的角色记忆（一行 = 一本书） */
export class BookCastMemory {
  /** 书 URL（主键） */
  bookUrl: string = '';

  /** 记忆正文（纯文本：主名、别名/身份、人物关系、声音池…，格式由 AI 侧约定） */
  memory: string = '';

  /** 更新时间（毫秒）；AI 每次回写都要刷新，用来判断记忆是否落后于最新章节 */
  updatedAt: number = 0;

  /** 记忆是否为空（空行记录等价于「还没建立记忆」） */
  isBlank(): boolean {
    return this.memory.trim().length === 0;
  }

  /** 是否已有可用记忆 */
  hasMemory(): boolean {
    return !this.isBlank();
  }

  /** 记忆是否比给定时间新（判断要不要重新让 AI 归档） */
  isNewerThan(timestamp: number): boolean {
    return this.updatedAt > timestamp;
  }

  /** 写入记忆并刷新 updatedAt（AI 回写、用户编辑都走这里，避免忘刷时间戳） */
  write(memory: string, now: number): void {
    this.memory = memory;
    this.updatedAt = now;
  }

  /** 从 JSON 还原；脏 JSON 返回默认实例 */
  static fromJson(text: string): BookCastMemory {
    const r: BookCastMemory = new BookCastMemory();
    if (text.trim().length === 0) {
      return r;
    }
    try {
      const o = JSON.parse(text) as Record<string, ESObject>;
      if (o === null || o === undefined) {
        return r;
      }
      r.bookUrl = readStr(o, 'bookUrl', r.bookUrl);
      r.memory = readStr(o, 'memory', r.memory);
      r.updatedAt = readNum(o, 'updatedAt', r.updatedAt);
    } catch (e) {
      return new BookCastMemory();
    }
    return r;
  }

  /** 序列化（键顺序 = 字段声明顺序，全部原始值） */
  toJson(): string {
    return JSON.stringify(this);
  }
}
