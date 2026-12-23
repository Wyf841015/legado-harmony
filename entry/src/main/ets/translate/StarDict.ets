/**
 * StarDict 本地词典解析（纯函数，无平台依赖）。
 *
 * 支持标准 StarDict 文本词典：.ifo 元信息 + .idx 索引 + .dict 释义。
 * 暂不支持 .idx.gz / .dict.dz 压缩词典（导入时会提示）。
 *
 * .idx 条目格式：word\0 + offset(4 或 8 字节大端) + size(4 字节大端)。
 */
export class StarDictInfo {
  version: string = '';
  bookname: string = '';
  wordcount: number = 0;
  idxfilesize: number = 0;
  sametypesequence: string = '';
  idxoffsetbits: number = 32;
  description: string = '';

  static parse(text: string): StarDictInfo | null {
    const info = new StarDictInfo();
    const lines: string[] = text.split(/\r?\n/);
    let hasHeader: boolean = false;
    let hasKey: boolean = false;
    for (let i = 0; i < lines.length; i++) {
      const line: string = lines[i].trim();
      if (line.length === 0) {
        continue;
      }
      if (i === 0 && line.toLowerCase().indexOf('stardict') >= 0) {
        hasHeader = true;
        continue;
      }
      const eq: number = line.indexOf('=');
      if (eq <= 0) {
        continue;
      }
      const key: string = line.substring(0, eq).trim().toLowerCase();
      const value: string = line.substring(eq + 1).trim();
      if (key === 'version') {
        info.version = value;
        hasKey = true;
      } else if (key === 'bookname') {
        info.bookname = value;
        hasKey = true;
      } else if (key === 'wordcount') {
        info.wordcount = parseIntSafe(value, 0);
        hasKey = true;
      } else if (key === 'idxfilesize') {
        info.idxfilesize = parseIntSafe(value, 0);
        hasKey = true;
      } else if (key === 'sametypesequence') {
        info.sametypesequence = value;
        hasKey = true;
      } else if (key === 'idxoffsetbits') {
        info.idxoffsetbits = parseIntSafe(value, 32);
        hasKey = true;
      } else if (key === 'description') {
        info.description = value;
      }
    }
    if (!hasHeader && !hasKey) {
      return null;
    }
    if (info.idxoffsetbits !== 64) {
      info.idxoffsetbits = 32;
    }
    return info;
  }
}

export class StarDictIndexEntry {
  word: string = '';
  offset: number = 0;
  size: number = 0;
}

function parseIntSafe(text: string, def: number): number {
  const n: number = Number.parseInt(text, 10);
  return Number.isFinite(n) ? n : def;
}

/** UTF-8 解码（非法字节用 U+FFFD 替代，不抛异常） */
export function decodeUtf8Bytes(bytes: Uint8Array): string {
  let out: string = '';
  let i: number = 0;
  while (i < bytes.length) {
    const b0: number = bytes[i];
    let code: number = 0xFFFD;
    let need: number = 0;
    if (b0 < 0x80) {
      code = b0;
      need = 0;
    } else if ((b0 & 0xE0) === 0xC0) {
      code = b0 & 0x1F;
      need = 1;
    } else if ((b0 & 0xF0) === 0xE0) {
      code = b0 & 0x0F;
      need = 2;
    } else if ((b0 & 0xF8) === 0xF0) {
      code = b0 & 0x07;
      need = 3;
    } else {
      need = -1;
    }
    if (need < 0 || i + need >= bytes.length) {
      out += String.fromCharCode(0xFFFD);
      i++;
      continue;
    }
    let ok: boolean = true;
    for (let k = 1; k <= need; k++) {
      const b: number = bytes[i + k];
      if ((b & 0xC0) !== 0x80) {
        ok = false;
        break;
      }
      code = (code << 6) | (b & 0x3F);
    }
    if (!ok || code > 0x10FFFF || (code >= 0xD800 && code <= 0xDFFF)) {
      out += String.fromCharCode(0xFFFD);
      i++;
      continue;
    }
    if (code <= 0xFFFF) {
      out += String.fromCharCode(code);
    } else {
      const v: number = code - 0x10000;
      out += String.fromCharCode(0xD800 + (v >> 10), 0xDC00 + (v & 0x3FF));
    }
    i += need + 1;
  }
  return out;
}

function readU32BE(bytes: Uint8Array, off: number): number {
  return ((bytes[off] << 24) >>> 0) + (bytes[off + 1] << 16)
    + (bytes[off + 2] << 8) + bytes[off + 3];
}

function readU64BE(bytes: Uint8Array, off: number): number {
  const hi: number = readU32BE(bytes, off);
  const lo: number = readU32BE(bytes, off + 4);
  return hi * 4294967296 + lo;
}

/** 解析 .idx 二进制索引 */
export function parseStarDictIdx(bytes: Uint8Array, idxOffsetBits: number = 32): StarDictIndexEntry[] {
  const out: StarDictIndexEntry[] = [];
  const offsetBytes: number = idxOffsetBits === 64 ? 8 : 4;
  let pos: number = 0;
  while (pos < bytes.length) {
    let end: number = pos;
    while (end < bytes.length && bytes[end] !== 0) {
      end++;
    }
    if (end >= bytes.length) {
      break; // 缺少 NUL 结束符，截断视为坏尾
    }
    const word: string = decodeUtf8Bytes(bytes.subarray(pos, end));
    pos = end + 1;
    if (pos + offsetBytes + 4 > bytes.length) {
      break;
    }
    let offset: number = 0;
    if (offsetBytes === 8) {
      offset = readU64BE(bytes, pos);
    } else {
      offset = readU32BE(bytes, pos);
    }
    pos += offsetBytes;
    const size: number = readU32BE(bytes, pos);
    pos += 4;
    if (word.length === 0) {
      continue;
    }
    const entry: StarDictIndexEntry = new StarDictIndexEntry();
    entry.word = word;
    entry.offset = offset;
    entry.size = size;
    out.push(entry);
  }
  return out;
}

/** 从 .dict 中提取一条释义并清理 HTML/实体 */
export function extractStarDictDefinition(dictBytes: Uint8Array,
  entry: StarDictIndexEntry): string {
  if (entry.offset < 0 || entry.size <= 0 || entry.offset >= dictBytes.length) {
    return '';
  }
  let end: number = entry.offset + entry.size;
  if (end > dictBytes.length) {
    end = dictBytes.length;
  }
  const raw: string = decodeUtf8Bytes(dictBytes.subarray(entry.offset, end));
  return cleanStarDictText(raw);
}

export function cleanStarDictText(raw: string): string {
  let text: string = raw.replace(/\r\n/g, '\n').replace(/\r/g, '\n');
  text = text.replace(/\u0000/g, '\n');
  text = text.replace(/<br\s*\/?>/gi, '\n');
  text = text.replace(/<\/(p|div|li|tr)>/gi, '\n');
  text = text.replace(/<[^>]*>/g, '');
  text = text.replace(/&nbsp;/gi, ' ');
  text = text.replace(/&lt;/gi, '<').replace(/&gt;/gi, '>');
  text = text.replace(/&quot;/gi, '"').replace(/&#39;/g, '\'');
  text = text.replace(/&amp;/gi, '&');
  return text.replace(/[ \t]+\n/g, '\n').trim();
}

/** 查找词条：优先精确匹配，再忽略大小写匹配 */
export function findStarDictEntries(entries: StarDictIndexEntry[], word: string): StarDictIndexEntry[] {
  const query: string = word.trim();
  if (query.length === 0) {
    return [];
  }
  const out: StarDictIndexEntry[] = [];
  for (let i = 0; i < entries.length; i++) {
    if (entries[i].word === query) {
      out.push(entries[i]);
    }
  }
  if (out.length > 0) {
    return out;
  }
  const lower: string = query.toLowerCase();
  for (let i = 0; i < entries.length; i++) {
    if (entries[i].word.toLowerCase() === lower) {
      out.push(entries[i]);
    }
  }
  return out;
}
