/**
 * 正文内嵌图片的提取与标记。
 *
 * ## 为什么需要"标记段落"这一层
 *
 * 阅读页是**真分页**渲染：`paragraphs: string[]` → 每页若干段 → 逐段 `Text`。
 * 图片要插进这个流里，就不能在渲染层另起一套结构（会跟分页、进度、朗读、选中
 * 全部错位）。这里的做法是把 `<img>` 换成一段**带私有标记的文本**，让它跟着
 * 段落流一起走：
 *
 * ```
 * \u0001IMG\u0001https://site/img/1.jpg
 * ```
 *
 * 好处：分页/进度/缓存完全不用改；坏处：任何"把段落当纯文本"的地方都必须
 * 先过 `stripMarkers()`（朗读、复制、导出），否则会念出 `\u0001IMG\u0001`。
 *
 * ## 与上游的关系
 *
 * 上游把正文当 HTML 交给 `ContentTextView`，图片由 `imageDecoder`
 * （即 `contentRule.imageDecode`）解密后显示。本工程正文是纯文本管线，
 * 所以这里负责：
 *   1. 从 HTML 里按**文档顺序**抽出 `<img src>`；
 *   2. 相对地址按章节 URL 补全；
 *   3. 丢掉不可用的源（`blob:`、空串）；
 *   4. 把标签替换成标记行（保留位置）。
 *
 * 解密（imageDecode）不在这里做 —— 那是 `ImageDecode.evalDecode` 的活，
 * 在真正加载字节时调用。
 */

export class ContentImages {
  /** 图片段落的私有前缀（\u0001 在正常正文里不会出现） */
  static readonly MARKER: string = '\u0001IMG\u0001';

  /** 是不是图片标记段落 */
  static isMarker(paragraph: string): boolean {
    return paragraph.startsWith(ContentImages.MARKER);
  }

  /** 取标记段落里的图片地址（不是标记段返回空串） */
  static urlOf(paragraph: string): string {
    if (!ContentImages.isMarker(paragraph)) {
      return '';
    }
    return paragraph.substring(ContentImages.MARKER.length).trim();
  }

  /**
   * 去掉所有标记（朗读 / 复制 / 导出正文时用）。
   * 标记段落整体丢弃，不做占位。
   */
  static stripMarkers(paragraphs: string[]): string[] {
    const out: string[] = [];
    for (let i = 0; i < paragraphs.length; i++) {
      if (!ContentImages.isMarker(paragraphs[i])) {
        out.push(paragraphs[i]);
      }
    }
    return out;
  }

  /** 纯文本形态：段落用换行拼，标记段落丢掉 */
  static toPlainText(paragraphs: string[]): string {
    return ContentImages.stripMarkers(paragraphs).join('\n');
  }

  /** 本章里的图片地址（按出现顺序，去重） */
  static urlsOf(paragraphs: string[]): string[] {
    const out: string[] = [];
    const seen: Set<string> = new Set<string>();
    for (let i = 0; i < paragraphs.length; i++) {
      const url: string = ContentImages.urlOf(paragraphs[i]);
      if (url.length === 0 || seen.has(url)) {
        continue;
      }
      seen.add(url);
      out.push(url);
    }
    return out;
  }

  /**
   * 把 HTML 里的 `<img>` 换成标记行。
   *
   * @param html    原始正文（可能是 HTML，也可能是纯文本 —— 没有 img 就原样返回）
   * @param baseUrl 章节地址，用来补全相对图片路径
   * @returns 替换后的文本（图片位置变成独立的标记行）
   */
  static inject(html: string, baseUrl: string): string {
    if (html.indexOf('<img') < 0 && html.indexOf('<IMG') < 0) {
      return html;
    }
    let out: string = '';
    let i: number = 0;
    const lower: string = html.toLowerCase();
    while (i < html.length) {
      const start: number = lower.indexOf('<img', i);
      if (start < 0) {
        out += html.substring(i);
        break;
      }
      out += html.substring(i, start);
      const end: number = lower.indexOf('>', start);
      if (end < 0) {
        // 标签没闭合：剩下的都是脏数据，直接保留原文
        out += html.substring(start);
        break;
      }
      const tag: string = html.substring(start, end + 1);
      const src: string = ContentImages.srcOf(tag, baseUrl);
      if (src.length > 0) {
        // 前后各留换行：保证它单独成段（段落是按行切的）
        out += `\n${ContentImages.MARKER}${src}\n`;
      }
      i = end + 1;
    }
    return out;
  }

  /** 从单个 `<img ...>` 标签里取可用地址（补全相对路径；不可用返回空串） */
  static srcOf(tag: string, baseUrl: string): string {
    const raw: string = ContentImages.attrOf(tag, 'src');
    if (raw.length === 0) {
      return '';
    }
    let src: string = raw.trim();
    if (src.length === 0 || src.startsWith('blob:')) {
      return '';
    }
    if (src.startsWith('data:')) {
      return src;   // 内联图片，直接交给解码器
    }
    if (src.startsWith('//')) {
      return `https:${src}`;
    }
    if (src.startsWith('http://') || src.startsWith('https://')) {
      return src;
    }
    if (baseUrl.length === 0) {
      return '';
    }
    try {
      // 手写拼补：`new URL()` 在 ArkTS 里可用，但 base 带非法字符时更易抛错
      if (src.startsWith('/')) {
        const schemeEnd: number = baseUrl.indexOf('://');
        if (schemeEnd < 0) {
          return '';
        }
        const hostEnd: number = baseUrl.indexOf('/', schemeEnd + 3);
        const origin: string = hostEnd < 0 ? baseUrl : baseUrl.substring(0, hostEnd);
        return `${origin}${src}`;
      }
      const slash: number = baseUrl.lastIndexOf('/');
      if (slash < 0) {
        return '';
      }
      return `${baseUrl.substring(0, slash + 1)}${src}`;
    } catch (raw2) {
      return '';
    }
  }

  /** 取标签属性值（单双引号都认，允许属性间无引号外的空格） */
  static attrOf(tag: string, name: string): string {
    const lower: string = tag.toLowerCase();
    const key: string = `${name}=`;
    let from: number = 0;
    while (true) {
      const idx: number = lower.indexOf(key, from);
      if (idx < 0) {
        return '';
      }
      // 必须是独立属性名（前面不是字母/连字符，避免 src 匹配到 data-src）
      const before: string = idx === 0 ? '' : lower.charAt(idx - 1);
      const isAttrStart: boolean = before === '' || before === ' ' || before === '\n'
        || before === '\t' || before === '"' || before === '\'';
      if (!isAttrStart) {
        from = idx + key.length;
        continue;
      }
      let p: number = idx + key.length;
      while (p < tag.length && (tag.charAt(p) === ' ' || tag.charAt(p) === '\t')) {
        p++;
      }
      if (p >= tag.length) {
        return '';
      }
      const quote: string = tag.charAt(p);
      if (quote === '"' || quote === '\'') {
        const close: number = tag.indexOf(quote, p + 1);
        return close > p ? tag.substring(p + 1, close) : '';
      }
      // 无引号：读到空白或 '>' 为止
      let q: number = p;
      while (q < tag.length) {
        const c: string = tag.charAt(q);
        if (c === ' ' || c === '\t' || c === '>' || c === '\n') {
          break;
        }
        q++;
      }
      return tag.substring(p, q);
    }
  }
}
