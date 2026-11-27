/**
 * 漫画章节页解析：把书源 ruleContent 拿到的「内容」变成**有序**的图片地址列表
 *
 * 迁移自 legado:
 *   · app/src/main/java/io/legado/app/help/book/BookHelp.kt
 *       flowImages() / countImagesInContent()      —— imgPattern 抽 <img src>，文档序输出
 *   · app/src/main/java/io/legado/app/utils/NetworkUtils.kt
 *       getAbsoluteURL() / normalizeMediaUrl()     —— 相对地址、协议相对地址、data: 直通
 *   · app/src/main/java/io/legado/app/utils/StringExtensions.kt
 *       isAbsUrl() / isDataUrl()                   —— 地址形态判定
 *
 * 与 Kotlin 侧的差异：
 *   · legado 只认 imgPattern 一条正则（漫画章节内容必然是 HTML）。这里书源的 ruleContent
 *     实测会返回三种形态，故三路解析：HTML / JSON（含嵌套 html 字段）/ 纯文本一行一条。
 *   · legado 保留 data: URI 交给 Coil 解码；漫画模块按约定**跳过** data: URI——
 *     一页 base64 混进页列表会把页数、缓存键、预取窗口全打乱（开关见 MangaParseOptions）。
 *   · java.net.URL(base, rel) 在 ArkTS 没有对应物（@ohos.url 只做绝对地址校验，构造失败即抛），
 *     本文件自带 RFC 3986 §5.2 的 merge + remove_dot_segments 实现，行为与 java.net.URL 对齐。
 *   · 结果里带 fragment 会被丢弃：`#x` 不改变图片本体，留着只会让同一张图产生两个缓存键。
 *   · **不去重、不排序**。同一地址在漫画里确实可能连续出现两次（作者重复贴图），
 *     去重会改变页数 → 页序和阅读进度全错。顺序是硬约束：只过滤非法项 + 重编号。
 *
 * 纯函数模块：不做网络、不做 IO、不碰 DB，全部可观测量都是入参的函数（便于 Node 转译断言）。
 */
import { StringUtils } from '../utils/StringUtils';
import { JsonUtils } from '../utils/JsonUtils';

/**
 * 图片后缀白名单（判定「纯文本里的这一条是不是图片地址」时用）。
 * 与 legado LocalMangaFiles.localMangaImageExtensions 同一套取值。
 */
export const MANGA_IMAGE_EXTENSIONS: string[] = ['jpg', 'jpeg', 'jpe', 'png', 'webp', 'gif', 'avif', 'bmp'];

/**
 * <img> 取址属性优先级。
 * 排在 src 前面的都是懒加载属性——漫画站几乎都是 `src=占位图 + data-src=真图`，
 * 直接取 src 会得到一页灰色 1x1。优先级内第一个「非占位」的值胜出。
 */
const IMAGE_ATTR_PRIORITY: string[] = [
  'data-original', 'data-src', 'data-lazy-src', 'data-echo', 'data-actualsrc',
  'data-url', 'data-lazyload', 'file', 'src'
];

/** 形如 `<img src=…>` 里 srcset 属性名（值形如 `a.jpg 1x, b.jpg 2x`，取第一项） */
const SRCSET_ATTRS: string[] = ['srcset', 'data-srcset'];

/**
 * 占位图特征：正则命中即认为这一项不是真图。
 * 站点常用的几种写法都收进来（空白图/loading 图/tiny png 命名）。
 * 注意：`data:image/…` 不在此列——data URI 要不要保留由 MangaParseOptions.skipDataUri 决定，
 * 在这里顺手丢掉会让那个开关失效（lazy 场景已由属性优先级 cover：data-src 排在 src 前面）。
 */
const PLACEHOLDER_PATTERN: RegExp =
  /(?:^|[/_.-])(?:blank|spacer|placeholder|loading|lazy|grey|gray|transparent|pixel)(?:[/_.-]|$)|^about:blank$/i;

/** `javascript:` / `about:` 这类不是图片的 scheme（命中直接丢弃） */
const NON_IMAGE_SCHEME_PATTERN: RegExp = /^(?:javascript|about|mailto|tel|blob|vbscript):/i;

/** 「带 scheme」判定：`http:` `https:` `file:` `content:` `data:` … */
const SCHEME_PATTERN: RegExp = /^[a-zA-Z][a-zA-Z0-9+.-]*:/;

/** 已知容器键：JSON 里这些键下面的数组最可能就是页列表（优先级高于同名数组） */
const CONTAINER_KEYS: string[] = [
  'images', 'imageList', 'imageUrls', 'pages', 'pageList', 'pageUrls',
  'pics', 'picList', 'urls', 'chapterImages', 'content', 'data', 'list', 'items', 'result'
];

/** 单张图片对象的取址键（顺序即优先级） */
const OBJECT_URL_KEYS: string[] = ['url', 'src', 'image', 'img', 'imageUrl', 'path', 'pic', 'srcUrl', 'href'];

/** JSON 递归深度上限（书源返回的 JSON 一般不深，防恶意/异常结构把栈打爆） */
const JSON_MAX_DEPTH: number = 32;

/** HTML 标签扫描上限（防一个畸形文档把 O(n²) 扫描拖死） */
const MAX_SCAN_TAGS: number = 20000;

/** 一页漫画：`index` 是从 0 开始、连续、递增的页序号（页序即数组序） */
export class MangaPage {
  /** 页序号，0 起，连续无洞 */
  index: number = 0;

  /** 补全后的绝对地址（相对地址已按章节 URL 补全） */
  url: string = '';

  constructor(index: number, url: string) {
    this.index = index;
    this.url = url;
  }
}

/** 解析选项。默认值见 MangaPageParser.defaultOptions() */
export interface MangaParseOptions {
  /** 跳过 data: URI（默认 true；漫画页塞 base64 会击穿缓存与预取策略） */
  skipDataUri: boolean;
  /** 解 HTML 实体（默认 true；`&amp;` 不解会让签名参数失效） */
  decodeEntities: boolean;
  /** 是否把形似图片的裸文件名（`001.jpg`）也当一页（默认 true，纯文本列表需要） */
  acceptBareFileName: boolean;
}

/**
 * 漫画页解析器。全部静态方法，无状态。
 *
 * 入口只有两个：
 *   parse(content, baseUrl) → MangaPage[]（带页序号，UI/状态机直接用）
 *   parseUrls(content, baseUrl) → string[]（只要地址，测试与调试用）
 */
export class MangaPageParser {
  /** 默认选项（每次返回新对象，调用方可随便改） */
  static defaultOptions(): MangaParseOptions {
    const options: MangaParseOptions = {
      skipDataUri: true,
      decodeEntities: true,
      acceptBareFileName: true
    };
    return options;
  }

  // ────────────────────────── 主入口 ──────────────────────────

  /**
   * 解析章节内容 → 有序页列表。
   *
   * @param content 书源 ruleContent 的返回值（HTML / JSON / 纯文本）
   * @param baseUrl 章节地址，用于补全相对地址；空串表示内容里全是绝对地址
   * @returns 页序与 content 中出现的顺序**严格一致**，index 从 0 连续递增
   */
  static parse(content: string, baseUrl: string, options?: MangaParseOptions): MangaPage[] {
    const opts: MangaParseOptions = options === undefined ? MangaPageParser.defaultOptions() : options;
    const refs: string[] = MangaPageParser.collectRefs(content);
    const pages: MangaPage[] = [];
    for (let i = 0; i < refs.length; i++) {
      const one: string = MangaPageParser.normalizeRef(refs[i], opts);
      if (one.length === 0) {
        continue;
      }
      if (opts.skipDataUri && MangaPageParser.isDataUri(one)) {
        continue;
      }
      if (NON_IMAGE_SCHEME_PATTERN.test(one)) {
        continue;
      }
      const absolute: string = MangaPageParser.resolveUrl(baseUrl, one);
      if (absolute.length === 0) {
        continue;
      }
      if (!opts.acceptBareFileName && !MangaPageParser.isAbsoluteUrl(absolute)
        && !MangaPageParser.isRootRelative(one)) {
        continue;
      }
      pages.push(new MangaPage(pages.length, absolute));
    }
    return pages;
  }

  /** 只要地址列表（等价 parse() 后取 url，测试与其他调用方用） */
  static parseUrls(content: string, baseUrl: string, options?: MangaParseOptions): string[] {
    const pages: MangaPage[] = MangaPageParser.parse(content, baseUrl, options);
    const urls: string[] = [];
    for (let i = 0; i < pages.length; i++) {
      urls.push(pages[i].url);
    }
    return urls;
  }

  /** 页数（legado countImagesInContent 的等价物：口径与 parse 完全一致） */
  static countImages(content: string, baseUrl: string, options?: MangaParseOptions): number {
    return MangaPageParser.parse(content, baseUrl, options).length;
  }

  // ────────────────────────── 三路内容识别 ──────────────────────────

  /**
   * 按内容形态抽取原始地址（未补全、未过滤）。
   * 顺序 = 文档序：HTML 按标签出现顺序，JSON 按深度优先遍历顺序，纯文本按行/词顺序。
   *
   * 判定顺序是 **JSON → HTML → 纯文本**，不是 HTML 优先：
   * 书源常返回 `{"data":{"content":"<img src=\"1.jpg\">"}}`，若先跑 HTML 扫描，
   * 扫的是带转义的 JSON 源码，会抽出 `\"1.jpg\"` 这种带引号和反斜杠的假地址。
   */
  private static collectRefs(content: string): string[] {
    const text: string = content === null || content === undefined ? '' : content.trim();
    if (text.length === 0) {
      return [];
    }
    // ① JSON（含嵌套的 HTML 字符串：由 collectLooseRefs 二次抽取）
    if (JsonUtils.isJson(text)) {
      const jsonRefs: string[] = MangaPageParser.collectJsonRefs(text);
      if (jsonRefs.length > 0) {
        return jsonRefs;
      }
    }
    // ② HTML：有 <img> 就按文档序抽
    if (MangaPageParser.looksLikeHtml(text)) {
      const htmlRefs: string[] = [];
      MangaPageParser.collectHtmlRefs(text, htmlRefs);
      if (htmlRefs.length > 0) {
        return htmlRefs;
      }
      // HTML 里一张图都没有（例如整章就是一段 <a> 列表或纯文本夹在模板里）→ 走文本兜底
    }
    // ③ 纯文本：一行/一段一个地址
    return MangaPageParser.collectPlainRefs(text);
  }

  /** 是否是 HTML 片段（有标签起始符即算，不要求整段合法） */
  static looksLikeHtml(text: string): boolean {
    if (text.length === 0) {
      return false;
    }
    return /<[a-zA-Z!/]/.test(text);
  }

  // ────────────────────────── ① HTML ──────────────────────────

  /** 扫描整段 HTML 的 <img>/<source> 取址，按标签出现顺序写入 out */
  private static collectHtmlRefs(html: string, out: string[]): void {
    const length: number = html.length;
    let cursor: number = 0;
    let scanned: number = 0;
    while (cursor < length && scanned < MAX_SCAN_TAGS) {
      const open: number = html.indexOf('<', cursor);
      if (open < 0) {
        break;
      }
      cursor = open + 1;
      // 读标签名
      let nameEnd: number = cursor;
      while (nameEnd < length && MangaPageParser.isTagNameChar(html.charCodeAt(nameEnd))) {
        nameEnd++;
      }
      const tagName: string = html.substring(cursor, nameEnd).toLowerCase();
      if (tagName !== 'img' && tagName !== 'source' && tagName !== 'image') {
        continue;
      }
      const tagEnd: number = MangaPageParser.findTagEnd(html, nameEnd);
      if (tagEnd < 0) {
        break;
      }
      scanned++;
      const attrs: Map<string, string> = MangaPageParser.parseAttributes(html.substring(nameEnd, tagEnd));
      const ref: string = MangaPageParser.pickImageRef(attrs);
      if (ref.length > 0) {
        out.push(ref);
      }
      cursor = tagEnd + 1;
    }
  }

  private static isTagNameChar(code: number): boolean {
    const isLower: boolean = code >= 97 && code <= 122;
    const isUpper: boolean = code >= 65 && code <= 90;
    const isDigit: boolean = code >= 48 && code <= 57;
    return isLower || isUpper || isDigit || code === 45 || code === 58;
  }

  /** 找标签结束的 '>'（跳过引号内的 '>'）；找不到返回 -1 */
  private static findTagEnd(html: string, from: number): number {
    let quote: string = '';
    for (let i = from; i < html.length; i++) {
      const ch: string = html.charAt(i);
      if (quote.length > 0) {
        if (ch === quote) {
          quote = '';
        }
        continue;
      }
      if (ch === '"' || ch === '\'') {
        quote = ch;
        continue;
      }
      if (ch === '>') {
        return i;
      }
    }
    return -1;
  }

  /**
   * 解析标签体里的属性（不依赖 DOM 解析器：只要 k="v" / k='v' / k=v 三种写法）。
   * 属性名统一小写；同名重复出现时后者覆盖前者（与浏览器行为一致）。
   */
  private static parseAttributes(body: string): Map<string, string> {
    const attrs: Map<string, string> = new Map<string, string>();
    const length: number = body.length;
    let i: number = 0;
    while (i < length) {
      // 跳空白与自闭合斜杠
      let code: number = body.charCodeAt(i);
      while (i < length && (MangaPageParser.isSpaceCode(code) || code === 47)) {
        i++;
        code = i < length ? body.charCodeAt(i) : -1;
      }
      if (i >= length) {
        break;
      }
      // 属性名
      const nameStart: number = i;
      while (i < length) {
        code = body.charCodeAt(i);
        if (MangaPageParser.isSpaceCode(code) || code === 61) {
          break;
        }
        i++;
      }
      const name: string = body.substring(nameStart, i).toLowerCase();
      // 跳空白
      while (i < length && MangaPageParser.isSpaceCode(body.charCodeAt(i))) {
        i++;
      }
      if (i >= length || body.charCodeAt(i) !== 61) {
        // 无值属性（例如 `loading`）：记空串，便于 `src=""` 与无 src 区分
        if (name.length > 0 && !attrs.has(name)) {
          attrs.set(name, '');
        }
        continue;
      }
      i++; // 跳过 '='
      while (i < length && MangaPageParser.isSpaceCode(body.charCodeAt(i))) {
        i++;
      }
      let value: string = '';
      if (i < length) {
        const quoteCode: number = body.charCodeAt(i);
        if (quoteCode === 34 || quoteCode === 39) {
          const quote: string = body.charAt(i);
          const valueStart: number = i + 1;
          const valueEnd: number = body.indexOf(quote, valueStart);
          if (valueEnd < 0) {
            value = body.substring(valueStart);
            i = length;
          } else {
            value = body.substring(valueStart, valueEnd);
            i = valueEnd + 1;
          }
        } else {
          const valueStart: number = i;
          while (i < length && !MangaPageParser.isSpaceCode(body.charCodeAt(i))) {
            i++;
          }
          value = body.substring(valueStart, i);
        }
      }
      if (name.length > 0) {
        attrs.set(name, value);
      }
    }
    return attrs;
  }

  private static isSpaceCode(code: number): boolean {
    return code === 32 || code === 9 || code === 10 || code === 13 || code === 12 || code === 11;
  }

  /** 按优先级挑出这一张图的真地址；全是占位图时返回空串 */
  private static pickImageRef(attrs: Map<string, string>): string {
    for (let i = 0; i < IMAGE_ATTR_PRIORITY.length; i++) {
      const value: string | undefined = attrs.get(IMAGE_ATTR_PRIORITY[i]);
      if (value === undefined) {
        continue;
      }
      const candidate: string = MangaPageParser.firstSrcSetUrl(value, false);
      if (candidate.length === 0 || MangaPageParser.isPlaceholder(candidate)) {
        continue;
      }
      return candidate;
    }
    // srcset 兜底（`<source srcset>` 常见于 <picture> 结构）
    for (let i = 0; i < SRCSET_ATTRS.length; i++) {
      const value: string | undefined = attrs.get(SRCSET_ATTRS[i]);
      if (value === undefined) {
        continue;
      }
      const candidate: string = MangaPageParser.firstSrcSetUrl(value, true);
      if (candidate.length === 0 || MangaPageParser.isPlaceholder(candidate)) {
        continue;
      }
      return candidate;
    }
    return '';
  }

  /** srcset 取值：`a.jpg 1x, b.jpg 2x` → `a.jpg`；普通属性只做 trim（查询串里可能有逗号） */
  private static firstSrcSetUrl(value: string, isSrcSet: boolean): string {
    let s: string = value.trim();
    if (s.length === 0) {
      return '';
    }
    if (isSrcSet) {
      const comma: number = s.indexOf(',');
      if (comma >= 0) {
        s = s.substring(0, comma).trim();
      }
      const space: number = s.indexOf(' ');
      if (space >= 0) {
        s = s.substring(0, space).trim();
      }
    }
    return s;
  }

  /** 是否占位图（空白图 / loading 图 / 内联 base64 / about:blank） */
  static isPlaceholder(ref: string): boolean {
    const s: string = ref.trim();
    if (s.length === 0) {
      return true;
    }
    return PLACEHOLDER_PATTERN.test(s);
  }

  // ────────────────────────── ② JSON ──────────────────────────

  /**
   * 解析 JSON。先找「图片字符串数组」（含容器键优先），找不到再按文档序收集所有像图片的字符串。
   * 这样 `{"code":0,"data":{"images":["1.jpg","2.jpg"]}}` 与 `["1.jpg","2.jpg"]` 同解，
   * 而带一堆元数据的对象（封面、作者头像…）不会把封面当成第一页——只有兜底路径才会全收。
   */
  private static collectJsonRefs(text: string): string[] {
    const parsed: ESObject = JsonUtils.parseValue(text);
    if (parsed === null || parsed === undefined) {
      return [];
    }
    const direct: string[] | null = MangaPageParser.findImageArray(parsed, 0, false);
    if (direct !== null && direct.length > 0) {
      return direct;
    }
    const loose: string[] = [];
    MangaPageParser.collectLooseRefs(parsed, loose, 0);
    return loose;
  }

  /**
   * 递归找「同构的图片字符串数组」：所有元素都是字符串，且非空元素里至少有一条像图片地址、
   * 其余空白项被忽略。命中就返回该数组里的图片字符串（保持原序）。
   * @param inContainer 当前节点是否位于已知容器键下（决定同级数组的优先级）
   */
  private static findImageArray(value: ESObject, depth: number, inContainer: boolean): string[] | null {
    if (depth > JSON_MAX_DEPTH || value === null || value === undefined) {
      return null;
    }
    const kind: string = typeof value;
    if (kind !== 'object') {
      return null;
    }
    if (Array.isArray(value)) {
      const arr: ESObject[] = value as ESObject[];
      const strings: string[] = MangaPageParser.asImageStringArray(arr);
      if (strings.length > 0) {
        return strings;
      }
      for (let i = 0; i < arr.length; i++) {
        const nested: string[] | null = MangaPageParser.findImageArray(arr[i], depth + 1, inContainer);
        if (nested !== null && nested.length > 0) {
          return nested;
        }
      }
      // 对象数组（`[{"url":"1.jpg"}]`）：逐项取地址键，全部命中才算页列表
      const objects: string[] = MangaPageParser.asImageObjectArray(arr);
      if (objects.length > 0) {
        return objects;
      }
      return null;
    }
    const obj: Record<string, ESObject> = value as Record<string, ESObject>;
    const keys: string[] = Object.keys(obj);
    // 先走已知容器键（顺序敏感：images 早于 data，避免先命中 data 里的封面）
    for (let i = 0; i < keys.length; i++) {
      if (!MangaPageParser.isContainerKey(keys[i])) {
        continue;
      }
      const hit: string[] | null = MangaPageParser.findImageArray(obj[keys[i]], depth + 1, true);
      if (hit !== null && hit.length > 0) {
        return hit;
      }
    }
    // 再走其余键
    for (let i = 0; i < keys.length; i++) {
      if (MangaPageParser.isContainerKey(keys[i])) {
        continue;
      }
      const hit: string[] | null = MangaPageParser.findImageArray(obj[keys[i]], depth + 1, inContainer);
      if (hit !== null && hit.length > 0) {
        return hit;
      }
    }
    return null;
  }

  private static isContainerKey(key: string): boolean {
    for (let i = 0; i < CONTAINER_KEYS.length; i++) {
      if (CONTAINER_KEYS[i].toLowerCase() === key.toLowerCase()) {
        return true;
      }
    }
    return false;
  }

  /** 纯字符串数组 → 图片字符串数组；混入非地址的非空字符串时判失败（返回空） */
  private static asImageStringArray(arr: ESObject[]): string[] {
    if (arr.length === 0) {
      return [];
    }
    const out: string[] = [];
    for (let i = 0; i < arr.length; i++) {
      const one: ESObject = arr[i];
      if (typeof one !== 'string') {
        return [];
      }
      const s: string = (one as string).trim();
      if (s.length === 0) {
        continue;
      }
      if (MangaPageParser.looksLikeImageRef(s)) {
        out.push(s);
      } else if (MangaPageParser.looksLikeHtml(s)) {
        // 数组元素本身是一段 HTML（书源把每页的 <img> 拼成数组）
        MangaPageParser.collectHtmlRefs(s, out);
      } else {
        return [];
      }
    }
    return out;
  }

  /** 对象数组 → 每项取第一个像图片的地址键；有一项取不到就判失败（避免把元数据数组当页列表） */
  private static asImageObjectArray(arr: ESObject[]): string[] {
    if (arr.length === 0) {
      return [];
    }
    const out: string[] = [];
    for (let i = 0; i < arr.length; i++) {
      const item: ESObject = arr[i];
      if (item === null || item === undefined || typeof item !== 'object' || Array.isArray(item)) {
        return [];
      }
      const obj: Record<string, ESObject> = item as Record<string, ESObject>;
      let picked: string = '';
      for (let k = 0; k < OBJECT_URL_KEYS.length && picked.length === 0; k++) {
        const raw: ESObject = obj[OBJECT_URL_KEYS[k]];
        if (typeof raw !== 'string') {
          continue;
        }
        const s: string = (raw as string).trim();
        if (s.length > 0 && MangaPageParser.looksLikeImageRef(s)) {
          picked = s;
        }
      }
      if (picked.length === 0) {
        return [];
      }
      out.push(picked);
    }
    return out;
  }

  /** 兜底：深度优先按文档序收集所有像图片地址的字符串（含嵌在字符串里的 HTML） */
  private static collectLooseRefs(value: ESObject, out: string[], depth: number): void {
    if (depth > JSON_MAX_DEPTH || value === null || value === undefined) {
      return;
    }
    const kind: string = typeof value;
    if (kind === 'string') {
      const s: string = (value as string).trim();
      if (s.length === 0) {
        return;
      }
      if (MangaPageParser.looksLikeHtml(s)) {
        MangaPageParser.collectHtmlRefs(s, out);
      } else if (MangaPageParser.looksLikeImageRef(s)) {
        out.push(s);
      }
      return;
    }
    if (kind !== 'object') {
      return;
    }
    if (Array.isArray(value)) {
      const arr: ESObject[] = value as ESObject[];
      for (let i = 0; i < arr.length; i++) {
        MangaPageParser.collectLooseRefs(arr[i], out, depth + 1);
      }
      return;
    }
    const obj: Record<string, ESObject> = value as Record<string, ESObject>;
    const keys: string[] = Object.keys(obj);
    for (let i = 0; i < keys.length; i++) {
      MangaPageParser.collectLooseRefs(obj[keys[i]], out, depth + 1);
    }
  }

  // ────────────────────────── ③ 纯文本 ──────────────────────────

  /** 纯文本：按空白/逗号/分号切词，剥掉包裹的引号与尾随标点，只留像图片地址的 */
  private static collectPlainRefs(text: string): string[] {
    const tokens: string[] = text.split(/[\s,;，、；\u3000]+/);
    const out: string[] = [];
    for (let i = 0; i < tokens.length; i++) {
      const token: string = MangaPageParser.stripToken(tokens[i]);
      if (token.length === 0) {
        continue;
      }
      // 残留的尖括号说明这是没被 HTML 扫描吃掉的标签碎片（`<div>没有图片</div>`），
      // 不是地址；放行会造出一个必然 404 的假页。
      if (token.indexOf('<') >= 0 || token.indexOf('>') >= 0) {
        continue;
      }
      if (MangaPageParser.looksLikeImageRef(token)) {
        out.push(token);
      }
    }
    return out;
  }

  /** 剥掉词两端的引号/括号/尖括号与尾随标点（`"1.jpg",` → `1.jpg`） */
  private static stripToken(raw: string): string {
    let s: string = raw.trim();
    let changed: boolean = true;
    while (changed && s.length > 0) {
      changed = false;
      const head: string = s.charAt(0);
      if (head === '"' || head === '\'' || head === '(' || head === '[' || head === '<' || head === '`') {
        s = s.substring(1).trim();
        changed = true;
        continue;
      }
      const last: string = s.charAt(s.length - 1);
      if (last === '"' || last === '\'' || last === ')' || last === ']' || last === '>'
        || last === ',' || last === ';' || last === '.' || last === '`') {
        s = s.substring(0, s.length - 1).trim();
        changed = true;
      }
    }
    return s;
  }

  // ────────────────────────── 地址形态 ──────────────────────────

  /**
   * 「看起来像图片地址」：用于纯文本/JSON 兜底的筛选。
   * 接受：绝对地址、协议相对（//）、根相对（/）、点相对（./ ../）、带图片后缀的裸名。
   * 拒绝：裸数字（页码）、普通单词、data:/javascript: 等非图片 scheme。
   */
  static looksLikeImageRef(ref: string): boolean {
    const s: string = ref.trim();
    if (s.length < 2) {
      return false;
    }
    if (NON_IMAGE_SCHEME_PATTERN.test(s)) {
      return false;
    }
    if (SCHEME_PATTERN.test(s)) {
      // 有 scheme：data: 交给上层按选项决定，其余（http/https/file/content…）一律收
      return true;
    }
    if (s.startsWith('//')) {
      return true;
    }
    if (s.startsWith('/')) {
      return true;
    }
    if (s.startsWith('./') || s.startsWith('../')) {
      return true;
    }
    // 裸文件名 / 相对路径：必须有图片后缀，且不能是以 '#' '?' 开头的纯锚点
    if (s.startsWith('#') || s.startsWith('?')) {
      return false;
    }
    if (s.indexOf('/') < 0 && s.indexOf('.') < 0) {
      return false;
    }
    const suffix: string = MangaPageParser.suffixOf(s);
    for (let i = 0; i < MANGA_IMAGE_EXTENSIONS.length; i++) {
      if (MANGA_IMAGE_EXTENSIONS[i] === suffix) {
        return true;
      }
    }
    // 相对路径且无后缀（`images/page/1`）：含有字母才认——`1/12` 这种是页码计数，
    // 收进来会给每一章末尾凭空加一页假页。
    return s.indexOf('/') > 0 && suffix.length === 0 && /[a-zA-Z]/.test(s);
  }

  /** 后缀（小写，无点，已去掉 ?query/#fragment）；取不到返回空串 */
  static suffixOf(url: string): string {
    let s: string = url;
    const q: number = s.indexOf('?');
    if (q >= 0) {
      s = s.substring(0, q);
    }
    const h: number = s.indexOf('#');
    if (h >= 0) {
      s = s.substring(0, h);
    }
    const slash: number = s.lastIndexOf('/');
    if (slash >= 0) {
      s = s.substring(slash + 1);
    }
    const dot: number = s.lastIndexOf('.');
    if (dot <= 0 || dot === s.length - 1) {
      return '';
    }
    return s.substring(dot + 1).toLowerCase();
  }

  /** 是否 http(s) 绝对地址 */
  static isAbsoluteUrl(url: string): boolean {
    const low: string = url.trim().toLowerCase();
    return low.startsWith('http://') || low.startsWith('https://');
  }

  /** 是否带 scheme（http:/https:/file:/content:/data: …） */
  static hasScheme(url: string): boolean {
    return SCHEME_PATTERN.test(url.trim());
  }

  /** 是否 data: URI（`data:image/png;base64,…`；大小写不敏感） */
  static isDataUri(url: string): boolean {
    return url.trim().toLowerCase().startsWith('data:');
  }

  private static isRootRelative(url: string): boolean {
    const s: string = url.trim();
    return s.startsWith('/') && !s.startsWith('//');
  }

  /**
   * 归一化一条原始地址：trim、剥包裹引号、解 HTML 实体。
   * `&amp;` 必须解——漫画站签名参数全是 `?a=1&amp;b=2`，不解会 403。
   */
  private static normalizeRef(raw: string, options: MangaParseOptions): string {
    if (raw === null || raw === undefined) {
      return '';
    }
    let s: string = raw.trim();
    if (s.length >= 2) {
      const head: string = s.charAt(0);
      const tail: string = s.charAt(s.length - 1);
      const quote: boolean = (head === '"' && tail === '"') || (head === '\'' && tail === '\'');
      if (quote) {
        s = s.substring(1, s.length - 1).trim();
      }
    }
    if (s.length === 0) {
      return '';
    }
    if (options.decodeEntities) {
      s = StringUtils.decodeHtmlEntities(s);
    }
    return s.trim();
  }

  // ────────────────────────── 地址补全（RFC 3986 §5.2） ──────────────────────────

  /**
   * 相对地址 → 绝对地址。对齐 java.net.URL(base, rel)：
   *   `//cdn/x.jpg`  → 沿用 base 的 scheme（base 无 scheme 时用 https）
   *   `/a/x.jpg`     → 换路径，保留 scheme+authority
   *   `x.jpg`        → 拼到 base 所在目录
   *   `../x.jpg`     → 回退一级后拼
   *   `?q=1`         → 换查询串
   *   已有 scheme    → 原样返回（仅去掉 fragment）
   * base 为空或不可解析时原样返回 rel（宁可赌一把也不丢页）。
   */
  static resolveUrl(baseUrl: string, ref: string): string {
    const rel: string = ref === null || ref === undefined ? '' : ref.trim();
    if (rel.length === 0) {
      return '';
    }
    if (NON_IMAGE_SCHEME_PATTERN.test(rel)) {
      return '';
    }
    if (rel.startsWith('//')) {
      const scheme: string = MangaPageParser.schemeOf(baseUrl);
      return (scheme.length > 0 ? scheme : 'https:') + rel;
    }
    if (SCHEME_PATTERN.test(rel)) {
      return MangaPageParser.stripFragment(rel);
    }
    const base: string = MangaPageParser.stripFragment(
      baseUrl === null || baseUrl === undefined ? '' : baseUrl.trim());
    if (base.length === 0) {
      return rel;
    }
    const schemeEnd: number = base.indexOf('://');
    if (schemeEnd < 0) {
      // 无 scheme 的 base（本地路径 / 裸主机名）：当目录处理
      return MangaPageParser.normalizePathSegments(
        MangaPageParser.dirNameEx(base) + rel);
    }
    const scheme: string = base.substring(0, schemeEnd + 3);
    const schemeName: string = base.substring(0, schemeEnd).toLowerCase();
    if (schemeName !== 'http' && schemeName !== 'https' && schemeName !== 'file') {
      // content:// / app:// 之类不是层次化的 URL，拼相对路径没有意义：原样返回 rel，
      // 是否可用交给上层判断（本地漫画直接给绝对路径过来，不会走这里）。
      return rel;
    }
    const rest: string = base.substring(schemeEnd + 3);
    let authEnd: number = rest.length;
    const slash: number = rest.indexOf('/');
    if (slash >= 0 && slash < authEnd) {
      authEnd = slash;
    }
    const question: number = rest.indexOf('?');
    if (question >= 0 && question < authEnd) {
      authEnd = question;
    }
    const authority: string = rest.substring(0, authEnd);
    let path: string = rest.substring(authEnd);
    const q: number = path.indexOf('?');
    if (q >= 0) {
      path = path.substring(0, q);
    }
    let merged: string = '';
    if (rel.startsWith('/')) {
      merged = rel;
    } else if (rel.startsWith('?')) {
      merged = path + rel;
    } else {
      merged = MangaPageParser.dirNameEx(path) + rel;
    }
    return scheme + authority + MangaPageParser.normalizePathSegments(merged);
  }

  /** base 的 scheme 前缀（含 `:`）；无 scheme 返回空串 */
  static schemeOf(url: string): string {
    const s: string = url === null || url === undefined ? '' : url.trim();
    const idx: number = s.indexOf(':');
    if (idx <= 0) {
      return '';
    }
    if (!SCHEME_PATTERN.test(s)) {
      return '';
    }
    return s.substring(0, idx + 1);
  }

  /** 去掉 `#fragment` */
  static stripFragment(url: string): string {
    const h: number = url.indexOf('#');
    return h < 0 ? url : url.substring(0, h);
  }

  /** 目录部分（保留末尾 '/'）；无 '/' 时返回 '/' */
  private static dirNameEx(path: string): string {
    const idx: number = path.lastIndexOf('/');
    if (idx < 0) {
      return '/';
    }
    return path.substring(0, idx + 1);
  }

  /**
   * RFC 3986 remove_dot_segments（按段处理，等价且更短）：
   * 丢掉空段与 '.'，'..' 回退一段，保留前导 '/'。
   */
  static normalizePathSegments(path: string): string {
    if (path.length === 0) {
      return '';
    }
    const leading: boolean = path.startsWith('/');
    // 查询串/片段里的 '/' 不能被切开：先把 '?' 之后整段摘出来
    let tail: string = '';
    let body: string = path;
    const q: number = path.indexOf('?');
    if (q >= 0) {
      tail = path.substring(q);
      body = path.substring(0, q);
    }
    const parts: string[] = body.split('/');
    const stack: string[] = [];
    for (let i = 0; i < parts.length; i++) {
      const seg: string = parts[i];
      if (seg.length === 0 || seg === '.') {
        continue;
      }
      if (seg === '..') {
        if (stack.length > 0) {
          stack.pop();
        }
        continue;
      }
      stack.push(seg);
    }
    const joined: string = stack.join('/');
    if (joined.length === 0) {
      return leading ? '/' + tail : tail;
    }
    return (leading ? '/' : '') + joined + tail;
  }
}
