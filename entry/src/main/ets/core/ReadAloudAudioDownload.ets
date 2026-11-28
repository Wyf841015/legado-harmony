/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/ReadAloudAudioDownload.kt（1502 字节）
 * 表：read_aloud_audio_downloads（DDL 见 data/db/Schema.ets → SQL_CREATE_READ_ALOUD_AUDIO_DOWNLOAD）
 *
 * 一章的「听书音频**预下载**」记录：音频文件本身落在 filesDir/readAloudAudio/<书的 md5>/ 下，
 * 文件名由「引擎 + 音色 + 倍速 + 句子文本」哈希而来；朗读时先在预下载目录、再在运行时缓存目录
 * 找同名文件，命中就直接播，不再联网合成。
 *
 * ⚠ 与 readaloud/SpeechCache.ets 的分工（两张表/两套目录，别混）：
 *   · 本表（预下载）：提前把一整章合成完落盘，**按章**记账，一次下载整章离线可用；
 *     files 是这一章用到的文件名清单（内容哈希），反推不出「哪一章产出哪些文件」，
 *     不记下来就没法把一章干净地删掉 —— 顺带它就是「这一章下载了几句」。
 *   · SpeechCache（运行时缓存）：播过就留，key = 书 + 章 + 段序 + 引擎 + 音色 + 倍速 + 正文签名，
 *     找不到就现合成一句；它的 key 版本号变动即整体失效，与本表无关。
 *   两者文件名算法一致，所以预下载过的章节能被运行时链路直接复用。
 *
 * 差异：
 *   · Kotlin data class + Room @Entity → 普通 class，无参构造 + 字段全默认值
 *   · 复合主键 (bookUrl, chapterIndex)，没有自己的 id
 *   · `expectedSentenceCount: Int?` → number + 哨兵 READ_ALOUD_EXPECTED_COUNT_UNSET(-1)
 *     （上游 null = 旧版本没记录应下载句数，此时保留文件供播放与续下）
 *   · 上游的三个人工属性（sentenceCount / isComplete / fileNames）→ 方法
 *     （写成方法而不是 getter，toJson 出来的 JSON 才不会多出派生键）
 *   · Long → number
 *
 * 本文件零 import。
 */

/* ══════════════════════════ 常量 ══════════════════════════ */

/** files 列的分隔符（上游 `files.split(',')`） */
export const READ_ALOUD_AUDIO_FILES_SEPARATOR: string = ',';

/** expectedSentenceCount 的「未记录」哨兵，对应上游的 Int? null */
export const READ_ALOUD_EXPECTED_COUNT_UNSET: number = -1;

/** 预下载音频目录名（相对 filesDir；实际路径 = readAloudAudio/<书的 md5>/） */
export const READ_ALOUD_AUDIO_ROOT_DIR: string = 'readAloudAudio';

/* ══════════════════════════ JSON 读写工具 ══════════════════════════ */

/** 取字符串字段；缺失/类型不符 → def */
function readStr(o: Record<string, ESObject>, key: string, def: string): string {
  const v: ESObject = o[key];
  return typeof v === 'string' ? v as string : def;
}

/** 取数值字段（Int 序号 / Long 毫秒）；缺失/类型不符 → def */
function readNum(o: Record<string, ESObject>, key: string, def: number): number {
  const v: ESObject = o[key];
  return typeof v === 'number' ? Math.round(v as number) : def;
}

/* ══════════════════════════ 实体 ══════════════════════════ */

/** 一章的音频预下载记录 */
export class ReadAloudAudioDownload {
  /** 书 URL（复合主键第一列） */
  bookUrl: string = '';

  /** 章节序号（复合主键第二列，0 起） */
  chapterIndex: number = 0;

  /** 章节标题（下载列表里显示用） */
  title: string = '';

  /** 这一章下载到的音频文件名（**不含扩展名**，逗号分隔；空串 = 一句都没下成） */
  files: string = '';

  /** 创建时间（毫秒） */
  createTime: number = 0;

  /**
   * 应该下载的句数；READ_ALOUD_EXPECTED_COUNT_UNSET(-1) = 旧版本没记录（= 上游 null）。
   * 只有它和实际句数相等才算「下全了」，见 isComplete()。
   */
  expectedSentenceCount: number = READ_ALOUD_EXPECTED_COUNT_UNSET;

  /** 这一章已经下载的句数（上游 sentenceCount 属性） */
  sentenceCount(): number {
    return this.fileNames().length;
  }

  /** 这一章下载到的音频文件名（上游 fileNames 属性；跳过空串，容忍连续逗号） */
  fileNames(): string[] {
    const out: string[] = [];
    const parts: string[] = this.files.split(READ_ALOUD_AUDIO_FILES_SEPARATOR);
    for (let i: number = 0; i < parts.length; i++) {
      const name: string = parts[i].trim();
      if (name.length > 0) {
        out.push(name);
      }
    }
    return out;
  }

  /** 是否下全了（上游 isComplete 属性）：句数 > 0 且与应下载句数相等；未记录句数时恒 false */
  isComplete(): boolean {
    const count: number = this.sentenceCount();
    return count > 0 && this.expectedSentenceCount !== READ_ALOUD_EXPECTED_COUNT_UNSET
      && count === this.expectedSentenceCount;
  }

  /** 是否该续下：没下全，且确实还有文件在（旧记录 null 句数也算可续下） */
  isResumable(): boolean {
    return !this.isComplete() && this.files.trim().length > 0;
  }

  /** 追加一个文件名（已存在则忽略，避免重复下载后清单膨胀） */
  appendFile(fileName: string): void {
    const name: string = fileName.trim();
    if (name.length === 0) {
      return;
    }
    const existing: string[] = this.fileNames();
    for (let i: number = 0; i < existing.length; i++) {
      if (existing[i] === name) {
        return;
      }
    }
    existing.push(name);
    this.files = existing.join(READ_ALOUD_AUDIO_FILES_SEPARATOR);
  }

  /** 清空清单（删掉一章的音频后调用，行本身留着以保留「下过又删了」的事实） */
  clearFiles(): void {
    this.files = '';
  }

  /** 复合主键键串 `bookUrl|chapterIndex` */
  identityKey(): string {
    return `${this.bookUrl}|${this.chapterIndex}`;
  }

  /** 从 JSON 还原；脏 JSON 返回默认实例 */
  static fromJson(text: string): ReadAloudAudioDownload {
    const r: ReadAloudAudioDownload = new ReadAloudAudioDownload();
    if (text.trim().length === 0) {
      return r;
    }
    try {
      const o = JSON.parse(text) as Record<string, ESObject>;
      if (o === null || o === undefined) {
        return r;
      }
      r.bookUrl = readStr(o, 'bookUrl', r.bookUrl);
      r.chapterIndex = readNum(o, 'chapterIndex', r.chapterIndex);
      r.title = readStr(o, 'title', r.title);
      r.files = readStr(o, 'files', r.files);
      r.createTime = readNum(o, 'createTime', r.createTime);
      r.expectedSentenceCount = readNum(o, 'expectedSentenceCount', r.expectedSentenceCount);
    } catch (e) {
      return new ReadAloudAudioDownload();
    }
    return r;
  }

  /** 序列化（files 是字符串，句数是派生方法，不会写进 JSON） */
  toJson(): string {
    return JSON.stringify(this);
  }
}
