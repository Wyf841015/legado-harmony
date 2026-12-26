/**
 * 划线/高亮/笔记 ViewModel（GAP-P0-03）
 *
 * 对照上游：
 *   · `domain/usecase/SaveMarkingUseCase.kt`  —— 保存 / 去重 / 更新
 *   · `ui/book/read/MarkingSheet.kt`           —— 编辑面板（本 VM 提供数据与动作）
 *   · `ui/book/read/MarkingDelegate.kt`        —— 渲染范围解析
 *
 * ── 职责边界 ──
 *   · 纯逻辑（锚点定位、样式互推、去重键、区间解析）全在 `core/MarkingModels.ets`，有 133 条断言
 *   · 本文件只做：拼装锚点（含 MD5）、调 DAO、维护 @Observed 状态、把结果摊平成 UI 要的形状
 *   · 页面（MarkingSheet）只做渲染与事件转发
 *
 * ── 为什么保存要走「先查后写」而不是直接 insert ──
 * 用户很可能对同一句话反复调整颜色/备注。直接 insert 会攒出一堆重叠标记，
 * 渲染时互相覆盖，用户还删不干净。所以按「书名+作者+章节+位置+规范化文本」查重，
 * 命中就更新原行（保留 id 与 createdAt），不新增。
 */

import { relationalStore } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { pushAnnotations as syncPushAnnotations, pullAnnotations as syncPullAnnotations,
  shouldAdoptProgress } from '../sync/SyncManager';
import { DbProvider } from '../data/db/DbProvider';
import { BookMarkingDao } from '../data/dao/BookMarkingDao';
import { BookMarking } from '../core/BookMarking';
import { md5Hex } from '../core/BookChapter';
import {
  TextProcessAnchor, TextProcessStyle, AnchorRange, MarkingSpan, MarkingInput,
  MARK_SOLID, MARKING_EFFECTS, MARKING_DEFAULT_COLOR,
  effectToStyle, effectFromStyle, styleDisplayColor,
  normalizeProcessText, normalizeForDedup,
  resolveAnchorRange, resolveMarkingSpans, countResolvable,
  serializeAnchor, serializeStyle, parseAnchor, parseStyle,
  anchorDedupKey, markingDedupKey,
} from '../core/MarkingModels';

/** 空列表提示 */
export const MARKING_EMPTY_TEXT: string = '这本书还没有划线和笔记';

/** 章节名兜底 */
const UNKNOWN_CHAPTER: string = '未知章节';

/** 列表里的一行（页面直接 ForEach 它，避免在 build() 里做解析） */
export class MarkingRow {
  /** 标记 id */
  id: string = '';
  /** 选中文本（已截断到合理长度，用于列表展示） */
  text: string = '';
  /** 完整选中文本（点开编辑时用） */
  fullText: string = '';
  /** 备注 */
  note: string = '';
  /** 章节名 */
  chapterName: string = '';
  /** 章节序号 */
  chapterIndex: number = 0;
  /** 章内位置 */
  chapterPosition: number = 0;
  /** 该条在列表里显示的色块颜色 */
  displayColor: number = MARKING_DEFAULT_COLOR;
  /** 效果名（solid/wave/...） */
  effect: string = MARK_SOLID;
  /** 是否有备注（区分「划线」与「笔记」两类条目） */
  hasNote: boolean = false;
  /** 是否启用 */
  enabled: boolean = true;
  /** 创建时间 */
  createdAt: number = 0;
}

/** 列表展示用的文本截断长度 */
const ROW_TEXT_MAX: number = 60;

function truncate(text: string, max: number): string {
  if (text.length <= max) {
    return text;
  }
  return text.substring(0, max) + '…';
}

function reasonOf(raw: Object): string {
  if (raw instanceof Error) {
    return (raw as Error).message;
  }
  return String(raw);
}

/** 生成 id：时间戳 + 随机后缀。不引 uuid 库，避免多一个依赖 */
function newMarkId(now: number): string {
  const rand: number = Math.floor(Math.random() * 0x100000000);
  return `${now.toString(36)}-${rand.toString(36)}`;
}

@Observed
export class MarkingViewModel {
  private dao: BookMarkingDao | null = null;

  /* ── 当前上下文 ── */
  bookName: string = '';
  bookAuthor: string = '';
  bookUrl: string = '';

  /* ── 当前章 ── */
  chapterIndex: number = 0;
  chapterName: string = '';

  /* ── 数据 ── */
  marks: BookMarking[] = [];
  rows: MarkingRow[] = [];
  spans: MarkingSpan[] = [];

  /* ── 状态 ── */
  isLoading: boolean = false;
  loadError: string = '';
  loadedOnce: boolean = false;
  lastMessage: string = '';
  /** 本章因正文变更而定位不到标记的条数（UI 提示用） */
  unresolvableCount: number = 0;

  /* ── 编辑态 ── */
  /** 正在编辑的标记 id；空串 = 新建 */
  editingId: string = '';
  /** 编辑中的备注 */
  editingNote: string = '';
  /** 编辑中选中的效果 */
  selectedEffect: string = MARK_SOLID;
  /** 编辑中选中的颜色 */
  selectedColor: number = MARKING_DEFAULT_COLOR;
  /** 编辑中的选中文本 */
  editingText: string = '';
  /** 编辑时的章内位置 */
  editingPosition: number = 0;
  /** 前文/后文片段（消歧用） */
  editingContextBefore: string = '';
  editingContextAfter: string = '';

  /* ── 统计 ── */
  totalCount: number = 0;
  noteCount: number = 0;
  isEmpty: boolean = false;
  emptyText: string = MARKING_EMPTY_TEXT;

  constructor(dao: BookMarkingDao | null) {
    this.dao = dao;
  }

  static async create(): Promise<MarkingViewModel> {
    const store: relationalStore.RdbStore = await DbProvider.awaitStore();
    return new MarkingViewModel(new BookMarkingDao(store));
  }

  private requireDao(): BookMarkingDao {
    if (this.dao === null) {
      throw new Error('MARKING_NO_DAO: 未注入 BookMarkingDao');
    }
    return this.dao;
  }

  /* ══════════════════════════════════════════════════════════════
     上下文绑定
     ══════════════════════════════════════════════════════════════ */

  /** 绑到某本书 */
  bindBook(bookName: string, bookAuthor: string, bookUrl: string): void {
    this.bookName = bookName;
    this.bookAuthor = bookAuthor;
    this.bookUrl = bookUrl;
  }

  /** 绑到某一章 */
  bindChapter(chapterIndex: number, chapterName: string): void {
    this.chapterIndex = chapterIndex;
    this.chapterName = chapterName.length > 0 ? chapterName : UNKNOWN_CHAPTER;
  }

  private hasBook(): boolean {
    return this.bookName.length > 0;
  }

  /* ══════════════════════════════════════════════════════════════
     读
     ══════════════════════════════════════════════════════════════ */

  /** 加载当前章的全部标记 */
  async loadChapter(): Promise<void> {
    if (!this.hasBook()) {
      this.loadError = '未绑定书籍';
      return;
    }
    this.isLoading = true;
    this.loadError = '';
    try {
      const dao: BookMarkingDao = this.requireDao();
      this.marks = await dao.byChapter(this.bookName, this.bookAuthor, this.chapterIndex);
      this.totalCount = this.marks.length;
      this.rebuildRows();
      this.loadedOnce = true;
    } catch (raw) {
      this.loadError = reasonOf(raw);
      this.marks = [];
      this.rows = [];
    } finally {
      this.isLoading = false;
    }
  }

  /** 加载整本书的全部标记（笔记列表页用） */
  async loadBook(): Promise<void> {
    if (!this.hasBook()) {
      this.loadError = '未绑定书籍';
      return;
    }
    this.isLoading = true;
    this.loadError = '';
    try {
      const dao: BookMarkingDao = this.requireDao();
      this.marks = await dao.byBook(this.bookName, this.bookAuthor);
      this.totalCount = this.marks.length;
      this.rebuildRows();
      this.loadedOnce = true;
    } catch (raw) {
      this.loadError = reasonOf(raw);
      this.marks = [];
      this.rows = [];
    } finally {
      this.isLoading = false;
    }
  }

  /* ═══════════ 导出（划线与笔记） ═══════════ */

  /** 全书划线导出为 JSON：保留原文、备注、位置与样式，便于外部处理 */
  exportJson(): string {
    const list: string[] = [];
    for (let i = 0; i < this.rows.length; i++) {
      const r: MarkingRow = this.rows[i];
      list.push(JSON.stringify({
        'bookName': this.bookName,
        'bookAuthor': this.bookAuthor,
        'chapterName': r.chapterName,
        'chapterIndex': r.chapterIndex,
        'chapterPosition': r.chapterPosition,
        'text': r.fullText,
        'note': r.note,
        'effect': r.effect,
        'color': r.displayColor,
        'createdAt': r.createdAt,
      }));
    }
    return `[\n${list.join(',\n')}\n]`;
  }

  /* ═══════════ 跨设备同步（划线与笔记）═══════════ */

  /** 同步用完整导出：保留 anchorJson/styleJson，另一台设备可原样恢复定位 */
  exportSyncJson(): string {
    return JSON.stringify(this.marks);
  }

  private latestUpdatedAt(): number {
    let latest: number = 0;
    for (let i = 0; i < this.marks.length; i++) {
      if (this.marks[i].updatedAt > latest) {
        latest = this.marks[i].updatedAt;
      }
    }
    return latest;
  }

  /** 推送本书全部划线到同步落地缓存；失败静默（同步是增强，不是本地功能的前置） */
  async pushAnnotations(ctx: common.Context): Promise<void> {
    if (!this.hasBook()) {
      return;
    }
    await syncPushAnnotations(ctx, this.bookName, this.bookAuthor,
      this.exportSyncJson(), this.latestUpdatedAt());
  }

  /**
   * 从分布式 KV 拉取并合并：按 id upsert，已存在且本地更新则不覆盖。
   * 返回实际写入条数；调用方据此决定是否重刷列表。
   */
  async pullAnnotations(ctx: common.Context): Promise<number> {
    if (!this.hasBook()) {
      return 0;
    }
    const remote = await syncPullAnnotations(ctx, this.bookName, this.bookAuthor);
    if (remote === null || !await shouldAdoptProgress(ctx, this.latestUpdatedAt(), remote.updatedAt)) {
      return 0;
    }
    const incoming: BookMarking[] = BookMarking.bookMarkingListFromJson(remote.json);
    if (incoming.length === 0) {
      return 0;
    }
    const localById: Map<string, BookMarking> = new Map<string, BookMarking>();
    for (let i = 0; i < this.marks.length; i++) {
      localById.set(this.marks[i].id, this.marks[i]);
    }
    const toUpsert: BookMarking[] = [];
    for (let i = 0; i < incoming.length; i++) {
      const m: BookMarking = incoming[i];
      const local: BookMarking | undefined = localById.get(m.id);
      if (local !== undefined && local.updatedAt >= m.updatedAt) {
        continue;
      }
      toUpsert.push(m);
    }
    if (toUpsert.length === 0) {
      return 0;
    }
    await this.requireDao().upsert(...toUpsert);
    await this.loadBook();
    return toUpsert.length;
  }

  /** 全书划线导出为 Markdown：按章分组，带原文与备注，可直接进 Obsidian / Anki */
  exportMarkdown(): string {
    const out: string[] = [`# ${this.bookName} · ${this.bookAuthor.length > 0 ? this.bookAuthor : '未知作者'} 划线`, ''];
    let lastChapter: string = '';
    for (let i = 0; i < this.rows.length; i++) {
      const r: MarkingRow = this.rows[i];
      if (!r.enabled) {
        continue;
      }
      if (r.chapterName !== lastChapter) {
        lastChapter = r.chapterName;
        out.push(`## ${lastChapter}`, '');
      }
      const note: string = r.note.trim().length > 0 ? `\n  > ${r.note.trim()}` : '';
      out.push(`- ${r.fullText}${note}`);
    }
    return out.join('\n') + '\n';
  }

  /** 把 marks 摊平成 rows（解析锚点/样式，供 ForEach 直接用） */
  private rebuildRows(): void {
    const out: MarkingRow[] = [];
    let notes: number = 0;
    for (let i = 0; i < this.marks.length; i++) {
      const m: BookMarking = this.marks[i];
      const a: TextProcessAnchor = parseAnchor(m.anchorJson);
      const st: TextProcessStyle | undefined = parseStyle(m.styleJson);
      const row: MarkingRow = new MarkingRow();
      row.id = m.id;
      row.fullText = a.selectedText;
      row.text = truncate(normalizeForDedup(a.selectedText), ROW_TEXT_MAX);
      row.note = m.note;
      row.chapterName = m.chapterName.length > 0 ? m.chapterName : UNKNOWN_CHAPTER;
      row.chapterIndex = a.chapterIndex;
      row.chapterPosition = a.chapterPosition;
      row.displayColor = styleDisplayColor(st);
      row.effect = effectFromStyle(st);
      row.hasNote = m.note.trim().length > 0;
      row.enabled = m.enabled;
      row.createdAt = m.createdAt;
      if (row.hasNote) {
        notes++;
      }
      out.push(row);
    }
    this.rows = out;
    this.noteCount = notes;
    this.isEmpty = out.length === 0;
  }

  /* ══════════════════════════════════════════════════════════════
     渲染区间
     ══════════════════════════════════════════════════════════════ */

  /**
   * 解析当前章正文里可渲染的划线区间。
   *
   * 只取 enabled 的标记；定位失败的跳过并计入 unresolvableCount，
   * 让页面能提示「N 条标记因正文变更已失效」，而不是静默少画几道线。
   */
  resolveSpans(content: string): MarkingSpan[] {
    const inputs: MarkingInput[] = [];
    for (let i = 0; i < this.marks.length; i++) {
      const m: BookMarking = this.marks[i];
      if (!m.enabled) {
        continue;
      }
      const inp: MarkingInput = new MarkingInput();
      inp.markId = m.id;
      inp.anchorJson = m.anchorJson;
      inp.styleJson = m.styleJson;
      inp.note = m.note;
      inputs.push(inp);
    }
    const spans: MarkingSpan[] = resolveMarkingSpans(content, inputs);
    this.spans = spans;
    this.unresolvableCount = inputs.length - spans.length;
    return spans;
  }

  /** 有多少条能在给定正文里定位到（不改变状态，供提示用） */
  countResolvableIn(content: string): number {
    const inputs: MarkingInput[] = [];
    for (let i = 0; i < this.marks.length; i++) {
      const m: BookMarking = this.marks[i];
      if (!m.enabled) {
        continue;
      }
      const inp: MarkingInput = new MarkingInput();
      inp.markId = m.id;
      inp.anchorJson = m.anchorJson;
      inp.styleJson = m.styleJson;
      inp.note = m.note;
      inputs.push(inp);
    }
    return countResolvable(content, inputs);
  }

  /* ══════════════════════════════════════════════════════════════
     编辑态
     ══════════════════════════════════════════════════════════════ */

  /** 新建标记：把选中文本/位置填进编辑态 */
  beginCreate(selectedText: string, chapterPosition: number,
    contextBefore: string, contextAfter: string): void {
    this.editingId = '';
    this.editingText = normalizeProcessText(selectedText);
    this.editingPosition = chapterPosition;
    this.editingContextBefore = contextBefore;
    this.editingContextAfter = contextAfter;
    this.editingNote = '';
    this.selectedEffect = MARK_SOLID;
    this.selectedColor = MARKING_DEFAULT_COLOR;
  }

  /** 编辑已有标记 */
  beginEdit(id: string): boolean {
    for (let i = 0; i < this.marks.length; i++) {
      const m: BookMarking = this.marks[i];
      if (m.id !== id) {
        continue;
      }
      const a: TextProcessAnchor = parseAnchor(m.anchorJson);
      const st: TextProcessStyle | undefined = parseStyle(m.styleJson);
      this.editingId = m.id;
      this.editingText = a.selectedText;
      this.editingPosition = a.chapterPosition;
      this.editingContextBefore = a.contextBefore;
      this.editingContextAfter = a.contextAfter;
      this.editingNote = m.note;
      this.selectedEffect = effectFromStyle(st);
      this.selectedColor = styleDisplayColor(st);
      return true;
    }
    return false;
  }

  /** 取消编辑 */
  cancelEdit(): void {
    this.editingId = '';
    this.editingText = '';
    this.editingNote = '';
    this.editingPosition = 0;
    this.editingContextBefore = '';
    this.editingContextAfter = '';
    this.selectedEffect = MARK_SOLID;
    this.selectedColor = MARKING_DEFAULT_COLOR;
  }

  /** 切效果 */
  setEffect(effect: string): void {
    this.selectedEffect = effect;
  }

  /** 切颜色 */
  setColor(color: number): void {
    this.selectedColor = color;
  }

  /** 改备注 */
  setNote(note: string): void {
    this.editingNote = note;
  }

  /** 当前编辑态是否可保存（必须有选中文本） */
  canSave(): boolean {
    return this.editingText.length > 0 && this.hasBook();
  }

  /* ══════════════════════════════════════════════════════════════
     写
     ══════════════════════════════════════════════════════════════ */

  /** 按当前编辑态拼锚点（MD5 在这里算，纯逻辑层不引 crypto） */
  buildAnchor(): TextProcessAnchor {
    const a: TextProcessAnchor = new TextProcessAnchor();
    a.chapterIndex = this.chapterIndex;
    a.chapterPosition = this.editingPosition;
    a.selectedText = this.editingText;
    a.contextBefore = this.editingContextBefore;
    a.contextAfter = this.editingContextAfter;
    a.normalizedTextHash = md5Hex(normalizeProcessText(this.editingText));
    return a;
  }

  /**
   * 保存当前编辑态。
   *
   * @returns true = 成功（新建或更新）；false = 失败或条件不满足
   */
  async saveEditing(): Promise<boolean> {
    if (!this.canSave()) {
      this.lastMessage = '先选中要标记的文字';
      return false;
    }
    this.isLoading = true;
    this.lastMessage = '';
    try {
      const dao: BookMarkingDao = this.requireDao();
      const now: number = Date.now();
      const anchor: TextProcessAnchor = this.buildAnchor();
      const style: TextProcessStyle = effectToStyle(this.selectedEffect, this.selectedColor);
      const styleJson: string = serializeStyle(style);
      const note: string = this.editingNote;

      // ① 编辑已有：直接更新那一行
      if (this.editingId.length > 0) {
        const existing: BookMarking | null = await dao.byId(this.editingId);
        if (existing !== null) {
          existing.bookUrl = this.bookUrl;
          existing.anchorJson = serializeAnchor(anchor);
          existing.styleJson = styleJson;
          existing.note = note;
          existing.chapterName = this.chapterName;
          existing.enabled = true;
          existing.chapterIndex = this.chapterIndex;
          existing.updatedAt = now;
          await dao.update(existing);
          this.lastMessage = note.length > 0 ? '笔记已更新' : '标记已更新';
          await this.loadChapter();
          this.cancelEdit();
          return true;
        }
        // 找不到就当成新建（可能别处删掉了）
      }

      // ② 新建前先查同位置是否已有：命中则更新，避免重叠堆积
      const dupKey: string = anchorDedupKey(
        this.bookName, this.bookAuthor, this.chapterIndex, anchor);
      const samePos: BookMarking[] = await dao.findByPosition(
        this.bookName, this.bookAuthor, this.chapterIndex, anchor.chapterPosition);
      for (let i = 0; i < samePos.length; i++) {
        const cand: BookMarking = samePos[i];
        // cand.chapterIndex 是可空列（未被绑定章节时为 undefined），去重键要的是 number
        const candCi: number = cand.chapterIndex === undefined ? 0 : cand.chapterIndex;
        const candKey: string = anchorDedupKey(
          cand.bookName, cand.bookAuthor, candCi, parseAnchor(cand.anchorJson));
        if (candKey !== dupKey) {
          continue;
        }
        // 同一处：更新样式与备注
        cand.bookUrl = this.bookUrl;
        cand.anchorJson = serializeAnchor(anchor);
        cand.styleJson = styleJson;
        cand.note = note;
        cand.chapterName = this.chapterName;
        cand.enabled = true;
        cand.updatedAt = now;
        await dao.update(cand);
        this.lastMessage = '已更新原有标记（同一处不重复添加）';
        await this.loadChapter();
        this.cancelEdit();
        return true;
      }

      // ③ 真正新建
      const m: BookMarking = new BookMarking();
      m.id = newMarkId(now);
      m.bookUrl = this.bookUrl;
      m.bookName = this.bookName;
      m.bookAuthor = this.bookAuthor;
      m.chapterIndex = this.chapterIndex;
      m.anchorJson = serializeAnchor(anchor);
      m.styleJson = styleJson;
      m.note = note;
      m.chapterName = this.chapterName;
      m.enabled = true;
      m.createdAt = now;
      m.updatedAt = now;
      await dao.upsert(m);
      this.lastMessage = note.length > 0 ? '笔记已保存' : '已划线';
      await this.loadChapter();
      this.cancelEdit();
      return true;
    } catch (raw) {
      this.lastMessage = reasonOf(raw);
      return false;
    } finally {
      this.isLoading = false;
    }
  }

  /** 删单条 */
  async removeMark(id: string): Promise<boolean> {
    this.isLoading = true;
    try {
      const dao: BookMarkingDao = this.requireDao();
      await dao.deleteById(id);
      this.lastMessage = '已删除';
      await this.loadChapter();
      return true;
    } catch (raw) {
      this.lastMessage = reasonOf(raw);
      return false;
    } finally {
      this.isLoading = false;
    }
  }

  /** 改备注 */
  async updateNote(id: string, note: string): Promise<boolean> {
    this.isLoading = true;
    try {
      const dao: BookMarkingDao = this.requireDao();
      await dao.setNote(id, note, Date.now());
      this.lastMessage = '备注已保存';
      await this.loadChapter();
      return true;
    } catch (raw) {
      this.lastMessage = reasonOf(raw);
      return false;
    } finally {
      this.isLoading = false;
    }
  }

  /** 启用/停用（停用后保留但不渲染） */
  async setEnabled(id: string, enabled: boolean): Promise<boolean> {
    this.isLoading = true;
    try {
      const dao: BookMarkingDao = this.requireDao();
      await dao.setEnabled(id, enabled, Date.now());
      this.lastMessage = enabled ? '已启用' : '已停用（不渲染但仍保留）';
      await this.loadChapter();
      return true;
    } catch (raw) {
      this.lastMessage = reasonOf(raw);
      return false;
    } finally {
      this.isLoading = false;
    }
  }

  /** 清空本书全部标记（危险操作，调用方必须先确认） */
  async clearBook(): Promise<boolean> {
    this.isLoading = true;
    try {
      const dao: BookMarkingDao = this.requireDao();
      await dao.deleteByBook(this.bookName, this.bookAuthor);
      this.lastMessage = '已清空本书的划线笔记';
      await this.loadChapter();
      return true;
    } catch (raw) {
      this.lastMessage = reasonOf(raw);
      return false;
    } finally {
      this.isLoading = false;
    }
  }

  /* ══════════════════════════════════════════════════════════════
     供 UI 的小工具
     ══════════════════════════════════════════════════════════════ */

  /** 编辑态对应的样式（色块预览用） */
  previewStyle(): TextProcessStyle {
    return effectToStyle(this.selectedEffect, this.selectedColor);
  }

  /** 全部可选效果（UI 按此渲染色块） */
  effects(): string[] {
    return MARKING_EFFECTS;
  }

  /** 效果的中文名 */
  effectLabel(effect: string): string {
    if (effect === 'wave') {
      return '波浪线';
    }
    if (effect === 'dashed') {
      return '虚线';
    }
    if (effect === 'strike') {
      return '删除线';
    }
    if (effect === 'highlight') {
      return '荧光';
    }
    if (effect === 'bg') {
      return '背景色';
    }
    if (effect === 'text') {
      return '字体色';
    }
    return '实线';
  }

  /** 列表页标题：划线 + 笔记条数 */
  summaryText(): string {
    if (this.totalCount === 0) {
      return this.emptyText;
    }
    if (this.noteCount === 0) {
      return `${this.totalCount} 条划线`;
    }
    return `${this.totalCount} 条划线 · ${this.noteCount} 条笔记`;
  }
}
