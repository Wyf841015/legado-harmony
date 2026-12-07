/**
 * FB2 解析器 —— FictionBook 2.0（XML 单文件电子书，俄语区与中文网文转换工具常见）。
 *
 * **完全自研，未引入任何第三方代码**：FB2 是普通 XML，建树复用本工程的
 * `HtmlParser.parseXml`（RSS 已在用），章节切分与内嵌图片解码都是自己写的。
 * 因此本文件不产生任何新的许可证义务（详见 NOTICE.md §2 说明）。
 *
 * 格式要点（FB2 2.0 规范）：
 *   · `<description><title-info>` 里有 `book-title` / `author` / `annotation` / `coverpage`
 *   · `<body>` 可多个，正文由嵌套 `<section>` 组成，`<section><title><p>` 是章名
 *   · 图片以 `<binary id="x.jpg" content-type="image/jpeg">BASE64</binary>` 内嵌，
 *     正文用 `<image l:href="#x.jpg"/>` 引用
 *
 * 章节策略：深度优先把 section 扁平化，每个 section 一章；正文 = 该 section 下
 * （不含子 section、不含自身 title）的全部 `<p>` / `<subtitle>` / `<cite>` 文本。
 */
import { BookChapter } from '../core/BookChapter';
import { Codec } from '../utils/Codec';
import { FileUtils } from '../utils/FileUtils';
import { HtmlNode } from '../rule/html/HtmlNode';
import { HtmlParser } from '../rule/html/HtmlParser';

/** 内嵌图片落盘目录名 */
const FB2_IMAGE_DIR: string = 'fb2-images';
/** 章节数上限（防畸形文件把目录撑爆） */
const FB2_MAX_SECTIONS: number = 5000;
/** 单个 base64 图片上限（解码后字节） */
const FB2_MAX_IMAGE_BYTES: number = 20 * 1024 * 1024;
/** 找不到章名时的兜底前缀 */
const FB2_FALLBACK_TITLE: string = '第 ';
/** XML 解析深度上限 */
const FB2_MAX_DEPTH: number = 200;

export class Fb2ParseResult {
  title: string = '';
  author: string = '';
  intro: string = '';
  chapters: BookChapter[] = [];
  /** 封面图片落盘路径（没有则空串） */
  coverPath: string = '';
  /** 是否图片书（FB2 一般是文本，只有纯图册才为 true） */
  imageBook: boolean = false;
  /** 非空 = 解析失败 */
  error: string = '';
  warnings: string[] = [];
}

export class Fb2ParseOptions {
  bookUrl: string = '';
  bookName: string = '';
  /** 图片输出目录（默认 <filesDir>/fb2-images/<md5>） */
  imageDir: string = '';
  /** 是否抽取内嵌图片（默认 true） */
  extractImages: boolean = true;
}

export class Fb2Parser {
  static defaultOptions(bookUrl: string): Fb2ParseOptions {
    const opts: Fb2ParseOptions = new Fb2ParseOptions();
    opts.bookUrl = bookUrl;
    opts.imageDir = FileUtils.getPath(FileUtils.filesDir(), [FB2_IMAGE_DIR, Codec.md5(bookUrl)]);
    return opts;
  }

  static async parseFile(filePath: string, options: Fb2ParseOptions | null): Promise<Fb2ParseResult> {
    const opts: Fb2ParseOptions = Fb2Parser.normalize(options, filePath);
    const result: Fb2ParseResult = new Fb2ParseResult();
    let text: string = '';
    try {
      text = await FileUtils.readTextAuto(filePath);
    } catch (raw) {
      result.error = '读取失败：' + (raw as Error).message;
      return result;
    }
    if (text.length === 0) {
      result.error = '文件为空：' + filePath;
      return result;
    }
    // BOM 会让根元素名带 \uFEFF，parseXml 建树后找不到 FictionBook
    if (text.charCodeAt(0) === 0xFEFF) {
      text = text.substring(1);
    }
    if (text.indexOf('<FictionBook') < 0) {
      result.error = '不是 FB2 文件：找不到 <FictionBook> 根元素';
      return result;
    }
    let root: HtmlNode;
    try {
      root = HtmlParser.parseXml(text, filePath);
    } catch (raw) {
      result.error = 'FB2 XML 解析失败：' + (raw as Error).message;
      return result;
    }
    const book: HtmlNode | null = Fb2Parser.findFirst(root, 'FictionBook', 0);
    if (book === null) {
      result.error = 'FB2 结构异常：找不到 FictionBook 节点';
      return result;
    }
    // ── 元数据 ──
    Fb2Parser.readTitleInfo(book, result);
    // ── 内嵌图片（先落盘，正文引用时按 id 查） ──
    const imageMap: Map<string, string> = new Map<string, string>();
    if (opts.extractImages) {
      await Fb2Parser.extractBinaries(book, opts.imageDir, imageMap, result);
    }
    // ── 章节 ──
    const bodies: HtmlNode[] = Fb2Parser.findAll(book, 'body', 0);
    const sections: HtmlNode[] = [];
    for (let i = 0; i < bodies.length; i++) {
      Fb2Parser.collectSections(bodies[i], sections, 0);
    }
    if (sections.length === 0) {
      result.error = 'FB2 里没有正文 section（文件可能只有元数据）';
      return result;
    }
    const chapterList: BookChapter[] = [];
    for (let i = 0; i < sections.length && i < FB2_MAX_SECTIONS; i++) {
      const sec: HtmlNode = sections[i];
      const title: string = Fb2Parser.sectionTitle(sec);
      const chapter: BookChapter = new BookChapter();
      chapter.index = chapterList.length;
      chapter.bookUrl = opts.bookUrl;
      chapter.title = title.length > 0 ? title : (FB2_FALLBACK_TITLE + (chapterList.length + 1) + ' 节');
      chapter.url = Codec.md5(opts.bookUrl + '#' + chapter.index + chapter.title);
      // 该 section 直接引用的图片（`<image l:href="#id"/>`）写进 resourceUrl
      const imgs: string[] = Fb2Parser.sectionImages(sec, imageMap);
      if (imgs.length > 0) {
        chapter.resourceUrl = JSON.stringify(imgs);
      }
      const plain: string = Fb2Parser.sectionText(sec);
      chapter.wordCount = plain.length + ' 字';
      chapterList.push(chapter);
    }
    result.chapters = chapterList;
    result.title = opts.bookName.length > 0 ? opts.bookName : result.title;
    // 封面：coverpage 引用的那张
    if (imageMap.size > 0) {
      const coverId: string = Fb2Parser.coverImageId(book);
      if (coverId.length > 0) {
        const p: string | undefined = imageMap.get(coverId);
        if (p !== undefined) {
          result.coverPath = p;
        }
      }
    }
    // 图片书判定：平均每章引用的图片数 >= 1 且正文极短（纯图册）
    let totalImgs: number = 0;
    let totalChars: number = 0;
    for (let i = 0; i < chapterList.length; i++) {
      totalChars += Number(chapterList[i].wordCount.replace(' 字', '')) || 0;
      const raw: string = chapterList[i].resourceUrl;
      if (raw.length > 2) {
        try {
          const arr: ESObject[] = JSON.parse(raw) as ESObject[];
          totalImgs += arr.length;
        } catch (e) {
          // resourceUrl 不是数组就忽略
        }
      }
    }
    result.imageBook = totalImgs >= chapterList.length && totalChars < totalImgs * 200;
    return result;
  }

  /** 取某一章正文（重新解析 XML —— FB2 是单文件，没有字节偏移可切） */
  static async readChapterContent(filePath: string, chapter: BookChapter,
    options: Fb2ParseOptions | null): Promise<string> {
    let text: string = await FileUtils.readTextAuto(filePath);
    if (text.charCodeAt(0) === 0xFEFF) {
      text = text.substring(1);
    }
    const root: HtmlNode = HtmlParser.parseXml(text, filePath);
    const book: HtmlNode | null = Fb2Parser.findFirst(root, 'FictionBook', 0);
    if (book === null) {
      return '';
    }
    const bodies: HtmlNode[] = Fb2Parser.findAll(book, 'body', 0);
    const sections: HtmlNode[] = [];
    for (let i = 0; i < bodies.length; i++) {
      Fb2Parser.collectSections(bodies[i], sections, 0);
    }
    if (chapter.index < 0 || chapter.index >= sections.length) {
      return '';
    }
    return Fb2Parser.sectionText(sections[chapter.index]);
  }

  // ────────────────────────── 内部 ──────────────────────────

  private static normalize(options: Fb2ParseOptions | null, filePath: string): Fb2ParseOptions {
    const base: Fb2ParseOptions = Fb2Parser.defaultOptions(filePath);
    if (options === null || options === undefined) {
      return base;
    }
    if (options.bookUrl.length > 0) {
      base.bookUrl = options.bookUrl;
      base.imageDir = options.imageDir.length > 0
        ? options.imageDir
        : FileUtils.getPath(FileUtils.filesDir(), [FB2_IMAGE_DIR, Codec.md5(options.bookUrl)]);
    }
    base.bookName = options.bookName;
    if (options.imageDir.length > 0) {
      base.imageDir = options.imageDir;
    }
    base.extractImages = options.extractImages !== false;
    return base;
  }

  /** 按本地名（剥命名空间前缀）找第一个后代 */
  private static findFirst(node: HtmlNode, name: string, depth: number): HtmlNode | null {
    if (depth > FB2_MAX_DEPTH) {
      return null;
    }
    const kids: HtmlNode[] = node.children();
    for (let i = 0; i < kids.length; i++) {
      const kid: HtmlNode = kids[i];
      if (!kid.isElement()) {
        continue;
      }
      if (Fb2Parser.localName(kid.tagName) === name) {
        return kid;
      }
      const deeper: HtmlNode | null = Fb2Parser.findFirst(kid, name, depth + 1);
      if (deeper !== null) {
        return deeper;
      }
    }
    return null;
  }

  /** 找所有同名后代 */
  private static findAll(node: HtmlNode, name: string, depth: number): HtmlNode[] {
    const out: HtmlNode[] = [];
    if (depth > FB2_MAX_DEPTH) {
      return out;
    }
    const kids: HtmlNode[] = node.children();
    for (let i = 0; i < kids.length; i++) {
      const kid: HtmlNode = kids[i];
      if (!kid.isElement()) {
        continue;
      }
      if (Fb2Parser.localName(kid.tagName) === name) {
        out.push(kid);
      }
      const deeper: HtmlNode[] = Fb2Parser.findAll(kid, name, depth + 1);
      for (let k = 0; k < deeper.length; k++) {
        out.push(deeper[k]);
      }
    }
    return out;
  }

  /** 剥 `l:` / `xlink:` 这类命名空间前缀 */
  private static localName(tagName: string): string {
    const idx: number = tagName.indexOf(':');
    return idx >= 0 ? tagName.substring(idx + 1) : tagName;
  }

  /** title-info 里的书名/作者/简介 */
  private static readTitleInfo(book: HtmlNode, result: Fb2ParseResult): void {
    const info: HtmlNode | null = Fb2Parser.findFirst(book, 'title-info', 0);
    if (info === null) {
      return;
    }
    const titleNode: HtmlNode | null = Fb2Parser.findFirst(info, 'book-title', 0);
    if (titleNode !== null) {
      result.title = titleNode.text().trim();
    }
    // 作者可能多个，取第一个非空的
    const authors: HtmlNode[] = Fb2Parser.findAll(info, 'author', 0);
    const names: string[] = [];
    for (let i = 0; i < authors.length; i++) {
      const first: HtmlNode | null = Fb2Parser.findFirst(authors[i], 'first-name', 0);
      const last: HtmlNode | null = Fb2Parser.findFirst(authors[i], 'last-name', 0);
      const nick: HtmlNode | null = Fb2Parser.findFirst(authors[i], 'nickname', 0);
      let full: string = '';
      if (first !== null) {
        full += first.text().trim();
      }
      if (last !== null) {
        full += (full.length > 0 ? ' ' : '') + last.text().trim();
      }
      if (full.length === 0 && nick !== null) {
        full = nick.text().trim();
      }
      if (full.length > 0) {
        names.push(full);
      }
    }
    result.author = names.join(', ');
    const annotation: HtmlNode | null = Fb2Parser.findFirst(info, 'annotation', 0);
    if (annotation !== null) {
      result.intro = annotation.text().trim();
    }
  }

  /** `<binary id content-type>base64</binary>` → 落盘，id → 路径 */
  private static async extractBinaries(book: HtmlNode, imageDir: string,
    out: Map<string, string>, result: Fb2ParseResult): Promise<void> {
    const bins: HtmlNode[] = Fb2Parser.findAll(book, 'binary', 0);
    if (bins.length === 0) {
      return;
    }
    if (!(await FileUtils.makeDirs(imageDir))) {
      result.warnings.push('图片目录创建失败：' + imageDir);
      return;
    }
    let saved: number = 0;
    for (let i = 0; i < bins.length; i++) {
      const bin: HtmlNode = bins[i];
      const id: string = bin.attributes().get('id') ?? '';
      if (id.length === 0) {
        continue;
      }
      const ctype: string = bin.attributes().get('content-type') ?? '';
      const b64: string = bin.text().replace(/[\r\n\s]/g, '');
      if (b64.length === 0) {
        continue;
      }
      let bytes: Uint8Array;
      try {
        bytes = Codec.base64DecodeBytes(b64);
      } catch (raw) {
        if (result.warnings.length < 20) {
          result.warnings.push('图片 ' + id + ' base64 解码失败，已跳过');
        }
        continue;
      }
      if (bytes.length === 0 || bytes.length > FB2_MAX_IMAGE_BYTES) {
        continue;
      }
      const ext: string = Fb2Parser.extOf(ctype, id);
      const dest: string = FileUtils.getPath(imageDir,
        ['img' + saved + '_' + Codec.md5(id).substring(0, 8) + '.' + ext]);
      if (await FileUtils.writeBytes(dest, bytes)) {
        out.set(id, dest);
        saved++;
      }
    }
  }

  /** content-type 或 id 后缀推扩展名 */
  private static extOf(contentType: string, id: string): string {
    const ct: string = contentType.toLowerCase();
    if (ct.indexOf('png') >= 0) {
      return 'png';
    }
    if (ct.indexOf('gif') >= 0) {
      return 'gif';
    }
    if (ct.indexOf('webp') >= 0) {
      return 'webp';
    }
    if (ct.indexOf('svg') >= 0) {
      return 'svg';
    }
    const dot: number = id.lastIndexOf('.');
    if (dot > 0 && dot < id.length - 1) {
      const fromId: string = id.substring(dot + 1).toLowerCase();
      if (fromId === 'png' || fromId === 'gif' || fromId === 'webp' || fromId === 'svg') {
        return fromId;
      }
    }
    return 'jpg';
  }

  /** 深度优先收集所有 section（不收集 title 内部的） */
  private static collectSections(node: HtmlNode, out: HtmlNode[], depth: number): void {
    if (depth > FB2_MAX_DEPTH || out.length >= FB2_MAX_SECTIONS) {
      return;
    }
    const kids: HtmlNode[] = node.children();
    for (let i = 0; i < kids.length; i++) {
      const kid: HtmlNode = kids[i];
      if (!kid.isElement()) {
        continue;
      }
      if (Fb2Parser.localName(kid.tagName) === 'section') {
        out.push(kid);
      }
      Fb2Parser.collectSections(kid, out, depth + 1);
    }
  }

  /** 章名：section 直接子节点里的第一个 `<title>` 的文本 */
  private static sectionTitle(sec: HtmlNode): string {
    const kids: HtmlNode[] = sec.children();
    for (let i = 0; i < kids.length; i++) {
      const kid: HtmlNode = kids[i];
      if (kid.isElement() && Fb2Parser.localName(kid.tagName) === 'title') {
        return kid.text().replace(/\s+/g, ' ').trim();
      }
    }
    return '';
  }

  /** 该 section 直接引用的图片路径（按出现顺序去重） */
  private static sectionImages(sec: HtmlNode, imageMap: Map<string, string>): string[] {
    const out: string[] = [];
    const seen: Set<string> = new Set<string>();
    const walk = (node: HtmlNode, depth: number): void => {
      if (depth > FB2_MAX_DEPTH) {
        return;
      }
      const kids: HtmlNode[] = node.children();
      for (let i = 0; i < kids.length; i++) {
        const kid: HtmlNode = kids[i];
        if (!kid.isElement()) {
          continue;
        }
        if (Fb2Parser.localName(kid.tagName) === 'image') {
          const attrs: Map<string, string> = kid.attributes();
          // 引用可能写成 l:href / xlink:href / href
          let href: string = attrs.get('l:href') ?? attrs.get('xlink:href') ?? attrs.get('href') ?? '';
          if (href.startsWith('#')) {
            href = href.substring(1);
          }
          const p: string | undefined = imageMap.get(href);
          if (href.length > 0 && p !== undefined && !seen.has(p)) {
            seen.add(p);
            out.push(p);
          }
          continue;
        }
        walk(kid, depth + 1);
      }
    };
    walk(sec, 0);
    return out;
  }

  /** 封面图 id：`<coverpage><image l:href="#id"/></coverpage>` */
  private static coverImageId(book: HtmlNode): string {
    const cover: HtmlNode | null = Fb2Parser.findFirst(book, 'coverpage', 0);
    if (cover === null) {
      return '';
    }
    const img: HtmlNode | null = Fb2Parser.findFirst(cover, 'image', 0);
    if (img === null) {
      return '';
    }
    const attrs: Map<string, string> = img.attributes();
    let href: string = attrs.get('l:href') ?? attrs.get('xlink:href') ?? attrs.get('href') ?? '';
    if (href.startsWith('#')) {
      href = href.substring(1);
    }
    return href;
  }

  /**
   * 该 section 的纯文本（不含子 section、不含自身 title）。
   * 段落之间用空行分隔，与 TXT 的段落口径一致。
   */
  private static sectionText(sec: HtmlNode): string {
    const parts: string[] = [];
    const walk = (node: HtmlNode, depth: number): void => {
      if (depth > FB2_MAX_DEPTH) {
        return;
      }
      const kids: HtmlNode[] = node.children();
      for (let i = 0; i < kids.length; i++) {
        const kid: HtmlNode = kids[i];
        if (!kid.isElement()) {
          continue;
        }
        const name: string = Fb2Parser.localName(kid.tagName);
        // 子 section / title / 图片 不并入本章正文
        if (name === 'section' || name === 'title' || name === 'image' || name === 'binary') {
          continue;
        }
        if (name === 'p' || name === 'subtitle' || name === 'cite' || name === 'text-author'
          || name === 'v' || name === 'empty-line') {
          const t: string = kid.text().replace(/\r/g, '').trim();
          if (t.length > 0) {
            parts.push(t);
          } else if (name === 'empty-line') {
            parts.push('');
          }
          continue;
        }
        walk(kid, depth + 1);
      }
    };
    walk(sec, 0);
    return parts.join('\n\n');
  }
}
