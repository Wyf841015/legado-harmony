/**
 * 安卓 Legado 备份 ZIP 兼容层（纯数据映射，不碰文件系统）。
 *
 * 上游 legado 的备份是一个 ZIP，内含多个 JSON 数组文件：
 *   bookshelf.json / bookSource.json / bookGroup.json / replaceRule.json /
 *   bookmark.json / readRecord.json / readRecordDetail.json /
 *   readRecordSession.json / rssSources.json
 *
 * 本文件只负责在「Legado ZIP 文件列表」和本项目 BackupSnapshot 之间转换；
 * 真正的 ZIP 解压/压缩由页面层的 zlib + FileUtils 完成。
 */
import {
  BackupSnapshot, BackupParseResult, BACKUP_VERSION,
  bookToObject, bookFromObject, bookGroupToObject, bookGroupFromObject,
  replaceRuleToObject, replaceRuleFromObject, bookmarkToObject, bookmarkFromObject,
  readRecordToObject, readRecordFromObject, readRecordDetailToObject, readRecordDetailFromObject,
  readRecordSessionToObject, readRecordSessionFromObject
} from './BackupManager';
import { BookSource } from '../core/BookSource';
import { Book } from '../core/Book';
import { Bookmark } from '../core/Bookmark';
import { RssSource } from '../core/RssSource';
import { bookSourceToObject, bookSourceFromObject } from './BookSourceIO';
import { rssSourceToObject, rssSourceFromObject } from './RssSourceIO';
import { JsonUtils } from '../utils/JsonUtils';
import { util } from '@kit.ArkTS';

export const LEGADO_ZIP_BOOKSHELF: string = 'bookshelf.json';
export const LEGADO_ZIP_BOOK_SOURCE: string = 'bookSource.json';
export const LEGADO_ZIP_BOOK_GROUP: string = 'bookGroup.json';
export const LEGADO_ZIP_REPLACE_RULE: string = 'replaceRule.json';
export const LEGADO_ZIP_BOOKMARK: string = 'bookmark.json';
export const LEGADO_ZIP_READ_RECORD: string = 'readRecord.json';
export const LEGADO_ZIP_READ_RECORD_DETAIL: string = 'readRecordDetail.json';
export const LEGADO_ZIP_READ_RECORD_SESSION: string = 'readRecordSession.json';
export const LEGADO_ZIP_RSS_SOURCES: string = 'rssSources.json';

/** 一份待写入/读出的 ZIP 内文本文件 */
export class LegadoZipFile {
  name: string = '';
  text: string = '';

  constructor(name: string = '', text: string = '') {
    this.name = name;
    this.text = text;
  }
}

/** 取路径最后一段，兼容 ZIP 里的 backup/xxx.json 或 Windows 反斜杠 */
export function legadoZipBaseName(path: string): string {
  const normalized: string = path.replace(/\\/g, '/');
  const idx: number = normalized.lastIndexOf('/');
  return idx >= 0 ? normalized.substring(idx + 1) : normalized;
}

function emptyParse(error: string): BackupParseResult {
  return { ok: false, snapshot: null, version: BACKUP_VERSION, error: error };
}

/** 快照 → Legado 兼容的 JSON 文件列表（九类数据，设置项不在 Legado 文件结构内） */
export function buildLegadoZipFiles(snap: BackupSnapshot): LegadoZipFile[] {
  const files: LegadoZipFile[] = [];

  const sourceArr: ESObject[] = [];
  for (let i = 0; i < snap.bookSources.length; i++) {
    sourceArr.push(bookSourceToObject(snap.bookSources[i]) as ESObject);
  }
  files.push(new LegadoZipFile(LEGADO_ZIP_BOOK_SOURCE, JsonUtils.stringify(sourceArr)));

  const bookArr: ESObject[] = [];
  for (let i = 0; i < snap.books.length; i++) {
    bookArr.push(bookToObject(snap.books[i]) as ESObject);
  }
  files.push(new LegadoZipFile(LEGADO_ZIP_BOOKSHELF, JsonUtils.stringify(bookArr)));

  const groupArr: ESObject[] = [];
  for (let i = 0; i < snap.bookGroups.length; i++) {
    groupArr.push(bookGroupToObject(snap.bookGroups[i]) as ESObject);
  }
  files.push(new LegadoZipFile(LEGADO_ZIP_BOOK_GROUP, JsonUtils.stringify(groupArr)));

  const ruleArr: ESObject[] = [];
  for (let i = 0; i < snap.replaceRules.length; i++) {
    ruleArr.push(replaceRuleToObject(snap.replaceRules[i]) as ESObject);
  }
  files.push(new LegadoZipFile(LEGADO_ZIP_REPLACE_RULE, JsonUtils.stringify(ruleArr)));

  const markArr: ESObject[] = [];
  for (let i = 0; i < snap.bookmarks.length; i++) {
    markArr.push(bookmarkToObject(snap.bookmarks[i]) as ESObject);
  }
  files.push(new LegadoZipFile(LEGADO_ZIP_BOOKMARK, JsonUtils.stringify(markArr)));

  const rrArr: ESObject[] = [];
  for (let i = 0; i < snap.readRecords.length; i++) {
    rrArr.push(readRecordToObject(snap.readRecords[i]) as ESObject);
  }
  files.push(new LegadoZipFile(LEGADO_ZIP_READ_RECORD, JsonUtils.stringify(rrArr)));

  const rdArr: ESObject[] = [];
  for (let i = 0; i < snap.readRecordDetails.length; i++) {
    rdArr.push(readRecordDetailToObject(snap.readRecordDetails[i]) as ESObject);
  }
  files.push(new LegadoZipFile(LEGADO_ZIP_READ_RECORD_DETAIL, JsonUtils.stringify(rdArr)));

  const rsArr: ESObject[] = [];
  for (let i = 0; i < snap.readRecordSessions.length; i++) {
    rsArr.push(readRecordSessionToObject(snap.readRecordSessions[i]) as ESObject);
  }
  files.push(new LegadoZipFile(LEGADO_ZIP_READ_RECORD_SESSION, JsonUtils.stringify(rsArr)));

  const rssArr: ESObject[] = [];
  for (let i = 0; i < snap.rssSources.length; i++) {
    rssArr.push(rssSourceToObject(snap.rssSources[i]) as ESObject);
  }
  files.push(new LegadoZipFile(LEGADO_ZIP_RSS_SOURCES, JsonUtils.stringify(rssArr)));

  return files;
}

/**
 * 解析 Legado ZIP 内的 JSON 数组文件 → 本项目快照。
 * 未知文件忽略；识别到但 JSON 非法时给出明确错误，不静默丢弃数据。
 */
export function parseLegadoZipFiles(files: LegadoZipFile[]): BackupParseResult {
  if (files.length === 0) {
    return emptyParse('Legado 备份 ZIP 里没有文件');
  }

  const snap: BackupSnapshot = new BackupSnapshot();
  snap.version = BACKUP_VERSION;
  snap.createdAt = 0;
  let recognized: number = 0;
  let skipped: number = 0;

  for (let idx = 0; idx < files.length; idx++) {
    const f: LegadoZipFile = files[idx];
    const base: string = legadoZipBaseName(f.name);
    let kind: string = '';
    if (base === LEGADO_ZIP_BOOKSHELF) {
      kind = 'books';
    } else if (base === LEGADO_ZIP_BOOK_SOURCE) {
      kind = 'sources';
    } else if (base === LEGADO_ZIP_BOOK_GROUP) {
      kind = 'groups';
    } else if (base === LEGADO_ZIP_REPLACE_RULE) {
      kind = 'rules';
    } else if (base === LEGADO_ZIP_BOOKMARK) {
      kind = 'bookmarks';
    } else if (base === LEGADO_ZIP_READ_RECORD) {
      kind = 'readRecords';
    } else if (base === LEGADO_ZIP_READ_RECORD_DETAIL) {
      kind = 'readRecordDetails';
    } else if (base === LEGADO_ZIP_READ_RECORD_SESSION) {
      kind = 'readRecordSessions';
    } else if (base === LEGADO_ZIP_RSS_SOURCES) {
      kind = 'rssSources';
    }
    if (kind.length === 0) {
      continue;
    }
    recognized++;
    const arr: ESObject[] | null = JsonUtils.parseArray(f.text);
    if (arr === null) {
      return emptyParse(`Legado 备份中的 ${base} 不是合法 JSON 数组`);
    }
    for (let i = 0; i < arr.length; i++) {
      const item: ESObject = arr[i];
      if (!JsonUtils.isPlainObject(item)) {
        skipped++;
        continue;
      }
      const obj: Record<string, ESObject> = item as Record<string, ESObject>;
      try {
        if (kind === 'sources') {
          const parsed: BookSource = bookSourceFromObject(obj);
          if (parsed.bookSourceUrl.length > 0) {
            snap.bookSources.push(parsed);
          }
        } else if (kind === 'books') {
          const parsed: Book = bookFromObject(obj);
          if (parsed.bookUrl.length > 0) {
            snap.books.push(parsed);
          }
        } else if (kind === 'groups') {
          snap.bookGroups.push(bookGroupFromObject(obj));
        } else if (kind === 'rules') {
          snap.replaceRules.push(replaceRuleFromObject(obj));
        } else if (kind === 'bookmarks') {
          const parsed: Bookmark = bookmarkFromObject(obj);
          if (parsed.bookName.length > 0) {
            snap.bookmarks.push(parsed);
          }
        } else if (kind === 'readRecords') {
          snap.readRecords.push(readRecordFromObject(obj));
        } else if (kind === 'readRecordDetails') {
          snap.readRecordDetails.push(readRecordDetailFromObject(obj));
        } else if (kind === 'readRecordSessions') {
          snap.readRecordSessions.push(readRecordSessionFromObject(obj));
        } else if (kind === 'rssSources') {
          const parsed: RssSource | null = rssSourceFromObject(obj);
          if (parsed !== null) {
            snap.rssSources.push(parsed);
          }
        }
      } catch (e) {
        // 单条坏数据跳过，其它条目继续导入（不再让一个坏字段中断整包）
        skipped++;
      }
    }
  }

  if (recognized === 0) {
    return emptyParse('Legado 备份 ZIP 中没有可识别的数据文件');
  }

  const result: BackupParseResult = {
    ok: true,
    snapshot: snap,
    version: BACKUP_VERSION,
    error: '',
    skippedItems: skipped
  };
  return result;
}


// ─────────────────────────── 纯 JS ZIP（store，不压缩）写出 ───────────────────────────
// 安卓 Legado 恢复时直接读 ZIP 根目录的 bookshelf.json 等文件。用系统 zlib
// compressFile 压缩目录时，不同版本对「是否保留顶层目录」的处理不一致；这里
// 自己写标准 ZIP（method=0，UTF-8 文件名），保证文件固定在 ZIP 根目录。
// 备份文件都是 JSON 文本，store 不压缩对体积影响很小，导入侧仍可读任意 deflate ZIP。

function utf8ByteLength(text: string): number {
  let n: number = 0;
  for (let i = 0; i < text.length; i++) {
    let code: number = text.charCodeAt(i);
    if (code >= 0xD800 && code <= 0xDBFF && i + 1 < text.length) {
      const low: number = text.charCodeAt(i + 1);
      if (low >= 0xDC00 && low <= 0xDFFF) {
        code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00);
        i++;
      }
    }
    if (code < 0x80) {
      n += 1;
    } else if (code < 0x800) {
      n += 2;
    } else if (code < 0x10000) {
      n += 3;
    } else {
      n += 4;
    }
  }
  return n;
}

/**
 * 字符串 → UTF-8 字节。
 *
 * 大备份 JSON 可达数十 MB：不能用 `number[]` 逐字节 push —— ArkTS 的 TaggedArray
 * 在千万级元素扩容时会触发内存/容量异常并直接杀进程（真机 V-16 已复现）。
 * 优先用原生 TextEncoder 一次分配；不可用时回退「两遍法预分配 Uint8Array」，
 * 两条路径都没有动态数组扩容。
 */
function utf8Bytes(text: string): Uint8Array {
  try {
    const encoder: util.TextEncoder = new util.TextEncoder();
    return encoder.encodeInto(text);
  } catch (e) {
    const out: Uint8Array = new Uint8Array(utf8ByteLength(text));
    let pos: number = 0;
    for (let i = 0; i < text.length; i++) {
      let code: number = text.charCodeAt(i);
      if (code >= 0xD800 && code <= 0xDBFF && i + 1 < text.length) {
        const low: number = text.charCodeAt(i + 1);
        if (low >= 0xDC00 && low <= 0xDFFF) {
          code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00);
          i++;
        }
      }
      if (code < 0x80) {
        out[pos] = code;
        pos += 1;
      } else if (code < 0x800) {
        out[pos] = 0xC0 | (code >> 6);
        pos += 1;
        out[pos] = 0x80 | (code & 0x3F);
        pos += 1;
      } else if (code < 0x10000) {
        out[pos] = 0xE0 | (code >> 12);
        pos += 1;
        out[pos] = 0x80 | ((code >> 6) & 0x3F);
        pos += 1;
        out[pos] = 0x80 | (code & 0x3F);
        pos += 1;
      } else {
        out[pos] = 0xF0 | (code >> 18);
        pos += 1;
        out[pos] = 0x80 | ((code >> 12) & 0x3F);
        pos += 1;
        out[pos] = 0x80 | ((code >> 6) & 0x3F);
        pos += 1;
        out[pos] = 0x80 | (code & 0x3F);
        pos += 1;
      }
    }
    return out;
  }
}

function writeU16(out: Uint8Array, off: number, value: number): void {
  out[off] = value & 0xFF;
  out[off + 1] = (value >>> 8) & 0xFF;
}

function writeU32(out: Uint8Array, off: number, value: number): void {
  out[off] = value & 0xFF;
  out[off + 1] = (value >>> 8) & 0xFF;
  out[off + 2] = (value >>> 16) & 0xFF;
  out[off + 3] = (value >>> 24) & 0xFF;
}

function createCrc32Table(): Uint32Array {
  const table: Uint32Array = new Uint32Array(256);
  for (let n: number = 0; n < 256; n++) {
    let c: number = n;
    for (let k: number = 0; k < 8; k++) {
      c = (c & 1) !== 0 ? ((c >>> 1) ^ 0xEDB88320) : (c >>> 1);
    }
    table[n] = c >>> 0;
  }
  return table;
}

const CRC32_TABLE: Uint32Array = createCrc32Table();

/** 标准 ZIP CRC32（IEEE 802.3，查表法：大文件逐字节计算耗时约为位循环法的 1/8） */
export function zipCrc32(bytes: Uint8Array): number {
  let crc: number = 0xFFFFFFFF;
  for (let i: number = 0; i < bytes.length; i++) {
    crc = (CRC32_TABLE[(crc ^ bytes[i]) & 0xFF] ^ (crc >>> 8)) >>> 0;
  }
  return (crc ^ 0xFFFFFFFF) >>> 0;
}

/** 文件列表 → ZIP 字节（store，不压缩；文件名 UTF-8） */
export function buildLegadoZipBytes(files: LegadoZipFile[]): Uint8Array {
  const names: Uint8Array[] = [];
  const datas: Uint8Array[] = [];
  const crcs: number[] = [];
  let localTotal: number = 0;
  let centralTotal: number = 0;
  for (let i = 0; i < files.length; i++) {
    const nameBytes: Uint8Array = utf8Bytes(files[i].name);
    const dataBytes: Uint8Array = utf8Bytes(files[i].text);
    names.push(nameBytes);
    datas.push(dataBytes);
    crcs.push(zipCrc32(dataBytes));
    localTotal += 30 + nameBytes.length + dataBytes.length;
    centralTotal += 46 + nameBytes.length;
  }
  const out: Uint8Array = new Uint8Array(localTotal + centralTotal + 22);
  let pos: number = 0;
  const localOffsets: number[] = [];
  for (let i = 0; i < files.length; i++) {
    const nameBytes: Uint8Array = names[i];
    const dataBytes: Uint8Array = datas[i];
    localOffsets.push(pos);
    writeU32(out, pos, 0x04034b50);
    writeU16(out, pos + 4, 20);
    writeU16(out, pos + 6, 0x0800);
    writeU16(out, pos + 8, 0);
    writeU16(out, pos + 10, 0);
    writeU16(out, pos + 12, 0x0021);
    writeU32(out, pos + 14, crcs[i]);
    writeU32(out, pos + 18, dataBytes.length);
    writeU32(out, pos + 22, dataBytes.length);
    writeU16(out, pos + 26, nameBytes.length);
    writeU16(out, pos + 28, 0);
    out.set(nameBytes, pos + 30);
    out.set(dataBytes, pos + 30 + nameBytes.length);
    pos += 30 + nameBytes.length + dataBytes.length;
  }
  const cdStart: number = pos;
  for (let i = 0; i < files.length; i++) {
    const nameBytes: Uint8Array = names[i];
    const dataBytes: Uint8Array = datas[i];
    writeU32(out, pos, 0x02014b50);
    writeU16(out, pos + 4, 20);
    writeU16(out, pos + 6, 20);
    writeU16(out, pos + 8, 0x0800);
    writeU16(out, pos + 10, 0);
    writeU16(out, pos + 12, 0);
    writeU16(out, pos + 14, 0x0021);
    writeU32(out, pos + 16, crcs[i]);
    writeU32(out, pos + 20, dataBytes.length);
    writeU32(out, pos + 24, dataBytes.length);
    writeU16(out, pos + 28, nameBytes.length);
    writeU16(out, pos + 30, 0);
    writeU16(out, pos + 32, 0);
    writeU16(out, pos + 34, 0);
    writeU16(out, pos + 36, 0);
    writeU32(out, pos + 38, 0);
    writeU32(out, pos + 42, localOffsets[i]);
    out.set(nameBytes, pos + 46);
    pos += 46 + nameBytes.length;
  }
  writeU32(out, pos, 0x06054b50);
  writeU16(out, pos + 4, 0);
  writeU16(out, pos + 6, 0);
  writeU16(out, pos + 8, files.length);
  writeU16(out, pos + 10, files.length);
  writeU32(out, pos + 12, centralTotal);
  writeU32(out, pos + 16, cdStart);
  writeU16(out, pos + 20, 0);
  return out;
}
