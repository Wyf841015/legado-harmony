/**
 * 远程书库（WebDAV）视图模型。
 *
 * 上游：ui/book/import/remote/RemoteBookScreen.kt + model/remote/RemoteBookWebDav.kt
 *   —— 列出 WebDAV 上指定目录里的书籍文件，下载后按本地书导入。
 *
 * 本工程的落地方式：
 *   · 目录浏览：WebDavClient.list()（PROPFIND），只显示书籍扩展名 + 子目录；
 *   · 下载：WebDavClient.downloadBytes()（ARRAY_BUFFER，避免 epub/pdf 当文本读坏）；
 *   · 入库：复用 ImportLocalPage 那一套 LocalBookLoader.loadToc + BookRepository.addBook。
 *
 * 纯逻辑（扩展名过滤 / 路径前进后退 / 尺寸格式化 / 文件名去扩展名）放在本文件，
 * 不碰系统 API，可在本机单测。
 */

/** 认作书籍的扩展名（小写，含点） */
export const REMOTE_BOOK_EXTENSIONS: string[] = ['.txt', '.epub', '.mobi', '.azw3', '.pdf', '.umd', '.md'];

/** 一条远程条目（页面渲染用，去掉 DAO/网络字样） */
export class RemoteEntryRow {
  name: string = '';
  /** 相对 WebDAV 根的路径 */
  path: string = '';
  isDir: boolean = false;
  /** 字节数 */
  size: number = 0;
  /** 尺寸展示（如 `1.2 MB`；目录为 `—`） */
  sizeText: string = '';
  /** 是否可导入（书籍文件才 true） */
  importable: boolean = false;

  constructor(name: string, path: string, isDir: boolean, size: number) {
    this.name = name;
    this.path = path;
    this.isDir = isDir;
    this.size = size;
    this.sizeText = isDir ? '—' : formatBytes(size);
    this.importable = !isDir && isBookFile(name);
  }
}

/** 子串是否以书籍扩展名结尾（大小写不敏感） */
export function isBookFile(name: string): boolean {
  const lower: string = name.toLowerCase();
  for (let i = 0; i < REMOTE_BOOK_EXTENSIONS.length; i++) {
    if (lower.endsWith(REMOTE_BOOK_EXTENSIONS[i])) {
      return true;
    }
  }
  return false;
}

/** 去掉最后一个扩展名 */
export function baseNameOf(fileName: string): string {
  const idx: number = fileName.lastIndexOf('.');
  return idx > 0 ? fileName.substring(0, idx) : fileName;
}

/** 字节数 → 人类可读 */
export function formatBytes(bytes: number): string {
  if (!Number.isFinite(bytes) || bytes <= 0) {
    return '0 B';
  }
  if (bytes < 1024) {
    return `${bytes} B`;
  }
  const kb: number = bytes / 1024;
  if (kb < 1024) {
    return `${kb.toFixed(1)} KB`;
  }
  const mb: number = kb / 1024;
  if (mb < 1024) {
    return `${mb.toFixed(1)} MB`;
  }
  return `${(mb / 1024).toFixed(2)} GB`;
}

/** 路径规范化：去重斜杠、去首尾斜杠；'' 表示根 */
export function normalizeDir(path: string): string {
  let s: string = path.trim();
  while (s.startsWith('/')) {
    s = s.substring(1);
  }
  while (s.endsWith('/')) {
    s = s.substring(0, s.length - 1);
  }
  const parts: string[] = s.split('/');
  const kept: string[] = [];
  for (let i = 0; i < parts.length; i++) {
    const seg: string = parts[i].trim();
    if (seg.length === 0 || seg === '.') {
      continue;
    }
    if (seg === '..') {
      if (kept.length > 0) {
        kept.pop();
      }
      continue;
    }
    kept.push(seg);
  }
  return kept.join('/');
}

/** 进入子目录（已经是完整相对路径时直接用） */
export function joinDir(parent: string, child: string): string {
  const p: string = normalizeDir(parent);
  const c: string = normalizeDir(child);
  if (p.length === 0) {
    return c;
  }
  if (c.length === 0) {
    return p;
  }
  return `${p}/${c}`;
}

/** 上一级（根目录再上还是根） */
export function parentDir(path: string): string {
  const s: string = normalizeDir(path);
  const idx: number = s.lastIndexOf('/');
  if (idx < 0) {
    return '';
  }
  return s.substring(0, idx);
}

/** 面包屑：`a/b/c` → ['a', 'a/b', 'a/b/c'] */
export function breadcrumbsOf(path: string): string[] {
  const s: string = normalizeDir(path);
  if (s.length === 0) {
    return [];
  }
  const parts: string[] = s.split('/');
  const out: string[] = [];
  let acc: string = '';
  for (let i = 0; i < parts.length; i++) {
    acc = acc.length === 0 ? parts[i] : `${acc}/${parts[i]}`;
    out.push(acc);
  }
  return out;
}

/** 排序：目录在前，同类按名字（中文按 Unicode，够用） */
export function sortEntries(rows: RemoteEntryRow[]): RemoteEntryRow[] {
  const copy: RemoteEntryRow[] = rows.slice(0);
  copy.sort((a: RemoteEntryRow, b: RemoteEntryRow): number => {
    if (a.isDir !== b.isDir) {
      return a.isDir ? -1 : 1;
    }
    return a.name < b.name ? -1 : (a.name > b.name ? 1 : 0);
  });
  return copy;
}
