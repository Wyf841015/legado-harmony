import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
/**
 * 段评气泡服务（对应气泡设置 `bubble.package` / `bubble.forceSoftware`）。
 *
 * 上游 legado 的段落气泡：书源配置 ruleReview.reviewUrl 后，按段抓评论数显示在段尾气泡里，
 * 点开看详情。本工程此前只有 ReviewRule 规则字段，没有抓取与渲染链路。
 *
 * 本服务提供：
 *   · 读取气泡包样式（bubblePackages/<目录名>/style.json：color / textColor / alpha），
 *     留空用内置样式；目录不存在时静默回退内置，不报错。
 *   · forceSoftware 标志：气泡渲染走软件路径（关闭时不启用硬件叠加，规避部分机型残影）。
 *   · 段评数量抓取与缓存：用书源 ruleReview.reviewUrl 按段请求，解析返回条数，
 *     失败或未配置返回 0（不显示气泡）。
 *
 * 抓取刻意做成按需 + 缓存：整章几百段不能每段都发请求，只有用户点开/预热时才抓。
 */
import { FileUtils } from '../utils/FileUtils';
import { SettingsBridge, KEY_BUBBLE_PACKAGE, KEY_BUBBLE_FORCE_SOFTWARE } from '../utils/SettingsBridge';
import { BookSource, ReviewRule } from '../core/BookSource';
import { AnalyzeUrl, AnalyzeUrlParams } from '../rule/engine/AnalyzeUrl';
import { AnalyzeRule } from '../rule/engine/AnalyzeRule';
import { SHARED_JS_EVALUATOR } from '../rule/js/JsEvaluatorAdapter';

/** 内置气泡样式 */
export interface BubbleStyle {
  color: string;
  textColor: string;
  alpha: number;
}

export const DEFAULT_BUBBLE_STYLE: BubbleStyle = {
  color: Md3ColorScheme.toRgbHex(ThemeTokens.current().primary),
  textColor: Md3ColorScheme.toRgbHex(ThemeTokens.current().onPrimary),
  alpha: 0.85
};

/** 段落气泡计数缓存 key = 段落文本（取前 200 字，避免长段做 key 开销） */
const countCache: Map<string, number> = new Map<string, number>();

/** 文本 → 缓存 key */
function textKey(paragraph: string): string {
  return paragraph.length > 200 ? paragraph.substring(0, 200) : paragraph;
}

/** 当前气泡包样式（启动时/设置变更时重读） */
let cachedStyle: BubbleStyle = DEFAULT_BUBBLE_STYLE;
let cachedStyleDir: string = '';

/** 是否强制软件渲染 */
export function forceSoftwareBubble(): boolean {
  return SettingsBridge.bool(KEY_BUBBLE_FORCE_SOFTWARE, false);
}

/** 当前气泡样式（同步读缓存） */
export function bubbleStyle(): BubbleStyle {
  const dirName: string = SettingsBridge.text(KEY_BUBBLE_PACKAGE, '').trim();
  if (dirName.length === 0) {
    cachedStyle = DEFAULT_BUBBLE_STYLE;
    cachedStyleDir = '';
    return cachedStyle;
  }
  if (dirName === cachedStyleDir) {
    return cachedStyle;
  }
  cachedStyleDir = dirName;
  cachedStyle = loadStyleFromPackage(dirName);
  return cachedStyle;
}

/** 从 bubblePackages/<目录>/style.json 读样式；读不到回退内置（按需异步读取，读到后写缓存） */
function loadStyleFromPackage(dirName: string): BubbleStyle {
  const root: string = FileUtils.filesDir();
  if (root.length === 0) {
    return DEFAULT_BUBBLE_STYLE;
  }
  // directory name 安全化，防止路径穿越
  const safe: string = dirName.replace(/[^A-Za-z0-9_-]/g, '_');
  const path: string = FileUtils.getPath(root, ['bubblePackages', safe, 'style.json']);
  // 异步读取，读到后更新缓存；本次先返回内置（下次访问生效）
  void FileUtils.exist(path).then((exists: boolean): Promise<void> => {
    if (!exists) {
      return Promise.resolve();
    }
    return FileUtils.readText(path, 'utf-8').then((text: string): void => {
      try {
        const obj: Record<string, ESObject> = JSON.parse(text) as Record<string, ESObject>;
        const color: ESObject = obj['color'];
        const textColor: ESObject = obj['textColor'];
        const alpha: ESObject = obj['alpha'];
        cachedStyle = {
          color: typeof color === 'string' ? color : DEFAULT_BUBBLE_STYLE.color,
          textColor: typeof textColor === 'string' ? textColor : DEFAULT_BUBBLE_STYLE.textColor,
          alpha: typeof alpha === 'number' ? (alpha as number) : DEFAULT_BUBBLE_STYLE.alpha
        };
      } catch (e) {
        cachedStyle = DEFAULT_BUBBLE_STYLE;
      }
    });
  }).catch((): void => {
    cachedStyle = DEFAULT_BUBBLE_STYLE;
  });
  return DEFAULT_BUBBLE_STYLE;
}

/** 书源是否配置了段评（reviewUrl 非空） */
export function hasReviewRule(source: BookSource | null | undefined): boolean {
  if (source === null || source === undefined) {
    return false;
  }
  const rule: ReviewRule | undefined = source.ruleReview;
  return rule !== undefined && rule !== null && rule.reviewUrl.trim().length > 0;
}

/** 读缓存的段评数（未抓取返回 -1） */
export function cachedReviewCount(paragraph: string): number {
  const v: number | undefined = countCache.get(textKey(paragraph));
  return v === undefined ? -1 : v;
}

/** 写入段评数（由抓取流程调用） */
export function setReviewCount(paragraph: string, count: number): void {
  countCache.set(textKey(paragraph), count < 0 ? 0 : count);
}

/** 清空段评缓存（换章时调用，避免串章） */
export function clearAllReviews(): void {
  countCache.clear();
}

/**
 * 按段抓取段评数量（真实链路）。
 * 用书源 ruleReview.reviewUrl 请求，contentRule 取评论列表，写入缓存供 paragraphView 渲染气泡。
 * 未配置段评规则 / 请求失败 / 解析为空 → 不写缓存（气泡不显示），不抛异常。
 * @param paragraphs 本章段落，最多抓前 maxSegments 段（整章几百段不能每段都发请求）
 */
export async function fetchReviewCounts(source: BookSource | null | undefined, paragraphs: string[],
  chapterUrl: string, maxSegments: number = 12): Promise<number> {
  if (!hasReviewRule(source)) {
    return 0;
  }
  const src: BookSource = source as BookSource;
  const rule: ReviewRule = src.ruleReview;
  let fetched: number = 0;
  const limit: number = Math.min(paragraphs.length, maxSegments);
  for (let i = 0; i < limit; i++) {
    const paragraph: string = paragraphs[i];
    if (paragraph.trim().length < 10) {
      continue; // 短段/标题不抓
    }
    try {
      const params: AnalyzeUrlParams = {
        key: `${chapterUrl}|${i}`, page: 1, baseUrl: src.bookSourceUrl
      };
      params.jsEvaluator = SHARED_JS_EVALUATOR;
      const au: AnalyzeUrl = new AnalyzeUrl(rule.reviewUrl, params);
      au.parse();
      const resp = await au.send();
      if (!resp.ok) {
        continue;
      }
      const analyzer: AnalyzeRule = new AnalyzeRule(SHARED_JS_EVALUATOR);
      analyzer.setContent(resp.body, src.bookSourceUrl);
      const list: ESObject[] = analyzer.getElements(rule.contentRule);
      const count: number = list === null || list === undefined ? 0 : list.length;
      if (count > 0) {
        setReviewCount(paragraph, count);
        fetched++;
      }
    } catch (e) {
      // 单段失败不影响其他段
      console.warn(`[ParagraphBubble] 段 ${i} 段评抓取失败: ${e}`);
    }
  }
  return fetched;
}
