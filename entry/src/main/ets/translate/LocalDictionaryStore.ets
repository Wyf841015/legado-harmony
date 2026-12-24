/**
 * 本地词典存储与查询（StarDict .ifo/.idx/.dict）。
 *
 * 词典放在 filesDir/local_dicts/<id>/，DictRule.urlRule 用 local://<id> 标记；
 * 导入入口：字典规则页选择包含 .ifo/.idx/.dict 的 ZIP。查询走 RuleDictQuery，
 * 与在线字典共用同一套 DictLookup 合并/排序。
 */
import { fileIo as fs } from '@kit.CoreFileKit';
import zlib from '@ohos.zlib';
import { FileUtils } from '../utils/FileUtils';
import { DictEntry } from './DictLookup';
import {
  StarDictInfo, StarDictIndexEntry, parseStarDictIdx, extractStarDictDefinition
} from './StarDict';

export const LOCAL_DICT_PREFIX: string = 'local://';
export const LOCAL_DICT_DIR_NAME: string = 'local_dicts';
/** 词典 ZIP 导入的安全上限（避免异常压缩包拖垮内存/存储） */
const LOCAL_DICT_ZIP_MAX_BYTES: number = 200 * 1024 * 1024;
const LOCAL_DICT_MAX_FILES: number = 500;
const LOCAL_DICT_MAX_UNPACKED_BYTES: number = 512 * 1024 * 1024;

export class LocalDictImportItem {
  id: string = '';
  name: string = '';
  wordCount: number = 0;
}

export class LocalDictImportResult {
  ok: boolean = false;
  items: LocalDictImportItem[] = [];
  error: string = '';
}

class LoadedStarDict {
  info: StarDictInfo = new StarDictInfo();
  dictBytes: Uint8Array = new Uint8Array(0);
  byLower: Map<string, StarDictIndexEntry[]> = new Map<string, StarDictIndexEntry[]>();
}

export function localDictIdFromUrl(urlRule: string): string {
  const text: string = urlRule.trim();
  if (!text.startsWith(LOCAL_DICT_PREFIX)) {
    return '';
  }
  return text.substring(LOCAL_DICT_PREFIX.length).trim();
}

export class LocalDictionaryStore {
  private static cache: Map<string, LoadedStarDict> = new Map<string, LoadedStarDict>();

  static rootDir(): string {
    return FileUtils.getPath(FileUtils.filesDir(), [LOCAL_DICT_DIR_NAME]);
  }

  static dictDir(id: string): string {
    const safe: string = id.replace(/[^A-Za-z0-9_-]/g, '');
    return FileUtils.getPath(LocalDictionaryStore.rootDir(), [safe]);
  }

  /** 导入包含 StarDict 文件的 ZIP；支持一个 ZIP 里含多本词典 */
  static async importZip(uri: string): Promise<LocalDictImportResult> {
    const result = new LocalDictImportResult();
    const stamp: number = Date.now();
    const cacheDir: string = FileUtils.cacheDir();
    if (cacheDir.length === 0) {
      result.error = '缓存目录不可用';
      return result;
    }
    const zipPath: string = FileUtils.getPath(cacheDir, [`local_dict_${stamp}.zip`]);
    const tmpDir: string = FileUtils.getPath(cacheDir, [`local_dict_${stamp}`]);
    try {
      // 先读 URI 字节落到可解压的沙箱路径
      const srcFile: fs.File = fs.openSync(uri, fs.OpenMode.READ_ONLY);
      let bytes: Uint8Array;
      try {
        const stat: fs.Stat = fs.statSync(srcFile.fd);
        if (stat.size > LOCAL_DICT_ZIP_MAX_BYTES) {
          result.error = '词典 ZIP 过大（上限 200MB）';
          return result;
        }
        const buf: ArrayBuffer = new ArrayBuffer(stat.size);
        const readLen: number = fs.readSync(srcFile.fd, buf);
        if (readLen !== stat.size) {
          result.error = '读取词典 ZIP 不完整';
          return result;
        }
        bytes = new Uint8Array(buf.slice(0, readLen));
      } finally {
        fs.closeSync(srcFile);
      }
      if (!await FileUtils.writeBytes(zipPath, bytes)) {
        result.error = '保存词典 ZIP 失败';
        return result;
      }
      await FileUtils.deletePath(tmpDir, true);
      if (!await FileUtils.makeDirs(tmpDir)) {
        result.error = '创建解压目录失败';
        return result;
      }
      await zlib.decompressFile(zipPath, tmpDir, { keepTopLevelFolder: false });
      // fs.listFileSync(recursion=true) 返回带前导 '/' 的相对路径，规范化后再校验
      const rawRel: string[] = fs.listFileSync(tmpDir, { recursion: true });
      const allRel: string[] = [];
      for (let i = 0; i < rawRel.length; i++) {
        let rel: string = rawRel[i].replace(/\\/g, '/');
        while (rel.startsWith('/')) {
          rel = rel.substring(1);
        }
        if (rel.length > 0 && rel !== '.' && rel !== '..') {
          allRel.push(rel);
        }
      }
      if (allRel.length > LOCAL_DICT_MAX_FILES) {
        throw new Error('词典 ZIP 文件过多（上限 500 个）');
      }
      let unpackedBytes: number = 0;
      for (let i = 0; i < allRel.length; i++) {
        const relCheck: string = allRel[i];
        if (relCheck.split('/').indexOf('..') >= 0) {
          throw new Error('词典 ZIP 包含非法路径');
        }
        const fullCheck: string = FileUtils.getPath(tmpDir, [relCheck]);
        try {
          const stCheck: fs.Stat = fs.statSync(fullCheck);
          unpackedBytes += stCheck.size;
        } catch (ignore) {
          // 忽略单个 stat 失败，继续后续校验
        }
        if (unpackedBytes > LOCAL_DICT_MAX_UNPACKED_BYTES) {
          throw new Error('词典 ZIP 解压内容过大（上限 512MB）');
        }
      }
      const allFiles: string[] = allRel.map((rel: string): string => FileUtils.getPath(tmpDir, [rel]));
      const lowerAll: string[] = allRel.map((rel: string): string => rel.toLowerCase());
      const ifoIndexes: number[] = [];
      for (let i = 0; i < lowerAll.length; i++) {
        if (lowerAll[i].endsWith('.ifo')) {
          ifoIndexes.push(i);
        }
      }
      for (let n = 0; n < ifoIndexes.length; n++) {
        const ifoRel: string = allRel[ifoIndexes[n]];
        const ifoPath: string = allFiles[ifoIndexes[n]];
        const baseRel: string = ifoRel.substring(0, ifoRel.length - 4);
        const idxPos: number = lowerAll.indexOf(baseRel.toLowerCase() + '.idx');
        const dictPos: number = lowerAll.indexOf(baseRel.toLowerCase() + '.dict');
        if (idxPos < 0 || dictPos < 0) {
          continue; // 可能是 .idx.gz/.dict.dz，当前不支持
        }
        const ifoText: string = await FileUtils.readText(ifoPath, 'utf-8');
        const info: StarDictInfo | null = StarDictInfo.parse(ifoText);
        if (info === null) {
          continue;
        }
        const id: string = `local_${stamp}_${n}`;
        const targetDir: string = LocalDictionaryStore.dictDir(id);
        const ifoName: string = 'dict.ifo';
        const idxName: string = 'dict.idx';
        const dictName: string = 'dict.dict';
        const written1: boolean = await FileUtils.writeBytes(
          FileUtils.getPath(targetDir, [ifoName]), await FileUtils.readBytes(ifoPath));
        const written2: boolean = await FileUtils.writeBytes(
          FileUtils.getPath(targetDir, [idxName]), await FileUtils.readBytes(allFiles[idxPos]));
        const written3: boolean = await FileUtils.writeBytes(
          FileUtils.getPath(targetDir, [dictName]), await FileUtils.readBytes(allFiles[dictPos]));
        if (!written1 || !written2 || !written3) {
          try {
            await FileUtils.deletePath(targetDir, true);
          } catch (ignore) {
            // 清理半成品失败不影响其它词典
          }
          continue;
        }
        const item = new LocalDictImportItem();
        item.id = id;
        item.name = info.bookname.length > 0 ? info.bookname : ifoRel.replace(/\.ifo$/i, '');
        item.wordCount = info.wordcount;
        result.items.push(item);
      }
      if (result.items.length === 0) {
        result.error = 'ZIP 里没有可用的 StarDict 词典（需要 .ifo/.idx/.dict，暂不支持 .dz/.gz）';
      } else {
        result.ok = true;
      }
    } catch (raw) {
      result.error = '导入本地词典失败：' + String(raw);
    } finally {
      try {
        await FileUtils.deletePath(tmpDir, true);
      } catch (ignore) {
        // 清理失败不影响结果
      }
      try {
        fs.unlinkSync(zipPath);
      } catch (ignore) {
        // 清理失败不影响结果
      }
    }
    return result;
  }

  private static async loadDict(id: string): Promise<LoadedStarDict | null> {
    const cached: LoadedStarDict | undefined = LocalDictionaryStore.cache.get(id);
    if (cached !== undefined) {
      return cached;
    }
    const dir: string = LocalDictionaryStore.dictDir(id);
    try {
      const names: string[] = fs.listFileSync(dir, { recursion: false });
      let ifoName: string = '';
      let idxName: string = '';
      let dictName: string = '';
      for (let i = 0; i < names.length; i++) {
        const lower: string = names[i].toLowerCase();
        if (lower.endsWith('.ifo')) {
          ifoName = names[i];
        } else if (lower.endsWith('.idx')) {
          idxName = names[i];
        } else if (lower.endsWith('.dict')) {
          dictName = names[i];
        }
      }
      if (ifoName.length === 0 || idxName.length === 0 || dictName.length === 0) {
        return null;
      }
      const ifoText: string = await FileUtils.readText(FileUtils.getPath(dir, [ifoName]), 'utf-8');
      const info: StarDictInfo | null = StarDictInfo.parse(ifoText);
      if (info === null) {
        return null;
      }
      const idxBytes: Uint8Array = await FileUtils.readBytes(FileUtils.getPath(dir, [idxName]));
      const dictBytes: Uint8Array = await FileUtils.readBytes(FileUtils.getPath(dir, [dictName]));
      const entries: StarDictIndexEntry[] = parseStarDictIdx(idxBytes, info.idxoffsetbits);
      const loaded = new LoadedStarDict();
      loaded.info = info;
      loaded.dictBytes = dictBytes;
      for (let i = 0; i < entries.length; i++) {
        const key: string = entries[i].word.toLowerCase();
        const arr: StarDictIndexEntry[] | undefined = loaded.byLower.get(key);
        if (arr === undefined) {
          loaded.byLower.set(key, [entries[i]]);
        } else {
          arr.push(entries[i]);
        }
      }
      LocalDictionaryStore.cache.set(id, loaded);
      return loaded;
    } catch (e) {
      return null;
    }
  }

  /** 在本地词典中查询词条；查不到返回空数组，不抛异常 */
  static async query(id: string, word: string, dictName: string, priority: number): Promise<DictEntry[]> {
    const w: string = word.trim();
    if (w.length === 0) {
      return [];
    }
    const loaded: LoadedStarDict | null = await LocalDictionaryStore.loadDict(id);
    if (loaded === null) {
      return [];
    }
    let matches: StarDictIndexEntry[] | undefined = loaded.byLower.get(w.toLowerCase());
    if (matches === undefined) {
      return [];
    }
    const out: DictEntry[] = [];
    for (let i = 0; i < matches.length; i++) {
      const item: StarDictIndexEntry = matches[i];
      const text: string = extractStarDictDefinition(loaded.dictBytes, item);
      if (text.length === 0) {
        continue;
      }
      const entry = new DictEntry(item.word, dictName, priority);
      const lines: string[] = text.split(/\r?\n/);
      for (let k = 0; k < lines.length; k++) {
        const line: string = lines[k].trim();
        if (line.length > 0) {
          entry.definitions.push(line);
        }
      }
      entry.raw = text;
      if (!entry.isEmpty()) {
        out.push(entry);
      }
      if (out.length >= 5) {
        break;
      }
    }
    return out;
  }
}
