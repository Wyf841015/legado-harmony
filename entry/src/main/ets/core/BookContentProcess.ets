/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/BookContentProcess.kt（1956 字节）
 * 表：book_content_processes（见 data/db/Schema.ets 的 SQL_CREATE_BOOK_CONTENT_PROCESS，18 列，主键 id）
 * 索引：bookUrl/chapterIndex/enabled/sortOrder、bookUrl/kind、aiArtifactId
 *
 * 用途：**正文处理流水线条目** —— AI 净化 / AI 改写这类「对正文片段做变换」的规则。
 * 与书签、用户划线（book_marks）互相独立：本表承载 AI 处理，划线/高亮走 BookMarking。
 * 渲染时按 bookUrl + chapterIndex 取 enabled 的行，按 sortOrder 依次套到正文上。
 *
 * 差异（逐条对照 Kotlin）：
 *   · Room @Entity + data class → 普通 class，无参 + 字段全默认值
 *   · `id: String = Uuid.random().toString()` → 上层装配时用 core/BookKnowledge.ets 的 randomUuid()
 *     或由调用方给定；本类默认 '' 并暴露 ensureId()（不在实体层 import 别的实体，防循环依赖）
 *   · 可空 TEXT 列（styleJson / aiArtifactId / sourceContentHash）→ `string`，'' ≡ Kotlin null
 *     （aiArtifactId 走 '' 表示「无关联 AI 产物」，DAO 绑定参数时再转 NULL）
 *   · 可空 INTEGER 列 chapterIndex → 可选字段 `?: number`，undefined ≡ Kotlin null
 *     （null 表示「作用于整本书」，不是第 0 章，用 0 当哨兵会和真实第 0 章混掉）
 *   · anchorJson / actionJson 是**必填** JSON 字符串列：定位信息与动作参数由 domain 层
 *     （TextProcessAnchor / TextProcessAction）序列化后写入，本层只承载不解析
 *     —— 这样实体层不依赖 domain 模型，避免 core → domain 的反向依赖
 *   · Boolean → boolean；Int → number；Kotlin companion 常量 → 导出常量
 *   · `xxxToJson()` + `static xxxFromJson()`：跨页传参 / AI 任务快照
 *
 * 本文件零 import。
 */

// ═══════════════════════ 处理种类（kind 列） ═══════════════════════

/** AI 净化：去广告/去水印/修错别字，不改情节 */
export const BOOK_CONTENT_KIND_AI_CLEAN: string = 'ai_clean';
/** AI 改写：按风格重写片段 */
export const BOOK_CONTENT_KIND_AI_REWRITE: string = 'ai_rewrite';

// —— 以下两个是**合成 kind**，不落库：渲染桥把 book_marks 的启用行转成 BookContentProcess 时，
//    从 styleJson 推导出其中之一，让引擎知道「这是标记、别改文本」。见 BookMarking 注释。
/** 用户划线（合成 kind，不落 book_content_processes） */
export const BOOK_CONTENT_KIND_USER_UNDERLINE: string = 'user_underline';
/** 用户高亮（合成 kind，不落 book_content_processes） */
export const BOOK_CONTENT_KIND_USER_HIGHLIGHT: string = 'user_highlight';

// ═══════════════════════ 处理阶段（stage 列） ═══════════════════════

/** 内容阶段：改文本 */
export const BOOK_CONTENT_STAGE_CONTENT: string = 'content';
/** 样式阶段：只改显示，不动文本 */
export const BOOK_CONTENT_STAGE_STYLE: string = 'style';

// ═══════════════════════ 作用目标（target 列） ═══════════════════════

/** 选区（anchorJson 给出起止） */
export const BOOK_CONTENT_TARGET_SELECTION: string = 'selection';
/** 整段 */
export const BOOK_CONTENT_TARGET_PARAGRAPH: string = 'paragraph';
/** 整章 */
export const BOOK_CONTENT_TARGET_CHAPTER: string = 'chapter';

// ═══════════════════════ 来源（source 列） ═══════════════════════

export const BOOK_CONTENT_SOURCE_USER: string = 'user';
export const BOOK_CONTENT_SOURCE_AI: string = 'ai';

// ═══════════════════════ 状态（status 列） ═══════════════════════

/** 草稿：AI 生成完还没确认，不参与渲染 */
export const BOOK_CONTENT_STATUS_DRAFT: number = 0;
/** 生效 */
export const BOOK_CONTENT_STATUS_ACTIVE: number = 1;
/** 用户停用 */
export const BOOK_CONTENT_STATUS_DISABLED: number = 2;
/** 软删除 */
export const BOOK_CONTENT_STATUS_DELETED: number = 3;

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
 * 一条正文处理规则（AI 净化 / AI 改写）。
 */
export class BookContentProcess {
  /** 主键（uuid 字符串） */
  id: string = '';

  /** 所属书（Book.bookUrl） */
  bookUrl: string = '';

  /** 章序号；undefined = 作用于整本书（≡ Kotlin null） */
  chapterIndex?: number;

  /** 处理种类，见 BOOK_CONTENT_KIND_*（或合成的 user_*） */
  kind: string = '';

  /** 处理阶段，见 BOOK_CONTENT_STAGE_* */
  stage: string = BOOK_CONTENT_STAGE_CONTENT;

  /** 作用目标，见 BOOK_CONTENT_TARGET_* */
  target: string = BOOK_CONTENT_TARGET_SELECTION;

  /** 定位 JSON（domain 层 TextProcessAnchor 序列化结果，必填） */
  anchorJson: string = '';

  /** 动作 JSON（处理参数/替换内容，必填） */
  actionJson: string = '';

  /** 样式 JSON（TextProcessStyle 序列化结果）；'' = 无样式（≡ Kotlin null） */
  styleJson: string = '';

  /** 来源，见 BOOK_CONTENT_SOURCE_* */
  source: string = BOOK_CONTENT_SOURCE_USER;

  /** 关联的 AI 产物 id；'' = 非 AI 来源（≡ Kotlin null） */
  aiArtifactId: string = '';

  /** 生成时的源正文哈希，用于判断正文变了要重跑；'' = 未记录（≡ Kotlin null） */
  sourceContentHash: string = '';

  /** 是否启用（false 的行保留但不套用） */
  enabled: boolean = true;

  /** 同章内的套用顺序，小的先跑 */
  sortOrder: number = 0;

  /** 状态，见 BOOK_CONTENT_STATUS_* */
  status: number = BOOK_CONTENT_STATUS_ACTIVE;

  /** 数据版本 */
  schemaVersion: number = 1;

  /** 创建时间（毫秒） */
  createdAt: number = 0;

  /** 更新时间（毫秒） */
  updatedAt: number = 0;

  /** 主键为空时补一个（装配层写完就该有 id，这里兜底防脏行） */
  ensureId(idIfEmpty: string): void {
    if (this.id.length === 0) {
      this.id = idIfEmpty;
    }
  }

  /** 是否作用于整本书（无章锚点） */
  isBookWide(): boolean {
    return this.chapterIndex === undefined;
  }

  /** 是否该套用到指定的章 */
  appliesToChapter(chapterIndex: number): boolean {
    return this.chapterIndex === undefined || this.chapterIndex === chapterIndex;
  }

  /** 是否真会参与渲染（启用 + 未删） */
  isEffective(): boolean {
    return this.enabled && this.status === BOOK_CONTENT_STATUS_ACTIVE;
  }

  /** 是否是合成 kind（用户划线/高亮，来自 book_marks，不落本表） */
  isSyntheticUserMark(): boolean {
    return this.kind === BOOK_CONTENT_KIND_USER_UNDERLINE
      || this.kind === BOOK_CONTENT_KIND_USER_HIGHLIGHT;
  }

  /** 是否有样式 */
  hasStyle(): boolean {
    return this.styleJson.length > 0;
  }

  /** 序列化成本实体的 JSON */
  bookContentProcessToJson(): string {
    return JSON.stringify(this);
  }

  /** 解析失败返回 null；缺失字段保留默认值 */
  static bookContentProcessFromJson(json: string): BookContentProcess | null {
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
    const p = new BookContentProcess();
    p.id = readStr(obj, 'id');
    p.bookUrl = readStr(obj, 'bookUrl');
    p.chapterIndex = readOptNum(obj, 'chapterIndex');
    p.kind = readStr(obj, 'kind');
    p.stage = readStr(obj, 'stage');
    p.target = readStr(obj, 'target');
    p.anchorJson = readStr(obj, 'anchorJson');
    p.actionJson = readStr(obj, 'actionJson');
    p.styleJson = readStr(obj, 'styleJson');
    p.source = readStr(obj, 'source');
    p.aiArtifactId = readStr(obj, 'aiArtifactId');
    p.sourceContentHash = readStr(obj, 'sourceContentHash');
    p.enabled = readBool(obj, 'enabled', true);
    p.sortOrder = readNum(obj, 'sortOrder', 0);
    p.status = readNum(obj, 'status', BOOK_CONTENT_STATUS_ACTIVE);
    p.schemaVersion = readNum(obj, 'schemaVersion', 1);
    p.createdAt = readNum(obj, 'createdAt', 0);
    p.updatedAt = readNum(obj, 'updatedAt', 0);
    return p;
  }

  /** 批量解析（JSON 数组字符串 → 列表；脏元素跳过，整体脏则空数组） */
  static bookContentProcessListFromJson(json: string): BookContentProcess[] {
    const out: BookContentProcess[] = [];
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
        const one: BookContentProcess | null = BookContentProcess.bookContentProcessFromJson(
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
