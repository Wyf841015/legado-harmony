/**
 * 听书音频下载：DAO + 批量预合成服务。
 *
 * 上游对应（GPL-3.0，legado）：
 *   data/dao/ReadAloudAudioDownloadDao.kt   → ReadAloudAudioDownloadDao
 *   help/readaloud/playback/ReadAloudAudioStore.kt → 本文件的 AudioDownloadService
 *   ui/book/read/sheet/ReaderAudioDownloadSheet.kt → ReadAloudPage 的「下载本章音频」
 *
 * 意义：TTS 合成要联网/耗流量，把整章每一句先合成好落进 SpeechCache，
 * 断网/流量受限时也能听，且第二次听同一章是纯本地读。
 *
 * 「下载完成」的判定照上游：files 非空 **且** 文件数 == expectedSentenceCount
 * （只比非空会漏掉「中途失败留下半套」的情况）。
 */
import { relationalStore } from '@kit.ArkData';
import { ReadAloudAudioDownload, READ_ALOUD_EXPECTED_COUNT_UNSET }
  from '../../core/ReadAloudAudioDownload';
import { TABLE_READ_ALOUD_AUDIO_DOWNLOAD } from '../db/Schema';
import { SpeechCache, SpeechCacheKeySpec, headSignatureOf } from '../../readaloud/SpeechCache';
import { SpeechSegment, SpeechSplitter } from '../../readaloud/SpeechSplitter';
import { TtsEngine } from '../../readaloud/TtsEngine';
import { TtsEngineConfig } from '../../playback/TtsEngineStore';
import { ReadAloudChapter, ReadAloudControllerConfig } from '../../readaloud/ReadAloudController';

/** files 列的分隔符（与上游一致：逗号） */
const FILE_SEP: string = ',';

function colIndex(rs: relationalStore.ResultSet): Map<string, number> {
  const names: Array<string> = rs.getColumnNames();
  const m: Map<string, number> = new Map<string, number>();
  for (let i = 0; i < names.length; i++) {
    m.set(names[i], i);
  }
  return m;
}

function s(rs: relationalStore.ResultSet, idx: Map<string, number>, n: string): string {
  const i: number | undefined = idx.get(n);
  return (i === undefined || rs.isColumnNull(i)) ? '' : rs.getString(i);
}

function n(rs: relationalStore.ResultSet, idx: Map<string, number>, name: string): number {
  const i: number | undefined = idx.get(name);
  return (i === undefined || rs.isColumnNull(i)) ? 0 : rs.getLong(i);
}

/** files 列 → 路径数组（空串 → 空数组，自动忽略多余逗号） */
export function splitFiles(files: string): string[] {
  if (files.length === 0) {
    return [];
  }
  const parts: string[] = files.split(FILE_SEP);
  const out: string[] = [];
  for (let i = 0; i < parts.length; i++) {
    const p: string = parts[i].trim();
    if (p.length > 0) {
      out.push(p);
    }
  }
  return out;
}

/**
 * 是否算「已下载完成」。
 *
 * @param expected 预期句数；READ_ALOUD_EXPECTED_COUNT_UNSET(-1) 表示未知
 *                 → 此时只要求 files 非空（老记录没有句数，不能一律判失败）
 */
export function isDownloadComplete(row: ReadAloudAudioDownload): boolean {
  const files: string[] = splitFiles(row.files);
  if (files.length === 0) {
    return false;
  }
  if (row.expectedSentenceCount < 0) {
    return true;
  }
  return files.length === row.expectedSentenceCount;
}

/** 一章的下载进度（UI 用） */
export class ChapterAudioProgress {
  chapterIndex: number = 0;
  done: number = 0;
  total: number = 0;

  constructor(chapterIndex: number = 0, done: number = 0, total: number = 0) {
    this.chapterIndex = chapterIndex;
    this.done = done;
    this.total = total;
  }

  percent(): number {
    if (this.total <= 0) {
      return 0;
    }
    const p: number = Math.floor((this.done * 100) / this.total);
    return p > 100 ? 100 : p;
  }
}

/** 下载结果 */
export class AudioDownloadResult {
  chapterIndex: number = 0;
  /** 成功写入缓存的句数 */
  saved: number = 0;
  /** 总句数 */
  total: number = 0;
  /** 失败句数（引擎报错） */
  failed: number = 0;
  /** 最近一次失败原因 */
  lastError: string = '';

  complete(): boolean {
    return this.total > 0 && this.failed === 0 && this.saved === this.total;
  }
}

export class ReadAloudAudioDownloadDao {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  private mapRow(rs: relationalStore.ResultSet, idx: Map<string, number>): ReadAloudAudioDownload {
    const r = new ReadAloudAudioDownload();
    r.bookUrl = s(rs, idx, 'bookUrl');
    r.chapterIndex = n(rs, idx, 'chapterIndex');
    r.title = s(rs, idx, 'title');
    r.files = s(rs, idx, 'files');
    r.createTime = n(rs, idx, 'createTime');
    r.expectedSentenceCount = n(rs, idx, 'expectedSentenceCount');
    return r;
  }

  async forBook(bookUrl: string): Promise<ReadAloudAudioDownload[]> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_READ_ALOUD_AUDIO_DOWNLOAD} where bookUrl = ? order by chapterIndex`,
      [bookUrl]);
    const out: ReadAloudAudioDownload[] = [];
    try {
      const idx: Map<string, number> = colIndex(rs);
      while (rs.goToNextRow()) {
        out.push(this.mapRow(rs, idx));
      }
    } finally {
      rs.close();
    }
    return out;
  }

  /** 已下载完成的章节序号（目录角标 / 断点跳过都靠它） */
  async completedChapters(bookUrl: string): Promise<number[]> {
    const rows: ReadAloudAudioDownload[] = await this.forBook(bookUrl);
    const out: number[] = [];
    for (let i = 0; i < rows.length; i++) {
      if (isDownloadComplete(rows[i])) {
        out.push(rows[i].chapterIndex);
      }
    }
    return out;
  }

  async byChapter(bookUrl: string, chapterIndex: number): Promise<ReadAloudAudioDownload | null> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_READ_ALOUD_AUDIO_DOWNLOAD} where bookUrl = ? and chapterIndex = ?`,
      [bookUrl, chapterIndex]);
    try {
      if (!rs.goToFirstRow()) {
        return null;
      }
      return this.mapRow(rs, colIndex(rs));
    } finally {
      rs.close();
    }
  }

  async upsert(row: ReadAloudAudioDownload): Promise<void> {
    await this.store.executeSql(
      `insert or replace into ${TABLE_READ_ALOUD_AUDIO_DOWNLOAD} `
        + '(bookUrl, chapterIndex, title, files, createTime, expectedSentenceCount) '
        + 'values (?, ?, ?, ?, ?, ?)',
      [row.bookUrl, row.chapterIndex, row.title, row.files, row.createTime,
        row.expectedSentenceCount]);
  }

  async deleteChapter(bookUrl: string, chapterIndex: number): Promise<void> {
    await this.store.executeSql(
      `delete from ${TABLE_READ_ALOUD_AUDIO_DOWNLOAD} where bookUrl = ? and chapterIndex = ?`,
      [bookUrl, chapterIndex]);
  }

  async deleteForBook(bookUrl: string): Promise<void> {
    await this.store.executeSql(
      `delete from ${TABLE_READ_ALOUD_AUDIO_DOWNLOAD} where bookUrl = ?`, [bookUrl]);
  }
}

/**
 * 把整章每一句先合成进缓存。
 *
 * 复用 Playback 侧的同一套 key 规则（SpeechCacheKeySpec），所以「下载过的章」
 * 在朗读时是真的命中缓存（不会重复合成）。
 */
export class AudioDownloadService {
  private cache: SpeechCache;
  private engine: TtsEngine;
  private dao: ReadAloudAudioDownloadDao;
  private config: ReadAloudControllerConfig;

  constructor(cache: SpeechCache, engine: TtsEngine, dao: ReadAloudAudioDownloadDao,
    config: ReadAloudControllerConfig) {
    this.cache = cache;
    this.engine = engine;
    this.dao = dao;
    this.config = config;
  }

  /** 这条缓存相对路径（与 ReadAloudController.cacheSpec 同口径） */
  private specOf(bookUrl: string, chapterIndex: number, segmentIndex: number,
    text: string): SpeechCacheKeySpec {
    return new SpeechCacheKeySpec(bookUrl, chapterIndex, segmentIndex,
      this.config.engineKey, this.config.voice, SpeechCacheKeySpec.percentOf(this.config.speed),
      headSignatureOf(text));
  }

  /**
   * 下载一章。
   *
   * @param skipCached true（默认）= 缓存里已有的句子直接跳过，只补缺失的
   * @param onProgress 每处理完一句回调一次（UI 进度条用）
   */
  async downloadChapter(bookUrl: string, chapter: ReadAloudChapter,
    skipCached: boolean = true,
    onProgress?: (p: ChapterAudioProgress) => void): Promise<AudioDownloadResult> {
    const result: AudioDownloadResult = new AudioDownloadResult();
    result.chapterIndex = chapter.index;
    const segments: SpeechSegment[] = SpeechSplitter.split(chapter.content,
      this.config.splitterConfig);
    result.total = segments.length;
    if (segments.length === 0) {
      return result;
    }
    const savedPaths: string[] = [];
    for (let i = 0; i < segments.length; i++) {
      const seg: SpeechSegment = segments[i];
      const spec: SpeechCacheKeySpec = this.specOf(bookUrl, chapter.index, i, seg.text);
      // keyOf / relativePath 是实例方法（缓存有自己的 hasher 与根目录）
      const relative: string = this.cache.relativePath(this.cache.keyOf(spec));
      if (skipCached) {
        const hit: ArrayBuffer | null = await this.cache.get(spec);
        if (hit !== null && hit.byteLength > 0) {
          savedPaths.push(relative);
          result.saved++;
          if (onProgress !== undefined) {
            onProgress(new ChapterAudioProgress(chapter.index, result.saved, result.total));
          }
          continue;
        }
      }
      try {
        const audio: ArrayBuffer = await this.engine.synthesize(seg.text, this.config.voice,
          this.config.speed);
        if (audio.byteLength === 0) {
          result.failed++;
          result.lastError = '引擎返回空音频';
          continue;
        }
        await this.cache.put(spec, audio);
        savedPaths.push(relative);
        result.saved++;
      } catch (raw) {
        const err = raw as Error;
        result.failed++;
        result.lastError = err !== null && err !== undefined && err.message !== undefined
          ? err.message : `${raw}`;
      }
      if (onProgress !== undefined) {
        onProgress(new ChapterAudioProgress(chapter.index, result.saved, result.total));
      }
    }

    // 写下载记录：句子数与预期不符时也写（下次点下载能看出差多少），
    // 但 isDownloadComplete 会判为未完成，不会让目录角标误亮
    const row: ReadAloudAudioDownload = new ReadAloudAudioDownload();
    row.bookUrl = bookUrl;
    row.chapterIndex = chapter.index;
    row.title = chapter.title;
    row.files = savedPaths.join(FILE_SEP);
    row.createTime = Date.now();
    row.expectedSentenceCount = segments.length > 0 ? segments.length
      : READ_ALOUD_EXPECTED_COUNT_UNSET;
    await this.dao.upsert(row);
    return result;
  }

  /** 删除某章的下载记录（不删缓存文件，缓存由 CacheManage 统一管） */
  async forgetChapter(bookUrl: string, chapterIndex: number): Promise<void> {
    await this.dao.deleteChapter(bookUrl, chapterIndex);
  }
}
