/**
 * 迁移自 legado:
 *   app/src/main/java/io/legado/app/model/rss/Rss.kt → getContentAwait()
 *   （上游只有一句 `analyzeRule.setContent(body).getString(ruleContent)` 就把整段 HTML 丢给 WebView 渲染；
 *     没有"纯文本 + 图片清单"这一层，是本移植为 ArkTS 侧渲染补的）
 *
 * 职责：按 ruleContent 抽正文 → **纯文本 + 图片链接列表**（+ 原始 HTML 片段备用）。
 *
 * 为什么要出纯文本：ArkTS 侧的正文渲染不走 WebView（WebView 只在 webView 模式的源里用），
 * 走 Text 组件 → 必须有"块级元素一行、行内空白折叠、无空行"的稳定文本口径；
 * 图片不能塞在文本里，所以单独给 `images[]`（渲染层按序插图）。
 *
 * ── 文本口径（断言就是按它写的）──────────────────────────────────────────────
 *   · 块级元素（p/div/li/h1-h6/tr/pre/blockquote…）一个占一行
 *   · `<br>` 换行；`<hr>` 换行
 *   · 行内元素（a/span/b/i/code…）不换行，元素内空白折叠成单个空格
 *   · 行首尾 trim；连续空行折叠，**输出里不含空行**
 *   · `<pre>` 保留内部换行（缩进保留，只 trim 行尾）
 *   · script / style / noscript / template / iframe / form 控件内容一律丢弃
 *
 * ── 图片口径 ────────────────────────────────────────────────────────────────
 *   · 取 `<img>` 的 src，其次 data-src / data-original / data-actualsrc（懒加载站点常见）
 *   · 相对地址按 baseUrl 补全；`data:` 内联图跳过（几十 KB 的 base64 塞进列表没有意义）
 *   · 去重且保持文档顺序
 *
 * ── 不做的事 ────────────────────────────────────────────────────────────────
 *   · `contentWhitelist` / `contentBlacklist` / `shouldOverrideUrlLoading` 不在这儿生效：
 *     它们管的是 **WebView 内部跳转拦截**（点正文里的链接怎么办），跟正文抽取无关
 *   · 不做正文密度算法（Readability 那类）：上游没有，靠源自己写 ruleContent 解决；
 *     ruleContent 为空时按整页兜底并记 warning，让用户知道"这个源需要写规则"
 *
 * 只 import core 实体 + rule 引擎 + 同目录 RssParser 的纯工具，不碰 DB / 页面。
 */
import { RssArticle } from '../core/RssArticle';
import { RssSource } from '../core/RssSource';
import { HtmlNode, HtmlNodeType, HTML_BLOCK_TAGS } from '../rule/html/HtmlNode';
import { HtmlParser } from '../rule/html/HtmlParser';
import { AnalyzeRule } from '../rule/engine/AnalyzeRule';
import { RssFetcher, RssFetchResult, RssParser, rssErrorText } from './RssParser';

// ═══════════════════════ 常量 ═══════════════════════

/** 只取内容的标签：这些元素连同子树一起丢掉（不产生文本、不产生图片） */
const DROP_TAGS: string[] = ['script', 'style', 'noscript', 'template', 'iframe',
  'object', 'embed', 'svg', 'canvas', 'head', 'meta', 'link', 'title', 'button',
  'input', 'select', 'textarea', 'option', 'map', 'track', 'source'];

/** 逐字保留换行的标签（代码块 / 预排版） */
const PREFORMATTED_TAGS: string[] = ['pre', 'listing', 'xmp', 'plaintext'];

/** `<img>` 取地址的属性优先级（懒加载站点的真实地址常不在 src 上） */
const IMG_SOURCE_ATTRS: string[] = ['src', 'data-src', 'data-original', 'data-actualsrc',
  'data-lazy-src'];

/** 图片 URL 长度上限：超过这个长度基本是 base64 内联或垃圾串，直接丢 */
const MAX_IMAGE_URL_LENGTH: number = 2048;

// ═══════════════════════ 类型 ═══════════════════════

/** 正文提取输入 */
export class RssContentInput {
  /** 文章页响应正文 */
  body: string = '';
  /** 正文规则（RssSource.ruleContent）；空串表示按整页兜底 */
  ruleContent: string = '';
  /** 绝对化基准（一般是文章 link） */
  baseUrl: string = '';
  /** 重定向后的地址（空 = 无重定向） */
  redirectUrl: string = '';

  constructor(body: string = '', ruleContent: string = '', baseUrl: string = '') {
    this.body = body;
    this.ruleContent = ruleContent;
    this.baseUrl = baseUrl;
  }
}

/** 正文提取结果 */
export class RssContentResult {
  /** 是否拿到正文（text 非空即 true） */
  ok: boolean = false;
  /** 纯文本正文（块级一行，无空行） */
  text: string = '';
  /** 按文档顺序去重后的图片绝对地址 */
  images: string[] = [];
  /** 规则抽到的**原始**片段（HTML 或纯文本），留给 WebView 模式/调试 */
  html: string = '';
  /** 非致命问题 */
  warnings: string[] = [];

  /** 正文字数（字符数，非词数） */
  charCount(): number {
    return this.text.length;
  }

  /** 首图（没有返回 ''） */
  firstImage(): string {
    return this.images.length > 0 ? this.images[0] : '';
  }
}

/** 文本累加器：负责块级换行、行内空白折叠、图片收集 */
class ContentBuffer {
  text: string = '';
  images: string[] = [];
  private imageSeen: Set<string> = new Set<string>();

  /**
   * 追加一段行内文本：空白折叠成单空格；**行首不保留空格**（HTML 缩进不该进正文）。
   * 只有 appendRaw（pre）才保留行首缩进。
   */
  appendInline(raw: string): void {
    if (raw.length === 0) {
      return;
    }
    let piece: string = raw.replace(/[\t\r\n\f]+/g, ' ').replace(/ {2,}/g, ' ');
    if (this.text.length === 0 || this.text.charAt(this.text.length - 1) === '\n') {
      piece = piece.replace(/^ +/, '');
    }
    this.text += piece;
  }

  /** 追加原文（pre 用：换行保留，只把行尾空白去掉交给后面的行归一） */
  appendRaw(raw: string): void {
    this.text += raw.replace(/\r\n?/g, '\n');
  }

  /** 打一个换行（已经是行首就不重复打） */
  newline(): void {
    if (this.text.length === 0) {
      return;
    }
    if (this.text.charAt(this.text.length - 1) === '\n') {
      return;
    }
    this.text += '\n';
  }

  /** 收集图片（去重、跳过 data:、超长串丢弃） */
  addImage(url: string): void {
    if (url.length === 0 || url.length > MAX_IMAGE_URL_LENGTH) {
      return;
    }
    if (url.toLowerCase().startsWith('data:')) {
      return;
    }
    if (this.imageSeen.has(url)) {
      return;
    }
    this.imageSeen.add(url);
    this.images.push(url);
  }
}

// ═══════════════════════ 提取器 ═══════════════════════

/** RSS 正文提取器 */
export class RssContentExtractor {
  /**
   * 主入口：响应正文 + 正文规则 → 纯文本 + 图片。
   * 不抛异常：规则求值失败、正文为空都落成 `ok=false` + warning。
   */
  static extract(input: RssContentInput): RssContentResult {
    const result = new RssContentResult();
    const body: string = RssParser.stripBom(input.body);
    if (body.trim().length === 0) {
      result.warnings.push('文章页正文为空，无法提取');
      return result;
    }
    const rule: string = input.ruleContent.trim();
    let fragment: string = '';
    if (rule.length === 0) {
      result.warnings.push('正文规则为空，按整页正文兜底提取（建议给该源写 ruleContent）');
      fragment = body;
    } else {
      const analyze: AnalyzeRule = new AnalyzeRule(null);
      try {
        analyze.setContent(body, input.baseUrl);
        if (input.redirectUrl.length > 0) {
          analyze.setRedirectUrl(input.redirectUrl);
        }
        fragment = RssContentExtractor.ruleFragment(analyze, rule);
      } catch (e) {
        result.warnings.push('正文规则求值失败: ' + rssErrorText(e));
        return result;
      }
    }
    if (fragment.trim().length === 0) {
      result.warnings.push('正文规则未匹配到内容: ' + (rule.length > 0 ? rule : '(整页)'));
      return result;
    }
    result.html = fragment;
    const converted: RssContentResult = RssContentExtractor.convert(fragment, input.baseUrl);
    result.text = converted.text;
    result.images = converted.images;
    for (let i = 0; i < converted.warnings.length; i++) {
      result.warnings.push(converted.warnings[i]);
    }
    result.ok = result.text.length > 0;
    if (!result.ok) {
      result.warnings.push('正文转换后为空');
    }
    return result;
  }

  /**
   * 规则求值 → 待转换的片段。
   *
   * **必须先试节点**：`AnalyzeRule.getString('.article')` 返回的是元素 `text()`，
   * 块级元素被折成空格、`<img>` 直接消失、`<pre>` 的换行也没了 —— 那样正文层就没得抽了。
   * 所以先 `getElements()`；命中 HtmlNode 就取它的**内部 HTML**（标签、图片、换行全在）。
   * 规则本身是取文本形态（`.article p@text`、带 @js: 的拼接、纯正则…）时才退回 getString。
   */
  private static ruleFragment(analyze: AnalyzeRule, rule: string): string {
    try {
      const nodes: ESObject[] = analyze.getElements(rule);
      if (nodes.length > 0) {
        const first: ESObject = nodes[0];
        if (first instanceof HtmlNode) {
          const inner: string = (first as HtmlNode).html();
          if (inner.trim().length > 0) {
            return inner;
          }
        }
      }
    } catch (e) {
      // 节点模式不适用（规则是纯文本/JS 形态）→ 走 getString，异常也不外抛
    }
    return analyze.getString(rule);
  }

  /**
   * 片段 → 纯文本 + 图片（`extract` 的第二段，独立可用）。
   * @param fragment HTML 片段或纯文本
   * @param baseUrl 相对地址补全基准
   */
  static convert(fragment: string, baseUrl: string): RssContentResult {
    const result = new RssContentResult();
    if (fragment.trim().length === 0) {
      return result;
    }
    // 没有标签就当纯文本处理：既省一次解析，也避免文本里的 < 被误当标签
    if (fragment.indexOf('<') < 0) {
      result.text = RssContentExtractor.plainTextToLines(fragment);
      result.ok = result.text.length > 0;
      return result;
    }
    let root: HtmlNode;
    try {
      root = HtmlParser.parseFragment(fragment, baseUrl);
    } catch (e) {
      result.warnings.push('正文片段解析失败，按纯文本处理: ' + rssErrorText(e));
      result.text = RssContentExtractor.plainTextToLines(fragment);
      result.ok = result.text.length > 0;
      return result;
    }
    const buffer = new ContentBuffer();
    RssContentExtractor.walk(root, baseUrl, buffer);
    result.text = RssContentExtractor.normalizeLines(buffer.text);
    result.images = buffer.images;
    result.ok = result.text.length > 0;
    return result;
  }

  /** 文档顺序收集图片地址（只要图片，不要文本；封面兜底用） */
  static collectImages(fragment: string, baseUrl: string): string[] {
    return RssContentExtractor.convert(fragment, baseUrl).images;
  }

  /** HTML 片段 → 纯文本 */
  static htmlToText(fragment: string, baseUrl: string = ''): string {
    return RssContentExtractor.convert(fragment, baseUrl).text;
  }

  /**
   * 抓正文并回填文章（装配层可直接用）：
   * 成功则写 content（纯文本）、content 为空时补 description、image 为空时补首图。
   * **不落库**，只改内存对象；落库由调用方做。
   */
  static async fillArticle(article: RssArticle, source: RssSource,
    fetcher: RssFetcher): Promise<RssContentResult> {
    const link: string = article.link.trim();
    if (link.length === 0) {
      const r = new RssContentResult();
      r.warnings.push('文章链接为空，无法抓正文');
      return r;
    }
    const absolute: string = RssParser.resolveUrl(source.sourceUrl, link);
    const fetched: RssFetchResult = await fetcher.fetch(absolute, source);
    if (!fetched.ok) {
      const r = new RssContentResult();
      r.warnings.push('正文请求失败: ' + (fetched.error.length > 0 ? fetched.error : `HTTP ${fetched.code}`));
      return r;
    }
    const input = new RssContentInput(fetched.body, source.ruleContent,
      absolute.length > 0 ? absolute : link);
    input.redirectUrl = fetched.finalUrl;
    const result: RssContentResult = RssContentExtractor.extract(input);
    if (result.ok) {
      article.content = result.text;
      if (article.description.trim().length === 0) {
        article.description = RssContentExtractor.summarize(result.text, 120);
      }
      if (article.image.trim().length === 0 && result.images.length > 0) {
        article.image = result.images[0];
      }
    }
    return result;
  }

  /** 取正文前 n 个字符当摘要（按行拼，尽量不截断半个句子） */
  static summarize(text: string, maxChars: number): string {
    const src: string = text.trim();
    if (src.length === 0 || maxChars <= 0) {
      return '';
    }
    if (src.length <= maxChars) {
      return src;
    }
    const cut: string = src.substring(0, maxChars);
    const lastSpace: number = cut.lastIndexOf(' ');
    const probe: string = lastSpace > maxChars * 0.6 ? cut.substring(0, lastSpace) : cut;
    return probe.trim() + '…';
  }

  // ── 内部 ──

  /** 递归遍历：块级换行 / 行内折叠 / pre 保原文 / img 收图 / 丢弃脚本样式 */
  private static walk(node: HtmlNode, baseUrl: string, buffer: ContentBuffer): void {
    const kids: HtmlNode[] = node.childNodes();
    for (let i = 0; i < kids.length; i++) {
      const kid: HtmlNode = kids[i];
      if (kid.type === HtmlNodeType.TEXT) {
        buffer.appendInline(kid.content);
        continue;
      }
      if (kid.type === HtmlNodeType.CDATA || kid.type === HtmlNodeType.DATA) {
        buffer.appendInline(kid.content);
        continue;
      }
      if (kid.type === HtmlNodeType.COMMENT || kid.type === HtmlNodeType.DECLARATION) {
        continue;
      }
      if (!kid.isElement()) {
        continue;
      }
      const tag: string = kid.tagName.toLowerCase();
      if (RssContentExtractor.contains(DROP_TAGS, tag)) {
        continue;
      }
      if (tag === 'br' || tag === 'hr') {
        buffer.newline();
        continue;
      }
      if (tag === 'img') {
        buffer.addImage(RssContentExtractor.imageUrlOf(kid, baseUrl));
        continue;
      }
      if (RssContentExtractor.contains(PREFORMATTED_TAGS, tag)) {
        buffer.newline();
        buffer.appendRaw(RssParser.elementText(kid));
        buffer.newline();
        continue;
      }
      const block: boolean = HTML_BLOCK_TAGS.has(tag) || tag === 'article' || tag === 'main'
        || tag === 'section' || tag === 'header' || tag === 'footer';
      if (block) {
        buffer.newline();
      }
      RssContentExtractor.walk(kid, baseUrl, buffer);
      if (block) {
        buffer.newline();
      }
    }
  }

  /** 图片地址：src → data-src → …（绝对化；取不到返回 ''） */
  private static imageUrlOf(node: HtmlNode, baseUrl: string): string {
    for (let i = 0; i < IMG_SOURCE_ATTRS.length; i++) {
      const raw: string = node.attrValue(IMG_SOURCE_ATTRS[i]).trim();
      if (raw.length === 0) {
        continue;
      }
      if (raw.toLowerCase().startsWith('data:')) {
        return '';
      }
      const abs: string = RssParser.resolveUrl(baseUrl, raw);
      if (abs.length > 0) {
        return abs;
      }
    }
    return '';
  }

  /** 纯文本 → 行归一（保留原作者换行，行内折叠，去空行） */
  private static plainTextToLines(text: string): string {
    const normalized: string = text.replace(/\r\n?/g, '\n');
    const lines: string[] = normalized.split('\n');
    const kept: string[] = [];
    for (let i = 0; i < lines.length; i++) {
      const line: string = lines[i].replace(/[\t\f ]+/g, ' ').trim();
      if (line.length > 0) {
        kept.push(line);
      }
    }
    return kept.join('\n');
  }

  /**
   * 累加器输出 → 最终文本：只去**行尾**空白与空行。
   * 不能再折行内空白：`<pre>` 的行首缩进是内容的一部分（累加器已经折过行内空白了）。
   */
  private static normalizeLines(text: string): string {
    const lines: string[] = text.split('\n');
    const kept: string[] = [];
    for (let i = 0; i < lines.length; i++) {
      const line: string = lines[i].replace(/[\t\f ]+$/, '');
      if (line.trim().length > 0) {
        kept.push(line);
      }
    }
    return kept.join('\n');
  }

  /** 字符串数组里是否有该项（不用 Array.includes，避免 ArkTS 版本差异） */
  private static contains(list: string[], value: string): boolean {
    for (let i = 0; i < list.length; i++) {
      if (list[i] === value) {
        return true;
      }
    }
    return false;
  }
}
