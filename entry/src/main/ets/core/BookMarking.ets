/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/BookMarking.kt（1923 字节）
 * 表：book_marks（见 data/db/Schema.ets 的 SQL_CREATE_BOOK_MARKING，12 列，主键 id）
 * 索引：bookUrl/chapterIndex
 *
 * 用途：用户划线/高亮笔记（标记）。与书签、AI 正文处理完全独立：
 *   · 书签（bookmarks）只做页面导航，不产生视觉标记；
 *   · AI 改写/净化走 book_content_processes；
 *   · 本表只承载**用户**划线/高亮。
 *
 * 渲染链路：anchorJson 复用 domain 层 TextProcessAnchor 做章内定位，styleJson 复用
 * TextProcessStyle 存线段/颜色，note 是用户备注。渲染时由内容处理器把启用行转成**合成**
 * BookContentProcess（kind = BOOK_CONTENT_KIND_USER_UNDERLINE / USER_HIGHLIGHT，
 * 两个常量定义在 core/BookContentProcess.ets），混进现有渲染管线，
 * 版面层无需感知本表的存在。
 *
 * 差异（逐条对照 Kotlin）：
 *   · Room @Entity + data class → 普通 class，无参 + 字段全默认值
 *   · 没有 kind 列：**样式即类型**（单实线/波浪线/虚线/背景色/字体色全由 styleJson 表达），
 *     合成 kind 由渲染桥按 styleJson 推导 —— 所以本类也不提供 kind 字段，
 *     需要 kind 时用 renderKind 由调用方传入或走渲染桥
 *   · 可空 TEXT 列 styleJson → `string`，'' ≡ Kotlin null（= 无样式，只有下划线默认描边）
 *   · 可空 INTEGER 列 chapterIndex → 可选字段 `?: number`，undefined ≡ Kotlin null
 *     （跨章笔记/锚点自带章号时留空）
 *   · anchorJson 必填：定位信息由 domain 层序列化写入，本层只承载不解析（实体不依赖 domain）
 *   · ColumnInfo(defaultValue = "") 的 bookName / bookAuthor → 普通 string 默认 ''
 *   · `xxxToJson()` + `static xxxFromJson()`：跨页传参 / 笔记导出
 *
 * 本文件零 import。
 */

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

/** 取可空数值列；缺失/类型不符返回 undefined（≡ Kotlin null） */
function readOptNum(obj: Record<string, ESObject>, key: string): number | undefined {
  const v: ESObject = obj[key];
  return typeof v === 'number' ? v as number : undefined;
}

/** 取布尔；缺失/类型不符返回 def */
function readBool(obj: Record<string, ESObject>, key: string, def: boolean): boolean {
  const v: ESObject = obj[key];
  return typeof v === 'boolean' ? v as boolean : def;
}

/**
 * 用户划线/高亮笔记。
 *
 * book_marks 与书签一样认「书名 + 作者」跨源关联：换源后笔记仍可见可管理，
 * bookUrl 只表示「创建时的源指纹」，用于跳转时校验是否同源。
 */
export class BookMarking {
  /** 主键（uuid 字符串） */
  id: string = '';

  /** 创建时的源（源指纹）：跳转校验用 */
  bookUrl: string = '';

  /** 跨源关联键：与 bookmarks 一致，书名（列默认 ''） */
  bookName: string = '';

  /** 跨源关联键：作者（列默认 ''） */
  bookAuthor: string = '';

  /** 章序号；undefined = 未绑定到具体章（≡ Kotlin null） */
  chapterIndex?: number;

  /** 章内定位 JSON（domain 层 TextProcessAnchor 序列化结果，必填） */
  anchorJson: string = '';

  /** 样式 JSON（TextProcessStyle 序列化结果）；'' = 无自定义样式（≡ Kotlin null） */
  styleJson: string = '';

  /** 用户备注（'' = 只划线不写字） */
  note: string = '';

  /** 章节标题（book_marks 无 toc 外键，故冗余存储；目录 Sheet 的笔记页展示用） */
  chapterName: string = '';

  /** 是否启用（false 的行保留但不渲染） */
  enabled: boolean = true;

  /** 创建时间（毫秒） */
  createdAt: number = 0;

  /** 更新时间（毫秒） */
  updatedAt: number = 0;

  /** 是否带用户备注（只划线时为 false） */
  hasNote(): boolean {
    return this.note.trim().length > 0;
  }

  /** 是否有自定义样式（没有则按默认下划线渲染） */
  hasStyle(): boolean {
    return this.styleJson.length > 0;
  }

  /** 是否绑定到具体章 */
  hasChapter(): boolean {
    return this.chapterIndex !== undefined;
  }

  /** 是否该渲染（启用才渲染；软删除语义由 DAO 层直接删行实现） */
  isRenderable(): boolean {
    return this.enabled;
  }

  /**
   * 跨源关联是否命中同一本书（书名 + 作者）。
   * 两侧 bookName 都为空时不认（老数据），避免把不同书误并到一起。
   */
  isSameBookByMeta(other: BookMarking): boolean {
    if (this.bookName.length === 0 || other.bookName.length === 0) {
      return false;
    }
    return this.bookName === other.bookName && this.bookAuthor === other.bookAuthor;
  }

  /** 序列化成本实体的 JSON */
  bookMarkingToJson(): string {
    return JSON.stringify(this);
  }

  /** 解析失败返回 null；缺失字段保留默认值 */
  static bookMarkingFromJson(json: string): BookMarking | null {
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
    const m = new BookMarking();
    m.id = readStr(obj, 'id');
    m.bookUrl = readStr(obj, 'bookUrl');
    m.bookName = readStr(obj, 'bookName');
    m.bookAuthor = readStr(obj, 'bookAuthor');
    m.chapterIndex = readOptNum(obj, 'chapterIndex');
    m.anchorJson = readStr(obj, 'anchorJson');
    m.styleJson = readStr(obj, 'styleJson');
    m.note = readStr(obj, 'note');
    m.chapterName = readStr(obj, 'chapterName');
    m.enabled = readBool(obj, 'enabled', true);
    m.createdAt = readNum(obj, 'createdAt', 0);
    m.updatedAt = readNum(obj, 'updatedAt', 0);
    return m;
  }

  /** 批量解析（JSON 数组字符串 → 列表；脏元素跳过，整体脏则空数组） */
  static bookMarkingListFromJson(json: string): BookMarking[] {
    const out: BookMarking[] = [];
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
        const one: BookMarking | null = BookMarking.bookMarkingFromJson(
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
