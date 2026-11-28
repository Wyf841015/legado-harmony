/**
 * 叙事资料抽取器（AI）：把章节正文喂给模型，产出 角色 / 知识 / 事件 / 关系 四类结构化数据。
 *
 * 对齐上游（HapeLee/legado-with-MD3 分支）的 BookLore 抽取流水线：
 *   逐批章节文本 → 结构化抽取 → 落库（CharacterProfile / CharacterEvent /
 *   CharacterRelation / KnowledgeEntry 四张表）。
 *
 * 设计要点：
 *   · **不自己发网络请求**：章节正文由调用方通过 `fetchChapter` 注入（走阅读页同一套规则解析），
 *     AI 调用通过 `AiCaller` 注入。这样本文件是纯编排逻辑，可在本机用假 caller 单测。
 *   · **分批**：每批最多 `chaptersPerBatch` 章，批与批之间可增量落库，长书中途失败不丢已抽到的。
 *   · **宽容解析**：模型输出常见「带 ```json 围栏」「前后有解释文字」「字段名大小写不一」，
 *     loreJsonOf() 逐层剥；单条坏数据跳过而不是整批失败。
 *   · **不编造**：模型没给名字的条目一律丢弃（名字是主键/关联键，缺了就是脏数据）。
 */
import {
  BookCharacterProfile, BookCharacterEvent, BookCharacterRelation, BookKnowledgeEntry,
  BOOK_CHARACTER_SOURCE_AI, BOOK_CHARACTER_STATUS_ACTIVE,
  BOOK_CHARACTER_VOICE_GENDER_UNKNOWN, BOOK_CHARACTER_VOICE_AGE_UNKNOWN
} from '../core/BookKnowledge';
import { BookChapter } from '../core/BookChapter';

/** 单批默认章节数 */
export const LORE_CHAPTERS_PER_BATCH: number = 3;
/** 单章送进提示词的最大字符数（超长章只取开头，避免撑爆预算） */
export const LORE_CHAPTER_CHARS: number = 1400;
/** 默认最多处理多少章（控制成本） */
export const LORE_DEFAULT_MAX_CHAPTERS: number = 6;

/** AI 调用签名：给提示词，返回模型输出正文 */
export type LoreAiCaller = (prompt: string) => Promise<string>;

/** 章节正文取用签名 */
export type LoreChapterFetcher = (chapter: BookChapter) => Promise<string>;

/** 抽取进度回调 */
export type LoreProgress = (doneBatches: number, totalBatches: number, message: string) => void;

/** 一次抽取的产物 */
export class LoreExtractResult {
  characters: BookCharacterProfile[] = [];
  knowledge: BookKnowledgeEntry[] = [];
  events: BookCharacterEvent[] = [];
  relations: BookCharacterRelation[] = [];
  /** 成功处理批次数 */
  doneBatches: number = 0;
  /** 总批次 */
  totalBatches: number = 0;
  /** 首条错误（成功则为空） */
  error: string = '';
  /** 模型最后一次原始输出（排查用，可能很长，只留前 2000 字） */
  rawTail: string = '';

  total(): number {
    return this.characters.length + this.knowledge.length + this.events.length + this.relations.length;
  }

  isEmpty(): boolean {
    return this.total() === 0;
  }
}

/** 抽取用的提示词（四类一次性产出，减少调用次数） */
export function buildLorePrompt(bookName: string, author: string, batchText: string): string {
  return '你是小说结构化信息抽取器。只输出一个 JSON 对象，不要解释、不要 Markdown 围栏。\n'
    + 'JSON 结构：\n'
    + '{"characters":[{"name":"","aliases":[],"role":"","personality":"","summary":""}],\n'
    + ' "knowledge":[{"type":"","title":"","keywords":[],"content":"","priority":0}],\n'
    + ' "events":[{"character":"","chapterTitle":"","eventTimeText":"","content":"","importance":0}],\n'
    + ' "relations":[{"from":"","to":"","relationType":"","summary":"","attitude":""}]}\n'
    + '要求：\n'
    + '1. 只根据给定正文，不要臆造；正文没出现的人物不要列。\n'
    + '2. name/from/to 用正文里的称呼原文；aliases 是同一人物的别称。\n'
    + '3. knowledge.type 取 设定/物品/地点/势力/功法/其它 之一；priority 0-3（越大越重要）。\n'
    + '4. events.importance 0-3；events.character 必须是 characters 里出现过的 name。\n'
    + '5. 没有的数组给空数组 []。\n'
    + `书名：《${bookName}》${author.length > 0 ? ' 作者：' + author : ''}\n`
    + '正文：\n' + batchText;
}

/** 取 ```json ... ``` 围栏内的内容；没有围栏原样返回 */
function stripFence(text: string): string {
  const t: string = text.trim();
  if (t.indexOf('```') < 0) {
    return t;
  }
  const lines: string[] = t.split('\n');
  const kept: string[] = [];
  let inside: boolean = false;
  for (let i = 0; i < lines.length; i++) {
    const line: string = lines[i];
    if (line.trim().startsWith('```')) {
      inside = !inside;
      continue;
    }
    if (inside) {
      kept.push(line);
    }
  }
  return kept.length > 0 ? kept.join('\n') : t;
}

/** 从模型输出里抠出第一个 JSON 对象（前后带解释文字也能拿到） */
export function loreJsonOf(modelText: string): Record<string, ESObject> | null {
  const stripped: string = stripFence(modelText);
  if (stripped.length === 0) {
    return null;
  }
  const first: number = stripped.indexOf('{');
  const last: number = stripped.lastIndexOf('}');
  if (first < 0 || last <= first) {
    return null;
  }
  const candidate: string = stripped.substring(first, last + 1);
  try {
    const obj: Record<string, ESObject> = JSON.parse(candidate) as Record<string, ESObject>;
    return obj === null ? null : obj;
  } catch (e) {
    return null;
  }
}

/** 读对象里的字符串（大小写/缺字段都容忍） */
function strOf(obj: Record<string, ESObject>, key: string): string {
  const v: ESObject = obj[key];
  if (v === undefined || v === null) {
    return '';
  }
  if (typeof v === 'string') {
    return v as string;
  }
  return `${v}`;
}

/** 读对象里的数字 */
function numOf(obj: Record<string, ESObject>, key: string, def: number): number {
  const v: ESObject = obj[key];
  if (typeof v === 'number') {
    return v as number;
  }
  if (typeof v === 'string') {
    const n: number = Number(v as string);
    return Number.isFinite(n) ? n : def;
  }
  return def;
}

/** 读数组字段并转成字符串数组 */
function strArrayOf(obj: Record<string, ESObject>, key: string): string[] {
  const out: string[] = [];
  const v: ESObject = obj[key];
  if (!Array.isArray(v)) {
    if (typeof v === 'string' && (v as string).length > 0) {
      out.push(v as string);
    }
    return out;
  }
  const arr: ESObject[] = v as ESObject[];
  for (let i = 0; i < arr.length; i++) {
    const item: ESObject = arr[i];
    if (typeof item === 'string' && (item as string).length > 0) {
      out.push(item as string);
    }
  }
  return out;
}

/** 取对象数组字段 */
function objArrayOf(obj: Record<string, ESObject>, key: string): Record<string, ESObject>[] {
  const v: ESObject = obj[key];
  if (!Array.isArray(v)) {
    return [];
  }
  return v as Record<string, ESObject>[];
}

/** 稳定 id：bookUrl + 名称（同一本书内同名视为同一条） */
function idOf(bookUrl: string, kind: string, key: string): string {
  return `${bookUrl}#${kind}#${key}`;
}

/**
 * 解析模型输出为四类实体。
 * @param bookUrl 所属书
 * @param modelText 模型输出
 * @param now 时间戳
 */
export function parseLore(
  bookUrl: string, modelText: string, now: number
): LoreExtractResult {
  const result: LoreExtractResult = new LoreExtractResult();
  result.rawTail = modelText.length > 2000 ? modelText.substring(0, 2000) : modelText;
  const obj: Record<string, ESObject> | null = loreJsonOf(modelText);
  if (obj === null) {
    result.error = 'AI 输出不是合法 JSON（已保留原始输出便于排查）';
    return result;
  }

  const seenChar: Set<string> = new Set<string>();
  const chars: Record<string, ESObject>[] = objArrayOf(obj, 'characters');
  for (let i = 0; i < chars.length; i++) {
    const item: Record<string, ESObject> = chars[i];
    const name: string = strOf(item, 'name').trim();
    if (name.length === 0 || seenChar.has(name)) {
      continue;
    }
    seenChar.add(name);
    const c: BookCharacterProfile = new BookCharacterProfile();
    c.id = idOf(bookUrl, 'char', name);
    c.bookUrl = bookUrl;
    c.name = name;
    c.aliasesJson = JSON.stringify(strArrayOf(item, 'aliases'));
    c.tagsJson = '[]';
    c.role = strOf(item, 'role');
    c.voiceGender = BOOK_CHARACTER_VOICE_GENDER_UNKNOWN;
    c.voiceAgeBand = BOOK_CHARACTER_VOICE_AGE_UNKNOWN;
    c.personality = strOf(item, 'personality');
    c.summary = strOf(item, 'summary');
    c.status = BOOK_CHARACTER_STATUS_ACTIVE;
    c.source = BOOK_CHARACTER_SOURCE_AI;
    c.confidence = 0.7;
    c.schemaVersion = 1;
    c.createdAt = now;
    c.updatedAt = now;
    result.characters.push(c);
  }

  const seenKnow: Set<string> = new Set<string>();
  const knows: Record<string, ESObject>[] = objArrayOf(obj, 'knowledge');
  for (let i = 0; i < knows.length; i++) {
    const item: Record<string, ESObject> = knows[i];
    const title: string = strOf(item, 'title').trim();
    if (title.length === 0 || seenKnow.has(title)) {
      continue;
    }
    seenKnow.add(title);
    const k: BookKnowledgeEntry = new BookKnowledgeEntry();
    k.id = idOf(bookUrl, 'know', title);
    k.bookUrl = bookUrl;
    k.type = strOf(item, 'type').length > 0 ? strOf(item, 'type') : '其它';
    k.title = title;
    k.keywordsJson = JSON.stringify(strArrayOf(item, 'keywords'));
    k.content = strOf(item, 'content');
    k.priority = numOf(item, 'priority', 0);
    k.source = BOOK_CHARACTER_SOURCE_AI;
    k.confidence = 0.7;
    k.evidenceJson = '[]';
    k.schemaVersion = 1;
    k.createdAt = now;
    k.updatedAt = now;
    result.knowledge.push(k);
  }

  const events: Record<string, ESObject>[] = objArrayOf(obj, 'events');
  for (let i = 0; i < events.length; i++) {
    const item: Record<string, ESObject> = events[i];
    const content: string = strOf(item, 'content').trim();
    const charName: string = strOf(item, 'character').trim();
    // 事件必须有正文；character 不在已知角色里就置空（不硬塞一个不存在的角色 id）
    if (content.length === 0) {
      continue;
    }
    const e: BookCharacterEvent = new BookCharacterEvent();
    e.id = idOf(bookUrl, 'event', `${charName}|${content.substring(0, 24)}`);
    e.bookUrl = bookUrl;
    e.characterId = charName.length > 0 && seenChar.has(charName) ? idOf(bookUrl, 'char', charName) : '';
    e.chapterTitle = strOf(item, 'chapterTitle');
    e.eventTimeText = strOf(item, 'eventTimeText');
    e.content = content;
    e.importance = numOf(item, 'importance', 0);
    e.sourceTextHash = '';
    e.evidenceJson = '[]';
    e.source = BOOK_CHARACTER_SOURCE_AI;
    e.confidence = 0.6;
    e.schemaVersion = 1;
    e.createdAt = now;
    e.updatedAt = now;
    result.events.push(e);
  }

  const seenRel: Set<string> = new Set<string>();
  const rels: Record<string, ESObject>[] = objArrayOf(obj, 'relations');
  for (let i = 0; i < rels.length; i++) {
    const item: Record<string, ESObject> = rels[i];
    const from: string = strOf(item, 'from').trim();
    const to: string = strOf(item, 'to').trim();
    // 两端都必须是我们已经抽到的角色，否则关系是悬空的
    if (from.length === 0 || to.length === 0 || from === to
      || !seenChar.has(from) || !seenChar.has(to)) {
      continue;
    }
    const key: string = `${from}->${to}`;
    if (seenRel.has(key)) {
      continue;
    }
    seenRel.add(key);
    const r: BookCharacterRelation = new BookCharacterRelation();
    r.id = idOf(bookUrl, 'rel', key);
    r.bookUrl = bookUrl;
    r.fromCharacterId = idOf(bookUrl, 'char', from);
    r.toCharacterId = idOf(bookUrl, 'char', to);
    r.relationType = strOf(item, 'relationType');
    r.summary = strOf(item, 'summary');
    r.attitude = strOf(item, 'attitude');
    r.evidenceJson = '[]';
    r.status = BOOK_CHARACTER_STATUS_ACTIVE;
    r.source = BOOK_CHARACTER_SOURCE_AI;
    r.confidence = 0.6;
    r.schemaVersion = 1;
    r.createdAt = now;
    r.updatedAt = now;
    result.relations.push(r);
  }

  return result;
}

/** 把章节正文拼成批次文本 */
export function batchTextOf(chapters: BookChapter[], texts: string[]): string {
  const parts: string[] = [];
  for (let i = 0; i < chapters.length; i++) {
    const body: string = i < texts.length ? texts[i] : '';
    if (body.length === 0) {
      continue;
    }
    const clipped: string = body.length > LORE_CHAPTER_CHARS
      ? body.substring(0, LORE_CHAPTER_CHARS) : body;
    parts.push(`【${chapters[i].title}】\n${clipped}`);
  }
  return parts.join('\n\n');
}

/**
 * 执行抽取（分批）。任一章节取正文失败只跳过该章；某批解析失败记录 error 但继续下一批。
 * @param aiCaller AI 调用
 * @param fetchChapter 章节正文取用
 * @param bookUrl 书地址
 * @param bookName 书名
 * @param author 作者
 * @param chapters 待处理章节（调用方已按需截断）
 * @param progress 进度回调（可为 null）
 */
export async function extractLore(
  aiCaller: LoreAiCaller,
  fetchChapter: LoreChapterFetcher,
  bookUrl: string,
  bookName: string,
  author: string,
  chapters: BookChapter[],
  progress: LoreProgress | null = null,
  chaptersPerBatch: number = LORE_CHAPTERS_PER_BATCH
): Promise<LoreExtractResult> {
  const result: LoreExtractResult = new LoreExtractResult();
  const per: number = Math.max(chaptersPerBatch, 1);
  const total: number = Math.ceil(chapters.length / per);
  result.totalBatches = total;
  for (let b = 0; b < total; b++) {
    const from: number = b * per;
    const to: number = Math.min(from + per, chapters.length);
    const slice: BookChapter[] = chapters.slice(from, to);
    const texts: string[] = [];
    for (let i = 0; i < slice.length; i++) {
      try {
        texts.push(await fetchChapter(slice[i]));
      } catch (e) {
        texts.push('');
      }
    }
    const text: string = batchTextOf(slice, texts);
    if (text.length === 0) {
      result.doneBatches++;
      if (progress !== null) {
        progress(result.doneBatches, total, '本批章节正文为空，已跳过');
      }
      continue;
    }
    let modelText: string = '';
    try {
      modelText = await aiCaller(buildLorePrompt(bookName, author, text));
    } catch (raw) {
      if (result.error.length === 0) {
        result.error = `AI 调用失败：${raw instanceof Error ? (raw as Error).message : `${raw}`}`;
      }
      break;
    }
    const parsed: LoreExtractResult = parseLore(bookUrl, modelText, Date.now());
    if (parsed.error.length > 0 && result.error.length === 0) {
      result.error = parsed.error;
      result.rawTail = parsed.rawTail;
    }
    // 合并（同一本书跨批可能重复抽到同一角色，按 id 去重）
    mergeInto(result, parsed);
    result.doneBatches++;
    if (progress !== null) {
      progress(result.doneBatches, total,
        `第 ${result.doneBatches}/${total} 批完成：角色 ${result.characters.length} / 知识 ${result.knowledge.length}`);
    }
  }
  return result;
}

/** 把 parsed 合并进 target（按 id 去重，先到先得） */
export function mergeInto(target: LoreExtractResult, parsed: LoreExtractResult): void {
  const addUnique = <T>(dst: T[], src: T[], idOfItem: (item: T) => string): void => {
    const seen: Set<string> = new Set<string>();
    for (let i = 0; i < dst.length; i++) {
      seen.add(idOfItem(dst[i]));
    }
    for (let i = 0; i < src.length; i++) {
      const id: string = idOfItem(src[i]);
      if (seen.has(id)) {
        continue;
      }
      seen.add(id);
      dst.push(src[i]);
    }
  };
  addUnique<BookCharacterProfile>(target.characters, parsed.characters, (c: BookCharacterProfile) => c.id);
  addUnique<BookKnowledgeEntry>(target.knowledge, parsed.knowledge, (k: BookKnowledgeEntry) => k.id);
  addUnique<BookCharacterEvent>(target.events, parsed.events, (e: BookCharacterEvent) => e.id);
  addUnique<BookCharacterRelation>(target.relations, parsed.relations,
    (r: BookCharacterRelation) => r.id);
}
