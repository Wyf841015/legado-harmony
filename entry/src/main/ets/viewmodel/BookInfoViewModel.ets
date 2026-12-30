/**
 * 书籍详情页 ViewModel —— **一切会算错的逻辑都在这里**
 *
 * 迁移自 legado:
 *   · ui/book/info/BookInfoViewModel.kt（62 KB：详情拉取 / 封面 / 目录 / 换源入口）
 *   · ui/book/changesource/ChangeBookSourceComposeViewModel.kt（候选收集 + 排序 + 打分收藏）
 *   · domain/usecase/ChangeSourceSearchUseCase.kt（逐源搜索 → 过滤 → 补目录/字数）
 *   · model/webBook/WebBook.kt 的 getBookInfo / getChapterList 两段（AnalyzeRule 规则解析）
 *
 * 为什么逻辑必须写在这个文件里（见 docs/UI-layer-verification-limits.md）：
 *   本工程的 ArkTS 检查器会把 `build() { … }` 整个清空，build() 内零类型检查。
 *   所以「匹配度评分 / 候选排序 / SearchBook → Book 转换 / 目录预览切窗 / 简介折叠判定」
 *   全部写成**普通 class 方法或静态纯函数**：它们能被真正类型检查，也能被 ohos-typescript
 *   转译后在 Node 里跑断言（验证脚本：`test/bookinfo_viewmodel_test.js`）。
 *   页面（pages/BookInfoPage.ets）只剩属性绑定与事件转发。
 *
 * 与 Kotlin 侧的差异：
 *   · StateFlow / combine → **扁平字段 + 显式 rebuild**（同 BookshelfViewModel 的约定）：
 *     列表（候选 / 目录预览）整体替换，不做「改列表里某一项的字段」的局部刷新。
 *   · 上游的 `WebBook.getBookInfoAwait` / `getChapterListAwait` 是一条大流水线（含登录、JS、
 *     WebView、并发限流、目录翻页 nextTocUrl）。这里落地的是**规则主干**：
 *     AnalyzeUrl 解析 URL（含 {{key}}/{{page}}/选项段/相对地址补全）→ HttpClient 取页面 →
 *     AnalyzeRule 跑 ruleBookInfo / ruleToc。上游的特有能力现状：
 *       - `ruleBookInfo.init` **已实现**（换解析根：容器 / 页面内嵌 JSON 两种写法，
 *         见 applyBookInfoInit）。与上游唯一的差异：init 落空时不换根，退回原文档；
 *       - `ruleToc.nextTocUrl` **已实现**多页目录合并（串行翻页 + 去重 + 页数上限
 *         MAX_TOC_PAGES，见 mergeNextTocPages）；
 *       - JS 规则：由 JsEvaluatorAdapter 注入同步解释器（SHARED_JS_EVALUATOR），
 *         `@js:` 段可用；`@webJs:` **已实现**——隐藏 WebView 宿主（HiddenWebViewHost）
 *         挂在本页/搜索/发现/阅读页上，WebViewFetcher 提供渲染结果，
 *         WebJsPrefetch 预跑规则里的 webJs 段。`{{…}}` 变量插值可用。
 *     未实现的部分不假装成功：目录/正文翻页失败会保留已取到的部分并给出提示。
 *   · 换源：上游是 Flow + flatMapMerge 并发 + searchBooks 表缓存；这里是**顺序逐源搜索**
 *     （避免同时打十几个站点），结果只留在内存。评分口径是自研的（上游只有「收藏置顶 +
 *     源权重」两档，没有可迁移的相似度算法），规则集中在本文件的 scoreCandidate 里，
 *     阈值与权重都是导出常量，便于测试与调参。
 *   · 换源落库：上游 ChangeBookSourceUseCase 会搬阅读进度、缓存、净化目录标题；
 *     这里只做「删旧书插新书 + 写新目录」（BookRepository.replaceBook + saveToc），
 *     进度字段从旧书原样带到新书上，其余迁移策略留给后续任务。
 */
import { CoverAlbumRuntime } from '../service/CoverAlbumRuntime';
import { http } from '@kit.NetworkKit';
import { BookRepository } from '../data/repository/BookRepository';
import { AnalyzeUrlFetcher, SearchFetcher, bookTypeOfSourceType } from './SearchViewModel';
import { RelatedBooks, RelatedBooksModule } from './RelatedBooks';
import { ImageDecode } from '../rule/js/ImageDecode';
import { JsObjects } from '../rule/js/JsObjects';
import { SourceCallback } from '../rule/engine/SourceCallback';
import { WebJsPrefetch } from '../rule/engine/WebJsPrefetch';
import { ChapterRepository } from '../data/repository/ChapterRepository';
import { ChapterRef } from '../service/BookDownloader';
import { BookSourceRepository } from '../data/repository/BookSourceRepository';
import {
  Book,
  BOOK_TYPE_AUDIO,
  BOOK_TYPE_IMAGE,
  BOOK_TYPE_LOCAL,
  BOOK_TYPE_NOT_SHELF,
  BOOK_TYPE_VIDEO,
} from '../core/Book';
import { BookChapter, md5Hex } from '../core/BookChapter';
import {
  BookInfoRule,
  BookSource,
  BOOK_SOURCE_TYPE_AUDIO,
  BOOK_SOURCE_TYPE_IMAGE,
  BOOK_SOURCE_TYPE_TEXT,
  BOOK_SOURCE_TYPE_VIDEO,
  SearchRule,
  TocRule,
} from '../core/BookSource';
import { SearchBook } from '../core/SearchBook';
import { BookMeta, fetchBookMeta, fetchBookMetaFull } from '../core/bookmeta/DoubanBookMeta';
import { fetchMangaMeta } from '../core/bookmeta/MangaMetaChain';
import { AnalyzeRule } from '../rule/engine/AnalyzeRule';
import { injectSourceContext } from '../rule/engine/SourceContext';
import { SHARED_JS_EVALUATOR } from '../rule/js/JsEvaluatorAdapter';
import { AnalyzeUrl, AnalyzeUrlParams } from '../rule/engine/AnalyzeUrl';
import { WebViewFetcher } from '../net/WebViewFetcher';
import { DEFAULT_USER_AGENT, StrResponse } from '../net/HttpClient';
import { StringUtils } from '../utils/StringUtils';
import { FileUtils } from '../utils/FileUtils';
import { ChapterMatch } from '../utils/ChapterMatch';
import { ChapterCache } from '../service/ChapterCache';
import { SettingsBridge, KEY_COVER_AUTO_FILL_DOUBAN, KEY_COVER_CACHE_REMOTE, KEY_COVER_QUALITY, KEY_COVER_STRICT_MATCH } from '../utils/SettingsBridge';

/* ═══════════════════════ 常量（阈值集中在这里，便于调参与测试） ═══════════════════════ */

/** 目录预览章数：详情页只列「最近 N 章」 */
export const TOC_PREVIEW_COUNT: number = 10;
/** 简介折叠阈值（字符数）：超过才显示「展开」 */
export const INTRO_EXPAND_THRESHOLD: number = 120;
/** 简介展开后的最大行数（不再继续长） */
export const INTRO_MAX_LINES: number = 1000;
/** 简介折叠时的行数 */
export const INTRO_COLLAPSED_LINES: number = 4;

/**
 * 目录最多翻多少页（护栏）。
 *
 * 对齐上游 BookChapterList 的串行翻页，但上游没有页数上限 —— 它靠 `nextUrlList`
 * 去重 + 协程取消来兜底。鸿蒙这边加上明确上限：规则写错的书源（比如
 * `nextTocUrl` 一直返回同一个地址的变体）否则会无限发请求，把书源打进限流黑名单。
 * 20 页 × 常见每页 100~2000 章，已远超「目录分 3~5 页」的实际上限。
 */
export const MAX_TOC_PAGES: number = 20;

/** 书名匹配满分 */
export const MATCH_NAME_WEIGHT: number = 60;
/** 作者匹配满分 */
export const MATCH_AUTHOR_WEIGHT: number = 25;
/** 章节数吻合满分 */
export const MATCH_CHAPTER_WEIGHT: number = 15;
/** 候选可接受的最低总分（低于它不进列表） */
export const MATCH_ACCEPT_SCORE: number = 55;
/** 候选可接受的最低书名分（只靠作者撞对不算同一本书） */
export const MATCH_ACCEPT_NAME_SCORE: number = 32;

/**
 * 换源候选排序里「耗时」的分桶粒度（ms）。
 *
 * 为什么需要分桶：耗时是 wall clock 差出来的，两个几乎同时返回的源经常差 0~2ms。
 * 直接把毫秒差当排序键，会让「快 1ms」压过用户自定义的书源顺序（customOrder），
 * 用户每次搜同一本书看到的换源排名都不一样 —— 而那些毫秒对用户毫无意义。
 * 只有慢到肉眼可感（超过一个桶）才让它往后排。
 */
export const RANK_TIME_BUCKET_MS: number = 200;
/** 作者未知（书源没给作者）时的中性分：既不奖励也不淘汰 */
export const MATCH_UNKNOWN_AUTHOR_SCORE: number = 8;
/** 章节数未知（还没补目录）时的中性分 */
export const MATCH_UNKNOWN_CHAPTER_SCORE: number = 8;

/** 换源候选补详情（目录条数/封面/简介）的条数上限：只补前 N 个，避免把全网都爬一遍 */
export const CANDIDATE_ENRICH_LIMIT: number = 6;

/** 封面请求超时（ms） */
export const COVER_CONNECT_TIMEOUT_MS: number = 15000;
export const COVER_READ_TIMEOUT_MS: number = 30000;
/** 封面缓存子目录（相对 FileUtils.cacheDir()） */
export const COVER_CACHE_DIR: string = 'covers';

/**
 * 「自动生成的占位封面」特征（统一小写比对）。
 *
 * 空 coverUrl 时 BookCoverView 画书名首字色块，那也是一种自动生成的占位；
 * 此外书源/豆瓣常直接返回一张站点默认灰图（不是空串），这类封面同样不是真封面，
 * 刷新时应尝试从网络换一张。只列具体组合，不用裸 `default` —— 会误伤
 * `defaultcdn.com` 这类正常域名。
 */
const COVER_PLACEHOLDER_MARKERS: string[] = [
  'book-default-lpic.gif', 'nocover', 'no_cover', 'noimage', 'no_image',
  'nopic', 'no_pic', 'defaultcover', 'default_cover', 'cover_default',
  'placeholder', 'blank.gif', 'grey.gif', 'gray.gif'
];

/** 书名里要剥掉的后缀噪声（站点标题党常见写法） */
const BOOK_NAME_NOISE: string[] = [
  '全文免费阅读', '最新章节列表', '最新章节', '全文阅读', '无弹窗', '免费阅读',
  '在线阅读', 'txt下载', 'TXT下载', '小说', '全文',
];
/** 作者里要剥掉的尾巴 */
const AUTHOR_NOISE: string[] = ['著', '作', '编著', '编', '译', '原作', '作者'];

/**
 * 展示层清洗用的两条正则，逐字对齐上游 AppPattern：
 *   nameRegex   = `\s+作\s*者.*|\s+\S+\s+著`
 *   authorRegex = `^\s*作\s*者[:：\s]+|\s+著`
 * 只处理「尾部粘了作者信息」这一种站点写法，不删书名本身的字样。
 */
const DISPLAY_NAME_NOISE: RegExp = /\s+作\s*者.*|\s+\S+\s+著/;
const DISPLAY_AUTHOR_NOISE: RegExp = /^\s*作\s*者[:：\s]+|\s+著/;

/** 章节标题里要剪掉的噪声（与 StringUtils.chapterNameKey 的口径不同：这里不删「第N章」） */
const INTRO_TAG_PATTERN: RegExp = /<[^>]*>/g;

/* ═══════════════════════ 网络抽象（可注入 → Node 断言无需真网络） ═══════════════════════ */

/**
 * 页面取文接口。默认实现走 AnalyzeUrl + HttpClient（真机路径），
 * 测试里注入假实现即可把「规则解析 → 评分 → 排序」整条链路跑成断言。
 */
export interface BookInfoHttp {
  /** 按书源规则取页面文本（ruleUrl 里可含 {{key}} / {{page}} / 选项段） */
  fetchText(ruleUrl: string, source: BookSource | null, key: string): Promise<StrResponse>;
}

/**
 * 阅读会话改挂通道（换源后旧书 URL 消失，时长统计要跟着新副本走）。
 *
 * 为什么用回调注入而不是直接 import ReadRecordRepository：那边依赖
 * relationalStore / DbProvider，会让本类的 Node 断言多背一层真机依赖；
 * 页面（唯一知道「DB 已就绪」的地方）注入一个 lambda 即可，测试里传 null 就跳过。
 */
export type ReadSessionMigrator =
  (oldBookUrl: string, newBookUrl: string, newBookName: string, newBookAuthor: string) => Promise<void>;

/** 真机默认实现：AnalyzeUrl 解析规则 → HttpClient 发请求 */
export class AnalyzeUrlHttp implements BookInfoHttp {
  async fetchText(ruleUrl: string, source: BookSource | null, key: string): Promise<StrResponse> {
    const headerMap: Map<string, string> = source === null
      ? new Map<string, string>() : source.getHeaderMap(DEFAULT_USER_AGENT);
    const params: AnalyzeUrlParams = {
      key: key,
      page: 1,
      baseUrl: source === null ? '' : source.bookSourceUrl,
      headerMap: headerMap,
      limiterKey: source === null ? '' : source.bookSourceUrl,
      concurrentRate: source === null ? '' : source.concurrentRate,
      jsEvaluator: SHARED_JS_EVALUATOR,
    };
    const analyzerUrl: AnalyzeUrl = new AnalyzeUrl(ruleUrl, params);
    analyzerUrl.parse();
    return await analyzerUrl.send();
  }
}

/* ═══════════════════════ 评分 / 候选 / 预览（全部可断言的数据类） ═══════════════════════ */

/** 匹配度明细（0～100 分 + 三段构成，UI 可直接展示，测试逐段断言） */
export class CandidateScore {
  /** 书名分 0..MATCH_NAME_WEIGHT */
  nameScore: number = 0;
  /** 作者分 0..MATCH_AUTHOR_WEIGHT */
  authorScore: number = 0;
  /** 章节数分 0..MATCH_CHAPTER_WEIGHT */
  chapterScore: number = 0;
  /** 总分 0..100 */
  total: number = 0;

  constructor(nameScore: number = 0, authorScore: number = 0, chapterScore: number = 0) {
    this.nameScore = nameScore;
    this.authorScore = authorScore;
    this.chapterScore = chapterScore;
    this.total = nameScore + authorScore + chapterScore;
  }
}

/**
 * 一条换源候选（= 某个书源搜到的「同一本书」）。
 * 字段扁平、全基本类型：@Observed 不观察嵌套对象内层字段，整体替换才会刷新。
 * 颜色/图标不在这里：只给 matched* 布尔与分数，页面按主题 token 取色。
 */
export class SourceCandidate {
  /** 书源地址（身份） */
  sourceUrl: string = '';
  /** 书源名（展示） */
  sourceName: string = '';
  /** 候选书的地址（换源后它成为新的 bookUrl） */
  bookUrl: string = '';
  name: string = '';
  author: string = '';
  kind: string = '';
  wordCount: string = '';
  coverUrl: string = '';
  /** 简介（已转纯文本，超长会截断成摘要） */
  intro: string = '';
  latestChapterTitle: string = '';
  /** 目录条数；-1 = 还没补（详情页只补前 N 个） */
  chapterCount: number = -1;
  /** 本次搜索耗时（ms） */
  respondTimeMs: number = 0;
  /** 书源在书源列表里的顺序（同分时的稳定序） */
  originOrder: number = 0;

  /* ── 评分（applyCandidates 写入） ── */
  score: number = 0;
  nameScore: number = 0;
  authorScore: number = 0;
  chapterScore: number = 0;
  /** 书名归一后完全相同 */
  isSameName: boolean = false;
  /** 书名归一后互相包含 */
  isNameContained: boolean = false;
  /** 作者归一后匹配（含互相包含） */
  isSameAuthor: boolean = false;
  /**
   * 是否来自「搜索结果已经命中」的来源（详情页从搜索结果进来时预填的候选）。
   *
   * 这类候选不需要再过评分阈值：搜索阶段已经按「同名同作者」归并验过一次，
   * 阈值会因为它没有章节数（-1）或标题带后缀（「××（精校版）」）而误杀。
   */
  fromSearchResult: boolean = false;

  /** 是否已有目录条数（详情页据此显示「N 章」或「—」） */
  hasChapterCount(): boolean {
    return this.chapterCount > 0;
  }

  /** 章节数文案（未知返回 '—'） */
  chapterCountText(): string {
    return this.chapterCount > 0 ? `${this.chapterCount} 章` : '—';
  }

  /** 耗时文案 */
  respondTimeText(): string {
    return this.respondTimeMs > 0 ? `${this.respondTimeMs} ms` : '—';
  }

  /** 评分文案（列表右侧） */
  scoreText(): string {
    return `${this.score} 分`;
  }
}

/**
 * 「加入书架时发现书架里已有同一部作品（不同源）」的展示数据。
 *
 * 对应上游 `BookshelfConflict` + `BookshelfConflictSheet`：用户要在
 * **共存**（两本都留，各自独立计时）和 **迁移**（用当前源替换旧的，保住进度/分组/缓存）
 * 之间做一次选择，不能默认二选一糊过去。
 */
export class ShelfConflict {
  /** 书架里已有的那本的地址（迁移时作为被替换的旧书） */
  existingUrl: string = '';
  existingName: string = '';
  existingSourceName: string = '';
  /** 已有那本的目录条数（0 = 未知） */
  existingChapterNum: number = 0;
  /** 已有那本的进度文案（「第 300 章 · 第四十二章」/「还没开始读」） */
  existingProgressText: string = '';
  /** 已有那本所属分组（共存时沿用，别把新副本丢进默认分组） */
  existingGroupId: number = 0;
  /** 本次要加入的那本（当前页面展示的来源） */
  incomingSourceName: string = '';
  incomingChapterNum: number = 0;

  /**
   * 迁移会删掉旧副本，目录拿不到就无从重算进度 —— 这种情况只允许共存。
   */
  canMigrate: boolean = false;
}

/** 目录预览里的一行 */
export class TocPreviewItem {
  /** 章节在目录里的 0 基序号（点击进阅读要用） */
  chapterIndex: number = 0;
  /** 展示用 1 基序号 */
  displayIndex: number = 1;
  title: string = '';
  /** 该章在书源处的地址（点击进阅读的兜底） */
  url: string = '';
  isVip: boolean = false;
}

/** 详情页从书源解析出来的字段集（解析与落状态的中间产物） */
export class BookDetailDraft {
  name: string = '';
  author: string = '';
  kind: string = '';
  wordCount: string = '';
  /** 原始简介（可能带 HTML，展示前过 plainText） */
  intro: string = '';
  /** 封面绝对地址 */
  coverUrl: string = '';
  /** 最新章节名 */
  latestChapterTitle: string = '';
  /** 目录页绝对地址（详情里没配就回落到详情页地址） */
  tocUrl: string = '';
  /** 详情页实际地址（相对链接按它补全） */
  infoUrl: string = '';
  /**
   * 书源声明了 `ruleBookInfo.canReName` —— 允许用详情页的书名/作者覆盖已有值。
   *
   * 上游（BookInfo.kt:65）`mCanReName = canReName && !infoRule.canReName.isNullOrBlank()`：
   * 只把该字段当**开关**看（内容本身不解析），没声明就保护用户已有的书名/作者不被改。
   */
  canReName: boolean = false;
  /** `ruleBookInfo.downloadUrls` 解析结果（只对「只提供下载服务」的书生效，上游 isWebFile） */
  downloadUrls: string[] = [];
}

/** 目录规则里的「卷名」形态：chapterName 规则本身的语义标记 */
export class ChapterNamePlan {
  /** 真正取标题用的规则 */
  nameRule: string = '';
  /** 该行是卷名（取自 ruleToc.isVolume 是否配置） */
  isVolumeRow: boolean = false;
}

/* ═══════════════════════ ViewModel ═══════════════════════ */

/**
 * 书籍详情 ViewModel。
 *
 * 用法（页面）：
 *   @State private vm: BookInfoViewModel = new BookInfoViewModel(tryBookRepo(), tryChapterRepo(), trySourceRepo());
 *   aboutToAppear() { this.vm.openBook(this.resolveBookUrl()); }
 *   之后页面只读 vm 的**扁平字段**（name / introText / previewChapters / candidates …），
 *   事件一律转发回 VM 方法（VM 内部再回调仓储与网络）。
 */
@Observed
export class BookInfoViewModel {

  /* ── 依赖（全部可空：DB 未就绪时页面照样能画骨架，动作给出明确报错） ── */
  private bookRepo: BookRepository | null = null;
  private chapterRepo: ChapterRepository | null = null;
  private sourceRepo: BookSourceRepository | null = null;
  /** 取文通道（默认 AnalyzeUrl + HttpClient；测试注入假实现） */
  private fetcher: BookInfoHttp = new AnalyzeUrlHttp();
  /**
   * 关联书籍用的发现请求通道。与搜索/发现同一条链路（AnalyzeUrlFetcher），
   * 保证 header / 源变量 / 限流口径一致。
   */
  private relatedFetcher: SearchFetcher = new AnalyzeUrlFetcher();
  /** 阅读会话改挂通道（页面注入；null = 跳过，测试/离线场景不做） */
  private sessionMigrator: ReadSessionMigrator | null = null;
  /** 换源搜索的取消标志（用户在弹层里点「停止」） */
  private searchCancelled: boolean = false;

  /** 当前书实体（页面不展示但要原样带回的字段：group / readConfig / customTag …） */
  private book: Book | null = null;
  /** 当前书源（换源/详情解析都要它的规则） */
  private currentSource: BookSource | null = null;
  /** 完整目录（内存里的最新一份；未落库时也要能显示"共 N 章"） */
  private chapters: BookChapter[] = [];

  /* ── 书信息（扁平展示字段） ── */
  bookUrl: string = '';
  name: string = '';
  author: string = '';
  kind: string = '';
  wordCount: string = '';
  coverUrl: string = '';
  customCoverUrl: string = '';
  latestChapterTitle: string = '';
  origin: string = '';
  originName: string = '';
  durChapterTitle: string = '';
  durChapterIndex: number = 0;
  durChapterPos: number = 0;
  /** 目录总章数 */
  totalChapterNum: number = 0;
  /** 是否已在书架 */
  inBookshelf: boolean = false;
  /** 是否本地书（本地书没有书源，换源/详情拉取要早退） */
  isLocal: boolean = false;
  /** 是否更新失败（type 带 update error 位） */
  parseFailed: boolean = false;

  /* ── 简介 ── */
  /** 展示用简介（已转纯文本 + 折叠空白） */
  introText: string = '';
  /** 是否展开 */
  introExpanded: boolean = false;
  /** 是否可展开（超长才显示按钮） */
  introCanExpand: boolean = false;

  /* ── 豆瓣资料（按书名查，获取不到字段显示「无」） ── */
  /** 豆瓣元数据（null = 没查到 / 未查） */
  doubanMeta: BookMeta | null = null;
  /** 是否正在查豆瓣 */
  doubanLoading: boolean = false;

  /* ── 目录预览 ── */
  previewChapters: TocPreviewItem[] = [];
  /** 预览章数（= previewChapters.length，扁平冗余一份方便页面画标题） */
  previewCount: number = 0;
  /** 目录是否还有更多（总章数 > 预览条数） */
  hasMoreChapters: boolean = false;

  /* ── 换源候选 ── */
  candidates: SourceCandidate[] = [];
  candidateCount: number = 0;
  /** 是否有可换的源 */
  hasCandidates: boolean = false;
  /** 逐源搜索进度文案 */
  searchProgressText: string = '';
  /** 已完成的源数 / 总源数 */
  searchedSourceCount: number = 0;
  totalSourceCount: number = 0;
  /**
   * 本次进入详情页后是否真的跑过一次「全网换源搜索」。
   *
   * 换源弹窗不再一打开就重搜：从搜索结果进来的书自带命中来源（先展示、可直接切），
   * 页面据此区分「已有预填候选」与「还没搜过，需要用户点搜索」两种空/满状态。
   */
  hasSearchedSources: boolean = false;
  /**
   * 搜索结果预填的候选（打开详情页时由路由参数带进来）。
   * 与 candidates 分开存：重新搜索时它要作为基底续用，不能被一次 replace 冲掉。
   */
  private preloaded: SourceCandidate[] = [];

  /* ── 加入书架的「同作品不同源」冲突 ── */
  /**
   * 命中冲突时非 null：页面据此弹「共存 / 迁移」面板。
   * 不能直接替用户选 —— 共存与迁移对阅读时长、分组、缓存的影响完全不同。
   */
  shelfConflict: ShelfConflict | null = null;
  /** 用户已经在面板里选过了：再走一次 addToShelf 时不要再拦（共存分支复用同一条上架链路） */
  private skipShelfConflictCheck: boolean = false;

  /* ── 封面缓存 ── */
  /** 沙箱里缓存好的封面路径（空串 = 没下载） */
  cachedCoverPath: string = '';
  /** cachedCoverPath 对应的远程地址（地址变了要重下） */
  private cachedCoverSource: string = '';
  /**
   * 最近一次「本页自己写封面进库」的时间戳。
   * 写库会广播 `dcb:books`，而详情页自己也订阅了它 —— 不认自己这一下就会
   * reload → 补封面 → updateBook → 再广播，顶栏永远「刷新中」。
   */
  lastSelfCoverWriteAt: number = 0;

  /* ── 加载态 ── */
  isLoadingInfo: boolean = false;
  isLoadingToc: boolean = false;
  isSearchingSources: boolean = false;
  /** 详情是否已经成功拉取过（决定页面画骨架还是 loading） */
  loadedOnce: boolean = false;
  /**
   * 本次打开是否已经因为 `preUpdateJs` 里调了 `java.refreshTocUrl()`
   * 重拉过一次书籍详情。用于防止「重拉 → 又要求重拉」死循环。
   */
  private tocUrlRefreshed: boolean = false;
  /** 错误文案（详情拉取失败） */
  loadError: string = '';
  /** 一次性提示（toast 用；页面读走后再调 clearNotice） */
  noticeText: string = '';
  /** 关联书籍模块（ruleBookInfo.relatedBooks；空数组 = 该源没配或没取到） */
  relatedModules: RelatedBooksModule[] = [];
  isLoadingRelated: boolean = false;

  constructor(bookRepo: BookRepository | null = null, chapterRepo: ChapterRepository | null = null,
    sourceRepo: BookSourceRepository | null = null) {
    this.bookRepo = bookRepo;
    this.chapterRepo = chapterRepo;
    this.sourceRepo = sourceRepo;
  }

  /* ═══════════ 依赖注入 ═══════════ */

  /** 运行期换仓储（页面在 DB 初始化完成后塞进来） */
  attachRepositories(bookRepo: BookRepository, chapterRepo: ChapterRepository,
    sourceRepo: BookSourceRepository): void {
    this.bookRepo = bookRepo;
    this.chapterRepo = chapterRepo;
    this.sourceRepo = sourceRepo;
  }

  /** 注入取文通道（测试/离线预览用；不调用则走 AnalyzeUrl + HttpClient） */
  setFetcher(fetcher: BookInfoHttp): void {
    this.fetcher = fetcher;
  }

  /** 注入阅读会话改挂通道（换源时把旧书的阅读时长交给新副本） */
  setSessionMigrator(migrator: ReadSessionMigrator | null): void {
    this.sessionMigrator = migrator;
  }

  /** 供阅读页「刷新目录」读取解析结果 */
  getChapters(): BookChapter[] {
    return this.chapters.slice();
  }

  hasChapterRepository(): boolean {
    return this.chapterRepo !== null;
  }

  /**
   * 收集待下载章节（书详情页「缓存」入口）。
   * mode: 'all' 全部章节 / 'unread' 从当前阅读位置开始（含当前章）。
   * 卷名/占位章（url 为空）剔除——下载器对它们会 skip，提前过滤省一次查询。
   */
  async collectChaptersForDownload(mode: string): Promise<ChapterRef[]> {
    if (this.chapterRepo === null || this.bookUrl.length === 0) {
      return [];
    }
    const list: BookChapter[] = await this.chapterRepo.getChapterList(this.bookUrl);
    const from: number = mode === 'unread'
      ? Math.max(0, Math.floor(this.durChapterIndex))
      : 0;
    return chaptersToRefs(list, from);
  }

  hasSourceRepository(): boolean {
    return this.sourceRepo !== null;
  }

  private requireBookRepo(): BookRepository {
    const repo: BookRepository | null = this.bookRepo;
    if (repo === null) {
      throw new Error('BookInfoViewModel: 未注入 BookRepository，无法执行书籍数据库操作');
    }
    return repo;
  }

  private requireChapterRepo(): ChapterRepository {
    const repo: ChapterRepository | null = this.chapterRepo;
    if (repo === null) {
      throw new Error('BookInfoViewModel: 未注入 ChapterRepository，无法读取目录');
    }
    return repo;
  }

  private requireSourceRepo(): BookSourceRepository {
    const repo: BookSourceRepository | null = this.sourceRepo;
    if (repo === null) {
      throw new Error('BookInfoViewModel: 未注入 BookSourceRepository，无法读取书源');
    }
    return repo;
  }

  /* ═══════════ 打开（详情页入口） ═══════════ */

  /**
   * 打开一本书（书架里的书）：
   *   ① 读库拿整行 → 应用到展示字段
   *   ② 目录先用库里的（离线也能看预览），再按需联网刷新
   *   ③ 书源存在且是网络书 → loadDetail 拉详情 + 目录
   * @returns 是否成功打开（书架里没有这本书时返回 false）
   */
  async openBook(bookUrl: string): Promise<boolean> {
    this.resetAll();
    this.bookUrl = bookUrl;
    const repo: BookRepository | null = this.bookRepo;
    if (repo === null) {
      this.loadError = '数据库未就绪';
      return false;
    }
    let entity: Book | null = null;
    try {
      entity = await repo.getBook(bookUrl);
    } catch (raw) {
      this.loadError = '读取书籍失败：' + BookInfoViewModel.reasonOf(raw);
      return false;
    }
    if (entity === null) {
      this.loadError = '书架里没有这本书';
      return false;
    }
    this.inBookshelf = true;
    this.applyBookEntity(entity);
    await this.loadStoredToc(bookUrl);
    await this.loadDetail(true);
    return true;
  }

  /**
   * 打开一条搜索结果（书还没上架，详情页从候选进入）。
   * 全部字段来自候选，详情/目录按书源规则现拉。
   */
  async openCandidate(candidate: SourceCandidate): Promise<boolean> {
    this.resetAll();
    this.bookUrl = candidate.bookUrl;
    this.name = candidate.name;
    this.author = candidate.author;
    this.kind = candidate.kind;
    this.wordCount = candidate.wordCount;
    this.coverUrl = candidate.coverUrl;
    this.origin = candidate.sourceUrl;
    this.originName = candidate.sourceName;
    this.latestChapterTitle = candidate.latestChapterTitle;
    this.introText = candidate.intro;
    this.introCanExpand = candidate.intro.length > INTRO_EXPAND_THRESHOLD;
    this.inBookshelf = false;
    this.isLocal = false;
    const book: Book = new Book();
    book.bookUrl = candidate.bookUrl;
    book.name = candidate.name;
    book.author = candidate.author;
    book.kind = candidate.kind;
    book.wordCount = candidate.wordCount;
    book.coverUrl = candidate.coverUrl;
    book.intro = candidate.intro;
    book.latestChapterTitle = candidate.latestChapterTitle;
    book.origin = candidate.sourceUrl;
    book.originName = candidate.sourceName;
    this.book = book;
    await this.loadDetail(true);
    return true;
  }

  /**
   * 从搜索结果进详情时，是否该按「搜索候选」打开而不是书架实体。
   *
   * 搜索结果的详情地址可能撞上书架里另一来源的书（不同源共用同一个 URL）。
   * 此时若读库命中了那个书架实体，就不能直接用它 —— 书名/作者/目录都会是另一本。
   */
  static shouldPreferSearchCandidate(shelfOrigin: string, routeOrigin: string,
    fromSearch: string): boolean {
    if (fromSearch !== '1' || routeOrigin.length === 0) {
      return false;
    }
    return shelfOrigin !== routeOrigin;
  }

  /** 实体 → 展示字段（唯一的入口，避免各处漏字段） */
  applyBookEntity(book: Book): void {
    this.book = book;
    this.bookUrl = book.bookUrl;
    this.name = book.name.length > 0 ? book.name : '未命名';
    this.author = book.author;
    this.kind = book.kind;
    this.wordCount = book.wordCount;
    this.coverUrl = book.coverUrl;
    this.customCoverUrl = book.customCoverUrl;
    this.latestChapterTitle = book.latestChapterTitle;
    this.origin = book.origin;
    this.originName = book.originName;
    this.durChapterTitle = book.durChapterTitle;
    this.durChapterIndex = book.durChapterIndex;
    this.durChapterPos = book.durChapterPos;
    this.totalChapterNum = book.totalChapterNum;
    this.isLocal = (book.type & BOOK_TYPE_LOCAL) > 0;
    this.introText = BookInfoViewModel.plainText(book.customIntro.length > 0
      ? book.customIntro : book.intro);
    this.introCanExpand = this.introText.length > INTRO_EXPAND_THRESHOLD;
    this.introExpanded = false;
  }

  /** 清空所有状态（重进详情页 / 换书时） */
  private resetAll(): void {
    this.book = null;
    this.currentSource = null;
    this.tocUrlRefreshed = false;
    this.chapters = [];
    this.bookUrl = '';
    this.name = '';
    this.author = '';
    this.kind = '';
    this.wordCount = '';
    this.coverUrl = '';
    this.customCoverUrl = '';
    this.latestChapterTitle = '';
    this.origin = '';
    this.originName = '';
    this.durChapterTitle = '';
    this.durChapterIndex = 0;
    this.durChapterPos = 0;
    this.totalChapterNum = 0;
    this.inBookshelf = false;
    this.isLocal = false;
    this.parseFailed = false;
    this.introText = '';
    this.introExpanded = false;
    this.introCanExpand = false;
    this.previewChapters = [];
    this.previewCount = 0;
    this.hasMoreChapters = false;
    this.candidates = [];
    this.candidateCount = 0;
    this.hasCandidates = false;
    this.searchProgressText = '';
    this.searchedSourceCount = 0;
    this.totalSourceCount = 0;
    this.hasSearchedSources = false;
    this.preloaded = [];
    this.shelfConflict = null;
    this.skipShelfConflictCheck = false;
    this.loadedOnce = false;
    this.relatedModules = [];
    this.loadError = '';
    this.noticeText = '';
  }

  /* ═══════════ 目录（库里的一份） ═══════════ */

  /** 用库里的目录填预览（离线可用）；库里没有就保持原样，等联网拉 */
  private async loadStoredToc(bookUrl: string): Promise<void> {
    const repo: ChapterRepository | null = this.chapterRepo;
    if (repo === null || bookUrl.length === 0) {
      return;
    }
    try {
      const list: BookChapter[] = await repo.getChapterList(bookUrl);
      if (list.length > 0) {
        this.applyChapters(list);
      }
    } catch (raw) {
      console.warn('[BookInfoViewModel] 本地目录读取失败: ' + BookInfoViewModel.reasonOf(raw));
    }
  }

  /* ═══════════ 详情 + 目录（联网） ═══════════ */

  /**
   * 拉详情：书源 ruleBookInfo 解析简介/封面/分类/字数/目录地址，随后拉目录。
   * @param refreshToc 是否顺带重拉目录（false = 只更新详情字段）
   * @returns 是否成功
   */
  async loadDetail(refreshToc: boolean = true): Promise<boolean> {
    if (this.isLocal) {
      // 本地书没有书源：详情来自书籍实体本身
      this.loadedOnce = true;
      return true;
    }
    const sourceRepo: BookSourceRepository | null = this.sourceRepo;
    if (sourceRepo === null) {
      this.loadError = '书源库未就绪';
      return false;
    }
    if (this.bookUrl.length === 0) {
      this.loadError = '书籍地址为空';
      return false;
    }
    this.isLoadingInfo = true;
    this.loadError = '';
    try {
      const source: BookSource | null = await sourceRepo.getSource(this.origin);
      if (source === null) {
        // 书源被删了：不算致命，页面照样显示库里已有的简介
        this.loadError = '';
        this.noticeText = `书源不存在：${this.originName.length > 0 ? this.originName : this.origin}`;
        this.loadedOnce = true;
        return false;
      }
      this.currentSource = source;
      const currentBook: Book | null = this.book;
      const webFile: boolean = currentBook !== null && currentBook.isWebFile();
      const draft: BookDetailDraft =
        await this.fetchInfo(source, this.bookUrl, this.name, this.author, webFile);
      this.applyDraft(draft);
      this.loadedOnce = true;
      if (webFile) {
        // 上游 BookInfo.kt:168-180：只提供下载服务的站没有目录，改为取下载链接；
        // 取不到就报错（上游 throw NoStackTraceException("下载链接为空")）
        if (draft.downloadUrls.length === 0) {
          this.loadError = '下载链接为空';
          return false;
        }
        return true;
      }
      if (refreshToc) {
        await this.loadToc();
      }
      return true;
    } catch (raw) {
      this.loadError = '获取详情失败：' + BookInfoViewModel.reasonOf(raw);
      return false;
    } finally {
      this.isLoadingInfo = false;
    }
  }

  /**
   * 拉关联书籍（ruleBookInfo.relatedBooks）。
   *
   * 可选内容：失败/为空都不影响详情页，只是这一段不显示。单模块失败在
   * RelatedBooks.load 内部被吞掉（与上游一致）。
   */
  async loadRelatedBooks(): Promise<void> {
    const source: BookSource | null = this.currentSource;
    if (source === null || this.isLocal) {
      return;
    }
    if (source.getBookInfoRule().relatedBooks.trim().length === 0) {
      return;
    }
    this.isLoadingRelated = true;
    try {
      const modules: RelatedBooksModule[] = await RelatedBooks.load(source, this.bookUrl,
        this.relatedFetcher, SHARED_JS_EVALUATOR);
      this.relatedModules = modules;
    } catch (raw) {
      // 关联书籍是可选内容，不让它把详情页拖成失败态
      this.relatedModules = [];
    } finally {
      this.isLoadingRelated = false;
    }
  }

  /** 当前书的下载地址（只对「只提供下载服务」的书有值） */
  downloadUrlList(): string[] {
    const book: Book | null = this.book;
    return book === null ? [] : book.downloadUrls;
  }

  /**
   * 拉目录：source.ruleToc 解析 chapterList/chapterName/chapterUrl。
   * 目录地址优先用详情页给的 tocUrl，其次书实体的 tocUrl，最后回落到详情页本身。
   */
  async loadToc(): Promise<BookChapter[]> {
    const source: BookSource | null = this.currentSource;
    if (source === null) {
      return this.chapters;
    }
    if (this.isLocal) {
      return this.chapters;
    }
    // 书源可以在 ruleToc.preUpdateJs 里调 java.refreshTocUrl()，声明「目录地址已过期」。
    // 上游语义（AnalyzeRule.refreshTocUrl）是先重拉一次书籍详情（会重算 tocUrl）再拉目录。
    // 这里同一本书只重拉一次，避免「重拉 → 又要求重拉」死循环。
    if (!this.tocUrlRefreshed && await this.runPreUpdateJs(source)) {
      this.tocUrlRefreshed = true;
      this.noticeText = '书源要求重新抓取书籍详情（目录地址已更新）';
      try {
        const draft: BookDetailDraft =
          await this.fetchInfo(source, this.bookUrl, this.name, this.author, false);
        this.applyDraft(draft);
      } catch (raw) {
        // 重拉详情失败就用原来的 tocUrl 继续，不要因此拉不到目录
        this.noticeText = '重新抓取详情失败，沿用原目录地址';
      }
    }
    const tocUrl: string = BookInfoViewModel.resolveTocUrl(source, this.bookUrl, this.bookTocUrl());
    if (tocUrl.length === 0) {
      return this.chapters;
    }
    this.isLoadingToc = true;
    try {
      const list: BookChapter[] = await this.fetchToc(source, tocUrl, this.bookUrl);
      if (list.length > 0) {
        this.applyChapters(list);
        // 目录页/阅读页按 bookUrl 从库里读章节：只更新内存会让「刷新」看着成功，
        // 重新进目录却还是空的。ShelfTocPrefetcher 只在首次加入书架时补一次目录，
        // 存量书（尤其当时规则/接口失效的）拿不到第二次机会，这里主动落库。
        if (this.inBookshelf && this.book !== null && this.bookRepo !== null) {
          try {
            const saved: Book = await this.bookRepo.saveToc(this.book, list, this.book.bookUrl);
            // 这是一次手动刷新，不是站点更新：不要把全量章数算成「有更新」
            if (saved.lastCheckCount > 0) {
              saved.lastCheckCount = 0;
              await this.bookRepo.updateBook(saved);
            }
            this.book = saved;
          } catch (raw) {
            console.warn('[BookInfoViewModel] 目录落库失败: ' + BookInfoViewModel.reasonOf(raw));
          }
        }
      }
      return list;
    } catch (raw) {
      this.noticeText = '目录获取失败：' + BookInfoViewModel.reasonOf(raw);
      return this.chapters;
    } finally {
      this.isLoadingToc = false;
    }
  }

  /**
   * 拉目录前执行 `ruleToc.preUpdateJs`。
   *
   * 上游语义（`AnalyzeRule.refreshTocUrl`）：书源在这个脚本里调 `java.refreshTocUrl()`，
   * 表示「我给的目录地址会过期，请先重新抓一次书籍详情（会重算 tocUrl）再拉目录」。
   * 本项目此前**根本不执行 preUpdateJs**，所以那 19 个用它的源等于白写。
   *
   * @returns true = 书源要求重算 tocUrl（调用方应重拉详情后重试一次）
   */
  private async runPreUpdateJs(source: BookSource): Promise<boolean> {
    // 用字段而不是 getTocRule()：单测/适配对象的桩不一定实现了后者，
    // 这里少一次「方法不存在」的风险
    const rule: TocRule | null = (source === null || source === undefined)
      ? null : source.ruleToc;
    if (rule === null || rule === undefined) {
      return false;
    }
    const js: string = (rule.preUpdateJs === null || rule.preUpdateJs === undefined)
      ? '' : rule.preUpdateJs.trim();
    if (js.length === 0) {
      return false;
    }
    const analyzer: AnalyzeRule = BookInfoViewModel.buildAnalyzer(
      '', this.bookUrl, source, this.name, this.author, this.bookUrl);
    try {
      JsObjects.inject(analyzer, source, this.book, null);
      // preUpdateJs 通常不依赖 result（只做 java.refreshTocUrl()），给空内容即可
      analyzer.setContent('', this.bookUrl);
      await analyzer.getStringAsync(js);
    } catch (raw) {
      // 上游对 preUpdateJs 的异常也是吞掉的：脚本失败不该让整个目录拉不到
    }
    const kinds: string[] = analyzer.takePendingRefreshes();
    return kinds.indexOf('tocUrl') >= 0;
  }

  /** 书实体里的 tocUrl（没有实体时是空串） */
  private bookTocUrl(): string {
    const book: Book | null = this.book;
    return book === null ? '' : book.tocUrl;
  }

  /**
   * 目录地址决策（纯函数）：
   *   详情页 ruleBookInfo.tocUrl 取到的 → 书实体里存的 → 详情页本身（多数书源详情页即目录页）。
   */
  static resolveTocUrl(source: BookSource, bookUrl: string, storedTocUrl: string): string {
    if (storedTocUrl.length > 0) {
      return storedTocUrl;
    }
    if (bookUrl.length > 0) {
      return bookUrl;
    }
    return source.bookSourceUrl;
  }

  /**
   * 取详情页并解析 ruleBookInfo。
   * @param bookUrl 详情页地址（多数书源就是书籍地址）
   */
  private async fetchInfo(source: BookSource, bookUrl: string, bookName: string,
    bookAuthor: string, forWebFile: boolean = false): Promise<BookDetailDraft> {
    const rule: BookInfoRule = source.ruleBookInfo;
    const resp: StrResponse = await this.fetcher.fetchText(bookUrl, source, '');
    if (!resp.ok) {
      throw new Error(BookInfoViewModel.httpFailText('详情页', resp));
    }
    const pageUrl: string = resp.finalUrl.length > 0 ? resp.finalUrl : bookUrl;
    const analyzer: AnalyzeRule = BookInfoViewModel.buildAnalyzer(resp.body, pageUrl, source,
      bookName, bookAuthor, bookUrl, this.book === null ? null : this.book.variableMap());
    // @js 规则里 book.xxx 的取值来源（此前从未注入，全是空对象）
    JsObjects.inject(analyzer, source, this.book, null);
    BookInfoViewModel.applyBookInfoInit(analyzer, rule.init, pageUrl);
    return await BookInfoViewModel.parseBookInfo(analyzer, rule, pageUrl, forWebFile);
  }

  /**
   * ruleBookInfo.init —— **换解析根**，不是「先请求一次拿详情页地址」。
   *
   * 上游语义（BookInfo.kt:58-61）：
   * ```kotlin
   * infoRule.init?.let { analyzeRule.setContent(analyzeRule.getElement(it)) }
   * ```
   * 即：用 init 规则从**当前已取到的文档**里取出一个子文档，把后续所有字段
   * （name/author/intro/coverUrl/tocUrl…）的解析根换成它。不发第二个网络请求。
   *
   * 书源里的两种典型写法：
   *   · 详情信息塞在 `<script>` 的 JSON 字面量里 → init 取那段 JSON，
   *     后续字段规则写成 `$.book.name` 一类；
   *   · 真正的信息在页面里某个特定容器/兄弟节点里 → init 取那个容器。
   *
   * 本工程此前把 init 注释成「先取一次详情页地址」并直接不实现，导致这类书源
   * 详情页字段全空（书名/作者/简介/封面都可能读不出来）。
   *
   * **与上游的唯一差异**：init 取到空值时不切换解析根（上游会 `setContent(null)`
   * 抛异常或切成空串，整页字段全废）。这里退回原文档继续解析 —— init 写错的源
   * 至少还能读出一部分字段，比「什么都读不到」好排查。
   *
   * @returns 是否真的换了根（供调用方/测试断言）
   */
  static applyBookInfoInit(analyzer: AnalyzeRule, initRule: string, pageUrl: string): boolean {
    const rule: string = initRule.trim();
    if (rule.length === 0) {
      return false;
    }
    /**
     * 两条取值路径，按顺序试：
     *
     * ① `getElement`：规则选出的是一个**节点**（容器型 init 的常态）。
     *    换来的是节点，后续 CSS/XPath 字段还能继续在子树里找。
     * ② `getString`：规则末尾带 `@js`（去标签、JSON.parse 前的清洗等）时，
     *    getElements 只能拿到 JS 的返回值而不是节点，此时用它拿**文本**。
     *    换来的是字符串，下游字段按 JSON / 文本规则解析。
     *
     * 书源里读页面内嵌 JSON 的标准写法就是第 ② 条：
     * `@css:script[type=application/ld+json]@html@js:result.replace(/<[^>]+>/g,'')`
     */
    let sub: ESObject = null;
    try {
      sub = analyzer.getElement(rule);
    } catch (raw) {
      sub = null;
    }
    if (!BookInfoViewModel.isBlankSubContent(sub)) {
      try {
        analyzer.setContent(sub, pageUrl);
        return true;
      } catch (raw) {
        // 落到字符串路径
      }
    }
    let text: string = '';
    try {
      text = analyzer.getString(rule);
    } catch (raw) {
      return false;
    }
    if (text.trim().length === 0) {
      return false;
    }
    try {
      analyzer.setContent(text, pageUrl);
    } catch (raw) {
      return false;
    }
    return true;
  }

  /** init 取到的子文档算不算空（null / 空串 / 空数组三种；节点对象视为非空） */
  static isBlankSubContent(sub: ESObject): boolean {
    if (sub === null || sub === undefined) {
      return true;
    }
    if (typeof sub === 'string') {
      return (sub as string).trim().length === 0;
    }
    if (Array.isArray(sub)) {
      return (sub as ESObject[]).length === 0;
    }
    return false;
  }

  /**
   * 解析 ruleBookInfo（纯函数，可单测）。
   * 规则为空时**不覆盖**已有值（返回空串），由 applyDraft 决定保留旧值。
   */
  static async parseBookInfo(analyzer: AnalyzeRule, rule: BookInfoRule, pageUrl: string,
    forWebFile: boolean = false): Promise<BookDetailDraft> {
    const draft: BookDetailDraft = new BookDetailDraft();
    draft.infoUrl = pageUrl;
    draft.canReName = rule.canReName.trim().length > 0;
    if (forWebFile) {
      // 上游走 getStringList(..., isUrl = true)：逐条补成绝对地址，空的丢掉
      const raw: string[] = await analyzer.getStringListAsync(rule.downloadUrls);
      for (let i = 0; i < raw.length; i++) {
        const text: string = raw[i].trim();
        if (text.length === 0) {
          continue;
        }
        const abs: string = analyzer.getAbsoluteUrl(text);
        if (abs.length > 0) {
          draft.downloadUrls.push(abs);
        }
      }
    }
    draft.name = BookInfoViewModel.formatBookName(BookInfoViewModel.cleanText(await analyzer.getStringAsync(rule.name)));
    draft.author = BookInfoViewModel.formatBookAuthor(
      BookInfoViewModel.cleanText(await analyzer.getStringAsync(rule.author)));
    draft.kind = BookInfoViewModel.cleanText(await analyzer.getStringAsync(rule.kind));
    draft.wordCount = BookInfoViewModel.cleanText(await analyzer.getStringAsync(rule.wordCount));
    draft.intro = BookInfoViewModel.plainText(await analyzer.getStringAsync(rule.intro));
    draft.latestChapterTitle = BookInfoViewModel.cleanText(await analyzer.getStringAsync(rule.lastChapter));
    const cover: string = (await analyzer.getStringAsync(rule.coverUrl)).trim();
    draft.coverUrl = cover.length > 0 ? analyzer.getAbsoluteUrl(cover) : '';
    const toc: string = (await analyzer.getStringAsync(rule.tocUrl)).trim();
    // 目录规则取不到就沿用详情页地址（书源惯例：详情页 = 目录页）
    draft.tocUrl = toc.length > 0 ? analyzer.getAbsoluteUrl(toc) : pageUrl;
    return draft;
  }

  /** 取目录页并解析 ruleToc */
  private async fetchToc(source: BookSource, tocUrl: string, bookUrl: string): Promise<BookChapter[]> {
    const resp: StrResponse = await this.fetcher.fetchText(tocUrl, source, '');
    if (!resp.ok) {
      throw new Error(BookInfoViewModel.httpFailText('目录页', resp));
    }
    let pageUrl: string = resp.finalUrl.length > 0 ? resp.finalUrl : tocUrl;
    let body: string = resp.body;
    let analyzer: AnalyzeRule = BookInfoViewModel.buildAnalyzer(body, pageUrl, source,
      this.name, this.author, bookUrl, this.book === null ? null : this.book.variableMap());
    await BookInfoViewModel.prefetchWebJs(analyzer, source,
      BookInfoViewModel.tocRuleTexts(source.ruleToc), pageUrl);
    let list: BookChapter[] = await BookInfoViewModel.parseChapters(analyzer, source.ruleToc, bookUrl, pageUrl);
    // SPA 兜底：静态 HTML 里章节容器（如 #test）为空，章节靠 JS 渲染。
    // 判据：解析出的章节 URL 全部回落成 pageUrl（没拿到真实 href）。
    // 此时用 ArkWeb 渲染后取 DOM 重解析一次。
    if (list.length === 0 || list.every((c: BookChapter): boolean => c.url === pageUrl)) {
      const wf = await WebViewFetcher.instance().fetch(tocUrl, source.getHeaderMap(DEFAULT_USER_AGENT));
      if (wf.ok && wf.html.length > 0) {
        body = wf.html;
        pageUrl = wf.finalUrl.length > 0 ? wf.finalUrl : pageUrl;
        analyzer = BookInfoViewModel.buildAnalyzer(body, pageUrl, source, this.name, this.author,
          bookUrl, this.book === null ? null : this.book.variableMap());
        await BookInfoViewModel.prefetchWebJs(analyzer, source,
          BookInfoViewModel.tocRuleTexts(source.ruleToc), pageUrl);
        const webviewList: BookChapter[] = await BookInfoViewModel.parseChapters(analyzer,
          source.ruleToc, bookUrl, pageUrl);
        if (webviewList.length > 0 && !webviewList.every((c: BookChapter): boolean => c.url === pageUrl)) {
          list = webviewList;
        }
      }
    }
    const merged: BookChapter[] = await this.mergeNextTocPages(source, bookUrl, analyzer, pageUrl, list);
    // 目录标题格式化（ruleToc.formatJs）：必须在翻页合并之后跑，否则后续页的标题没被格式化
    BookInfoViewModel.applyFormatJs(analyzer, source.ruleToc, merged);
    return merged;
  }

  /**
   * 目录翻页：合并 ruleToc.nextTocUrl 指向的后续页。
   *
   * 对齐上游 BookChapterList.getChapterList（nextUrlList 串行翻页那段）：
   *   ① 首页解析完，用 nextTocUrl 规则取「下一页地址」列表（可能多个）；
   *   ② 排除当前页地址，其余进队列；
   *   ③ 顺次取页 → 用同一套 toc 规则解析 → 追加 → 再取下一页地址；
   *   ④ 已访问过的地址不再取（上游用 `nextUrlList.contains` 做同样的事）。
   *
   * 与上游的差异只有两处，都是护栏：
   *   · 页数上限 MAX_TOC_PAGES（上游没有上限，靠协程取消兜底）；
   *   · 多地址时**串行**而不是并发（上游 >1 个地址会并发拉）。串行的理由是：
   *     并发拉目录页对书源压力最大且最容易被判为爬虫，而目录页总数通常 2~5 个，
   *     串行慢不了多少。翻页日志里能看到实际页数。
   *
   * 合并后统一按 `url + 标题` 去重（分页边界常把同一章放两页），并重排 index ——
   * 否则首页之后的章节 index 会重复，阅读器按 index 定位会跳错章。
   */
  private async mergeNextTocPages(source: BookSource, bookUrl: string, firstAnalyzer: AnalyzeRule,
    firstPageUrl: string, firstList: BookChapter[]): Promise<BookChapter[]> {
    const nextRule: string = source.ruleToc.nextTocUrl.trim();
    if (nextRule.length === 0 || firstList.length === 0) {
      return firstList;
    }
    const merged: BookChapter[] = firstList.slice();
    const visited: Set<string> = new Set<string>();
    visited.add(firstPageUrl);
    const queue: string[] = BookInfoViewModel.collectNextUrls(firstAnalyzer, nextRule, firstPageUrl);
    let pages: number = 1;
    while (queue.length > 0 && pages < MAX_TOC_PAGES) {
      const nextUrl: string = queue.shift() as string;
      if (visited.has(nextUrl)) {
        continue;
      }
      visited.add(nextUrl);
      let resp: StrResponse;
      try {
        resp = await this.fetcher.fetchText(nextUrl, source, '');
      } catch (raw) {
        break;   // 后续页拉不到：保留已拿到的部分，不让整次目录加载失败
      }
      if (!resp.ok) {
        break;
      }
      pages += 1;
      const pageUrl: string = resp.finalUrl.length > 0 ? resp.finalUrl : nextUrl;
      const analyzer: AnalyzeRule = BookInfoViewModel.buildAnalyzer(resp.body, pageUrl, source,
        this.name, this.author, bookUrl);
      const pageList: BookChapter[] = await BookInfoViewModel.parseChapters(analyzer, source.ruleToc,
        bookUrl, pageUrl);
      for (let i = 0; i < pageList.length; i++) {
        merged.push(pageList[i]);
      }
      const more: string[] = BookInfoViewModel.collectNextUrls(analyzer, nextRule, pageUrl);
      for (let i = 0; i < more.length; i++) {
        if (!visited.has(more[i]) && queue.indexOf(more[i]) < 0) {
          queue.push(more[i]);
        }
      }
    }
    if (queue.length > 0) {
      this.noticeText = `目录已翻 ${pages} 页（上限 ${MAX_TOC_PAGES}），后续章节未取；可到书源设置里检查「下一页目录」规则`;
    }
    return BookInfoViewModel.dedupeChapters(merged);
  }

  /**
   * 取「下一页」地址列表。
   *
   * nextTocUrl / nextContentUrl 的规则值可能一次给出多个地址（`@js` 返回数组、
   * 或 `&&`/`||` 组合规则），所以用 getStringList 而不是 getString。
   * 相对地址按当前页绝对化；等于当前页的直接丢掉（上游同样排除 redirectUrl）。
   */
  static collectNextUrls(analyzer: AnalyzeRule, rule: string, pageUrl: string): string[] {
    let raw: string[] = [];
    try {
      raw = analyzer.getStringList(rule);
    } catch (rawErr) {
      return [];
    }
    const out: string[] = [];
    for (let i = 0; i < raw.length; i++) {
      const text: string = raw[i].trim();
      if (text.length === 0) {
        continue;
      }
      let abs: string = text;
      try {
        abs = analyzer.getAbsoluteUrl(text);
      } catch (rawErr) {
        continue;
      }
      if (abs.length === 0 || abs === pageUrl) {
        continue;
      }
      if (out.indexOf(abs) < 0) {
        out.push(abs);
      }
    }
    return out;
  }

  /** 章节去重（url + 标题）+ index 重排；保持首次出现的顺序 */
  static dedupeChapters(list: BookChapter[]): BookChapter[] {
    const seen: Set<string> = new Set<string>();
    const out: BookChapter[] = [];
    for (let i = 0; i < list.length; i++) {
      const chapter: BookChapter = list[i];
      const key: string = chapter.url + '\u0001' + chapter.title;
      if (seen.has(key)) {
        continue;
      }
      seen.add(key);
      chapter.index = out.length;
      out.push(chapter);
    }
    return out;
  }

  /**
   * 解析 ruleToc 成章节列表（纯函数，可单测）。
   * 对应上游 BookChapterList.getTocList 的主干：
   *   chapterList → 每项的 chapterName / chapterUrl 规则 → 绝对化 → 组装 BookChapter。
   * `ruleToc.isVolume` 配了时逐行求值：取到非空文本的那一行是卷名（isVolume = true）。
   */
  /**
   * `ruleToc.formatJs`：逐章跑一段 JS 格式化标题（对齐上游 BookChapterList.getChapterList）。
   *
   * 上游绑定：gInt=0（原样提供）、index=i+1、title=当前标题、chapter=章节对象。
   * 脚本返回值非空则替换标题；单章抛错只跳过这一章，不影响整份目录。
   *
   * 这类规则在书源里干的事：去掉标题尾巴上的更新时间/广告、把「第12章」补成
   * 「第十二章」、剔除卷名行等。不做的话这些噪声会原样显示在目录里。
   */
  static applyFormatJs(analyzer: AnalyzeRule, rule: TocRule, list: BookChapter[]): void {
    const formatJs: string = (rule.formatJs === null || rule.formatJs === undefined)
      ? '' : rule.formatJs.trim();
    if (formatJs.length === 0 || list.length === 0) {
      return;
    }
    for (let i = 0; i < list.length; i++) {
      const chapter: BookChapter = list[i];
      const vars: Map<string, string> = new Map<string, string>();
      vars.set('gInt', '0');
      vars.set('index', `${i + 1}`);
      vars.set('title', chapter.title);
      let formatted: string = '';
      try {
        formatted = analyzer.evalJSWithVars(formatJs, vars, null).trim();
      } catch (e) {
        formatted = '';
      }
      if (formatted.length > 0) {
        chapter.title = formatted;
      }
    }
  }

  /**
   * 判定一个章节 URL 规则是不是 legado 的 `url,{...选项}` 写法。
   *
   * 这类规则的选项段（POST body / headers）格式化后天然带换行，
   * 所以不能按「含换行 = 容器行」剔除。判据：拆出逗号前的 urlPart，
   * 必须是 http(s) 绝对地址；逗号后必须是 `{` 开头的 JSON 对象文本。
   */
  static isUrlRuleWithOptions(raw: string): boolean {
    const split = AnalyzeUrl.splitOption(raw);
    if (!split.found) {
      return false;
    }
    const urlPart: string = split.urlPart.trim();
    const opt: string = split.optionText.trim();
    if (!urlPart.startsWith('http://') && !urlPart.startsWith('https://')) {
      return false;
    }
    return opt.startsWith('{') && opt.endsWith('}');
  }

  static async parseChapters(analyzer: AnalyzeRule, rule: TocRule, bookUrl: string,
    pageUrl: string): Promise<BookChapter[]> {
    const out: BookChapter[] = [];
    /**
     * 目录列表规则的前缀：`-` / `+`。
     *
     * 上游 BookChapterList 里这两个前缀是**排序意图标记**，不是规则的一部分：
     *   · `-` → 站点给的是正序（旧→新），最终列表要**反序**（上游 `reverse = true`
     *          时跳过 `chapterList.reverse()`，净效果就是相对默认反过来）
     *   · `+` → 显式正序（与默认相同，只是写出来不歧义）
     *
     * 剥前缀本身就是个真 bug 修复：剥之前，以 `-` 开头的书源会把 `-` 当成
     * 选择器/XPath 的一部分，一个章节都解析不出来。但**只剥不反序也不对** ——
     * 那等于把上游的排序意图丢掉，用户看到的是倒着的目录。
     */
    let listRule: string = rule.chapterList.trim();
    let reverseList: boolean = false;
    if (listRule.startsWith('-')) {
      reverseList = true;
      listRule = listRule.substring(1).trim();
    } else if (listRule.startsWith('+')) {
      listRule = listRule.substring(1).trim();
    }
    if (listRule.length === 0) {
      return out;
    }
    const elements: ESObject[] = analyzer.getElements(listRule);
    const namePlan: ChapterNamePlan = BookInfoViewModel.planChapterName(rule);
    for (let i = 0; i < elements.length; i++) {
      const element: ESObject = elements[i];
      let title: string = BookInfoViewModel.cleanText(await analyzer.getStringAsync(namePlan.nameRule, element));
      const volumeText: string = namePlan.isVolumeRow
        ? BookInfoViewModel.cleanText(await analyzer.getStringAsync(rule.isVolume, element)) : '';
      const isVolume: boolean = volumeText.length > 0;
      if (isVolume && title.length === 0) {
        title = volumeText;
      }
      const rawUrl: string = (await analyzer.getStringAsync(rule.chapterUrl, element)).trim();
      const url: string = rawUrl.length > 0 ? analyzer.getAbsoluteUrl(rawUrl) : pageUrl;
      if (title.length === 0 && rawUrl.length === 0) {
        continue;
      }
      // 容器行剔除（同 parseSearchItem：链式 chapterList 规则会把列表容器本身带进来，
      // 它的取值是整段文本拼接，含换行）。
      // ⚠ 但 `url,{...}` 选项段规则（legado 的 POST/headers 写法）本身就带换行：
      //   `https://x.com/api,{\n"method":"POST","body":{...}\n}`
      //   它前半段是合法 http(s) 地址，是**真章节**，不能当容器行丢掉。
      if (title.indexOf('\n') >= 0 ||
          (rawUrl.indexOf('\n') >= 0 && !BookInfoViewModel.isUrlRuleWithOptions(rawUrl))) {
        continue;
      }
      const chapter: BookChapter = new BookChapter();
      chapter.url = url;
      chapter.title = title.length > 0 ? title : `第 ${i + 1} 章`;
      chapter.bookUrl = bookUrl;
      chapter.baseUrl = pageUrl;
      chapter.index = out.length;
      chapter.isVolume = isVolume;
      chapter.isVip = BookInfoViewModel.truthy(await analyzer.getStringAsync(rule.isVip, element));
      chapter.isPay = BookInfoViewModel.truthy(await analyzer.getStringAsync(rule.isPay, element));
      chapter.tag = BookInfoViewModel.cleanText(await analyzer.getStringAsync(rule.updateTime, element));
      out.push(chapter);
    }
    if (reverseList) {
      out.reverse();
      for (let i = 0; i < out.length; i++) {
        out[i].index = i;
      }
    }
    return out;
  }

  /** 目录标题规则形态：只有「配了 isVolume 规则」这一种约定，不做未实现的上游写法 */
  static planChapterName(rule: TocRule): ChapterNamePlan {
    const plan: ChapterNamePlan = new ChapterNamePlan();
    const nameRule: string = rule.chapterName.trim();
    plan.nameRule = nameRule.length > 0 ? nameRule : '';
    plan.isVolumeRow = rule.isVolume.trim().length > 0;
    return plan;
  }

  /** 详情字段并进展示状态（空值不覆盖旧值，避免一次失败的解析把已有信息擦掉） */
  /**
   * 身份字段（书名/作者）要不要用详情页的值覆盖。
   *
   * 上游 BookInfo.kt:71-79：
   * ```kotlin
   * if (value.isNotEmpty() && (mCanReName || book.name.isEmpty())) book.name = value
   * ```
   * 没声明 `canReName` 的书源，**只能填空白**，不能改已有书名/作者 ——
   * 否则每次刷新详情都可能把用户在书架里认的那本书改名。
   */
  static shouldApplyIdentity(canReName: boolean, current: string, incoming: string): boolean {
    if (incoming.length === 0) {
      return false;
    }
    return canReName || current.trim().length === 0;
  }

  applyDraft(draft: BookDetailDraft): void {
    if (BookInfoViewModel.shouldApplyIdentity(draft.canReName, this.name, draft.name)) {
      this.name = draft.name;
    }
    if (BookInfoViewModel.shouldApplyIdentity(draft.canReName, this.author, draft.author)) {
      this.author = draft.author;
    }
    if (draft.kind.length > 0) {
      this.kind = draft.kind;
    }
    if (draft.wordCount.length > 0) {
      this.wordCount = draft.wordCount;
    }
    // 书源详情给的封面才采用；占位灰图（nocover / 豆瓣默认图）不覆盖 ——
    // 否则刷新一次就把豆瓣兜底的真封面冲掉，退回站点默认图。
    if (draft.coverUrl.length > 0 && !BookInfoViewModel.isPlaceholderCover(draft.coverUrl)) {
      this.coverUrl = draft.coverUrl;
    }
    if (draft.latestChapterTitle.length > 0) {
      this.latestChapterTitle = draft.latestChapterTitle;
    }
    if (draft.intro.length > 0) {
      this.introText = draft.intro;
      this.introCanExpand = this.introText.length > INTRO_EXPAND_THRESHOLD;
    }
    const book: Book | null = this.book;
    if (book !== null) {
      if (BookInfoViewModel.shouldApplyIdentity(draft.canReName, book.name, draft.name)) {
        book.name = draft.name;
      }
      if (BookInfoViewModel.shouldApplyIdentity(draft.canReName, book.author, draft.author)) {
        book.author = draft.author;
      }
      if (draft.downloadUrls.length > 0) {
        book.downloadUrls = draft.downloadUrls.slice();
      }
      if (draft.coverUrl.length > 0 && !BookInfoViewModel.isPlaceholderCover(draft.coverUrl)) {
        book.coverUrl = draft.coverUrl;
      }
      if (draft.intro.length > 0) {
        book.intro = draft.intro;
        book.listIntro = draft.intro;
      }
      if (draft.tocUrl.length > 0) {
        book.tocUrl = draft.tocUrl;
      }
      if (draft.kind.length > 0) {
        book.kind = draft.kind;
      }
      if (draft.wordCount.length > 0) {
        book.wordCount = draft.wordCount;
      }
    }
  }

  /** 目录 → 总章数 / 最新章节 / 预览列表（唯一的目录落地出口） */
  applyChapters(list: BookChapter[]): void {
    this.chapters = list;
    this.totalChapterNum = list.length;
    const latest: string = BookRepository.lastChapterTitle(list);
    if (latest.length > 0) {
      this.latestChapterTitle = latest;
    }
    this.previewChapters = BookInfoViewModel.buildPreview(list, TOC_PREVIEW_COUNT);
    this.previewCount = this.previewChapters.length;
    this.hasMoreChapters = this.totalChapterNum > this.previewCount;
  }

  /**
   * 目录预览切窗：取**最后 N 章**（legado 详情页的「最新章节」口径），卷名行不计入。
   * 返回顺序仍是目录正序（从旧到新），页面直接正序画。
   */
  static buildPreview(list: BookChapter[], count: number): TocPreviewItem[] {
    const out: TocPreviewItem[] = [];
    if (count <= 0) {
      return out;
    }
    const picked: BookChapter[] = [];
    for (let i = list.length - 1; i >= 0 && picked.length < count; i--) {
      const chapter: BookChapter = list[i];
      if (chapter.isVolume) {
        continue;
      }
      picked.push(chapter);
    }
    for (let i = picked.length - 1; i >= 0; i--) {
      const chapter: BookChapter = picked[i];
      const item: TocPreviewItem = new TocPreviewItem();
      item.chapterIndex = chapter.index;
      item.displayIndex = chapter.index + 1;
      item.title = chapter.title;
      item.url = chapter.url;
      item.isVip = chapter.isVip;
      out.push(item);
    }
    return out;
  }

  /* ═══════════ 加入书架 ═══════════ */

  /**
   * 加入书架：
   *   ① 详情页字段 → SearchBook（SearchBook → Book 的转换交给 BookRepository.convertSearchBook，
   *      与搜索页共用同一套字段映射，避免两处口径漂移）
   *   ② 目录随书同事务落库（BookRepository.addSearchBook）
   * @returns 是否成功（失败原因写进 loadError）
   */
  /**
   * 切换书籍级开关（对照上游 BookInfoMenuAction）：
   *   canUpdate / disableReadRecord / isPrivate
   * 返回提示文案；失败返回空串。
   */
  async toggleBookFlag(kind: string): Promise<string> {
    const repo: BookRepository | null = this.bookRepo;
    const book: Book | null = this.book;
    if (repo === null || book === null) {
      return '';
    }
    let label: string = '';
    let on: boolean = false;
    if (kind === 'canUpdate') {
      book.canUpdate = !book.canUpdate;
      label = '允许更新';
      on = book.canUpdate;
    } else if (kind === 'disableReadRecord') {
      book.disableReadRecord = !book.disableReadRecord;
      label = '禁用阅读记录';
      on = book.disableReadRecord;
    } else if (kind === 'isPrivate') {
      book.isPrivate = !book.isPrivate;
      label = '私密书籍';
      on = book.isPrivate;
    } else {
      return '';
    }
    try {
      await repo.updateBook(book);
      return `${label}已${on ? '开启' : '关闭'}`;
    } catch (raw) {
      return '';
    }
  }

  /** 当前书籍开关状态（kind 同 toggleBookFlag） */
  flagOf(kind: string): boolean {
    const book: Book | null = this.book;
    if (book === null) {
      return false;
    }
    if (kind === 'canUpdate') {
      return book.canUpdate;
    }
    if (kind === 'disableReadRecord') {
      return book.disableReadRecord;
    }
    if (kind === 'isPrivate') {
      return book.isPrivate;
    }
    return false;
  }

  /** 从书架移出（上游 BookInfoSheet.ShelfDelete / delete_book） */
  async removeFromShelf(): Promise<boolean> {
    const repo: BookRepository | null = this.bookRepo;
    const book: Book | null = this.book;
    if (repo === null || book === null || !this.inBookshelf) {
      return false;
    }
    try {
      await repo.deleteBook(book);
      this.inBookshelf = false;
      return true;
    } catch (raw) {
      this.loadError = raw instanceof Error ? (raw as Error).message : `${raw}`;
      return false;
    }
  }

  /** 清空本书已缓存的章节（上游 clear_cache） */
  async clearBookCache(): Promise<number> {
    const chapterRepo: ChapterRepository | null = this.chapterRepo;
    if (chapterRepo === null || this.bookUrl.length === 0) {
      return 0;
    }
    try {
      const before: number = this.chapters.length;
      await chapterRepo.deleteChapterList(this.bookUrl);
      return before;
    } catch (raw) {
      return 0;
    }
  }

  /** 目录地址（上游 copy_toc_url） */
  tocUrlOf(): string {
    return this.bookTocUrl();
  }

  async addToShelf(groupId: number = 0): Promise<boolean> {
    if (this.inBookshelf) {
      return true;
    }
    // 书源事件回调（eventListener + callBackJs）：返回 true 表示脚本接管，跳过默认加书架
    if (SourceCallback.takeOver(SourceCallback.ADD_BOOK_SHELF, this.currentSource, this.book, null)) {
      this.inBookshelf = true;
      return true;
    }
    if (this.bookUrl.length === 0) {
      this.loadError = '书籍地址为空，无法加入书架';
      return false;
    }
    const repo: BookRepository | null = this.bookRepo;
    if (repo === null) {
      this.loadError = '数据库未就绪';
      return false;
    }
    // 同一详情地址、不同来源：bookUrl 是主键，直接 addSearchBook 会**覆盖**已有行，
    // 而 convertSearchBook 出来的新实体没有进度/分组 —— 阅读进度会凭空归零。
    // 这种情况改成「认领」：保留原实体，只把来源字段换成当前源。
    if (await this.adoptSameUrlShelfBook(repo)) {
      return true;
    }
    // 同作品不同源：先问用户「共存还是迁移」，两条路对进度/分组/缓存的影响完全不同
    if (!this.skipShelfConflictCheck && this.shelfConflict === null) {
      const hit: Book | null = await this.findShelfConflict(repo);
      if (hit !== null) {
        this.shelfConflict = this.buildShelfConflict(hit);
        return false;
      }
    }
    try {
      if (this.isLocal) {
        const localBook: Book = BookInfoViewModel.shelfBookOfState(this.book, this.bookUrl, this.name,
          this.author, this.kind, this.wordCount, this.coverUrl, this.introText,
          this.latestChapterTitle, '', this.origin, this.originName);
        await repo.addBook(localBook, this.chapters);
        this.book = localBook;
      } else {
        const searchBook: SearchBook = this.currentSearchBook();
        const saved: Book = await repo.addSearchBook(searchBook, this.chapters, groupId);
        this.book = saved;
        this.totalChapterNum = saved.totalChapterNum > 0 ? saved.totalChapterNum : this.chapters.length;
      }
      this.inBookshelf = true;
      this.noticeText = '已加入书架';
      return true;
    } catch (raw) {
      this.loadError = '加入书架失败：' + BookInfoViewModel.reasonOf(raw);
      return false;
    }
  }

  /**
   * 点「阅读」前的静默上架。
   *
   * 从搜索结果进详情页时书是「未上架候选」，`books` 表里没有这一行；
   * 而文字/漫画阅读页只按 bookUrl 读 `books` 表，直接跳过去必然报
   * 「书不存在：...」，用户被迫先点「加入书架」再点阅读，交互很差。
   *
   * 这里跳过同作品不同源的冲突弹窗（用户只是想读书，不是管理书架），
   * 静默落库后让阅读页能读到。已在书架的书直接返回 true。
   */
  async ensureShelfForReading(): Promise<boolean> {
    if (this.inBookshelf) {
      return true;
    }
    this.skipShelfConflictCheck = true;
    try {
      const ok: boolean = await this.addToShelf();
      if (!ok && this.loadError.length > 0) {
        console.warn('[BookInfoViewModel] 阅读前静默上架失败: ' + this.loadError);
      }
      return ok;
    } finally {
      this.skipShelfConflictCheck = false;
    }
  }

  /* ═══════════ 加入书架：同作品不同源的冲突（共存 / 迁移） ═══════════ */

  /**
   * 归一化比对键：去掉全部空白并转小写。
   * 与 SearchViewModel.mergeKeyOf 的口径一致（搜索阶段就是用这个口径把多个源并成一行的）。
   */
  static bookKey(value: string): string {
    const text: string = value === null || value === undefined ? '' : value;
    let out: string = '';
    for (let i = 0; i < text.length; i++) {
      const ch: string = text.charAt(i);
      if (ch === ' ' || ch === '\t' || ch === '\n' || ch === '\r' || ch === '\u3000') {
        continue;
      }
      out = out + ch.toLowerCase();
    }
    return out;
  }

  /**
   * 作者是否「同一人」。
   *
   * 任一一方作者为空时视为疑似（只按书名判定）：书源经常漏解析作者，
   * 这时把同名的书当成冲突让用户选，比默默生成第二本更安全。
   */
  static authorCompatible(incoming: string, existing: string): boolean {
    const a: string = BookInfoViewModel.bookKey(incoming);
    const b: string = BookInfoViewModel.bookKey(existing);
    if (a.length === 0 || b.length === 0) {
      return true;
    }
    return a === b || a.indexOf(b) >= 0 || b.indexOf(a) >= 0;
  }

  /**
   * 从同名候选里挑出「同一部作品的另一个副本」（纯函数，可单测）。
   *
   * 判定（对齐上游 FindBookshelfConflictUseCase）：
   *   ① 书名归一后相等；② 作者兼容；③ 地址不同（同地址就是同一行，不叫冲突）。
   * 多本命中时取最近读过的那本 —— 用户最可能想对它做迁移。
   */
  static pickShelfConflict(rows: Book[], incomingUrl: string, name: string,
    author: string): Book | null {
    const key: string = BookInfoViewModel.bookKey(name);
    if (key.length === 0) {
      return null;
    }
    let best: Book | null = null;
    for (const row of rows) {
      if (row.bookUrl === incomingUrl) {
        continue;
      }
      if (BookInfoViewModel.bookKey(row.name) !== key) {
        continue;
      }
      if (!BookInfoViewModel.authorCompatible(author, row.author)) {
        continue;
      }
      if (best === null || row.durChapterTime > best.durChapterTime) {
        best = row;
      }
    }
    return best;
  }

  /**
   * 同一详情地址、不同来源 → 认领，而不是插入。
   *
   * 场景：同一个站点被配成两个书源（`xxx（可搜索）` / `xxx（能获取详情）`），
   * 搜索结果里两本书的 bookUrl 相同。此时点「加入书架」若走 addSearchBook，
   * 主键冲突会把整行替换成 convertSearchBook 的新实体 —— 进度、分组、自定义封面全没了。
   * 这里改成保留原实体、只同步来源字段，并把目录地址清空让详情页按新源重新解析。
   *
   * @returns true = 已认领（调用方直接视为加书架成功）
   */
  private async adoptSameUrlShelfBook(repo: BookRepository): Promise<boolean> {
    if (this.bookUrl.length === 0) {
      return false;
    }
    let existing: Book | null = null;
    try {
      existing = await repo.getBook(this.bookUrl);
    } catch (raw) {
      return false;
    }
    if (existing === null) {
      return false;
    }
    existing.origin = this.origin.length > 0 ? this.origin : existing.origin;
    existing.originName = this.originName.length > 0 ? this.originName : existing.originName;
    // 旧源的目录/详情快照可能属于另一套规则，留着会继续按老规则解析
    existing.tocUrl = '';
    existing.infoHtml = '';
    existing.tocHtml = '';
    try {
      await repo.updateBook(existing);
    } catch (raw) {
      console.warn('[BookInfoViewModel] 同址认领失败: ' + BookInfoViewModel.reasonOf(raw));
      return false;
    }
    this.book = existing;
    this.applyBookEntity(existing);
    this.inBookshelf = true;
    this.noticeText = `这本书已在书架，来源已更新为「${this.sourceLabel()}」`;
    return true;
  }

  /** 查书架里是否已有同作品（读库失败一律当「没有冲突」，不能因此挡住上架） */  private async findShelfConflict(repo: BookRepository): Promise<Book | null> {
    if (this.isLocal || this.name.trim().length === 0) {
      return null;
    }
    try {
      const rows: Book[] = await repo.findByName([this.name]);
      return BookInfoViewModel.pickShelfConflict(rows, this.bookUrl, this.name, this.author);
    } catch (raw) {
      console.warn('[BookInfoViewModel] 书架同作品检测失败: ' + BookInfoViewModel.reasonOf(raw));
      return null;
    }
  }

  /** 已有书 → 面板展示数据 */
  private buildShelfConflict(hit: Book): ShelfConflict {
    const conflict: ShelfConflict = new ShelfConflict();
    conflict.existingUrl = hit.bookUrl;
    conflict.existingName = hit.name;
    conflict.existingSourceName = hit.originName.length > 0 ? hit.originName : hit.origin;
    conflict.existingChapterNum = hit.totalChapterNum;
    conflict.existingProgressText = BookInfoViewModel.progressTextOf(hit);
    conflict.existingGroupId = hit.group;
    conflict.incomingSourceName = this.originName.length > 0 ? this.originName : this.origin;
    conflict.incomingChapterNum = this.chapters.length;
    // 迁移要先删旧书再写新目录：目录空着直接迁 = 把进度清零，必须禁用
    conflict.canMigrate = this.chapters.length > 0;
    return conflict;
  }

  /** 已有书的进度文案（面板里让用户确认「要保住的是这一本」） */
  static progressTextOf(book: Book): string {
    if (book.durChapterIndex <= 0 && book.durChapterTitle.length === 0) {
      return '还没开始读';
    }
    const title: string = book.durChapterTitle.length > 0 ? book.durChapterTitle : '无章节名';
    return `第 ${book.durChapterIndex + 1} 章 · ${title}`;
  }

  /** 关掉冲突面板（用户点了关闭 / 遮罩） */
  dismissShelfConflict(): void {
    this.shelfConflict = null;
  }

  /* ── 冲突面板的展示取值（页面 @Builder 里避免反复判空） ── */
  conflictExistingName(): string {
    return this.shelfConflict === null ? '' : this.shelfConflict.existingName;
  }

  conflictExistingSource(): string {
    return this.shelfConflict === null ? '' : this.shelfConflict.existingSourceName;
  }

  conflictExistingProgress(): string {
    return this.shelfConflict === null ? '' : this.shelfConflict.existingProgressText;
  }

  conflictExistingChapterText(): string {
    const n: number = this.shelfConflict === null ? 0 : this.shelfConflict.existingChapterNum;
    return n > 0 ? `${n} 章` : '';
  }

  conflictIncomingSource(): string {
    return this.shelfConflict === null ? '' : this.shelfConflict.incomingSourceName;
  }

  conflictIncomingChapterText(): string {
    const n: number = this.shelfConflict === null ? 0 : this.shelfConflict.incomingChapterNum;
    return n > 0 ? `${n} 章` : '';
  }

  /** 迁移前必须有目录：没有就只允许共存（见 ShelfConflict.canMigrate） */
  conflictCanMigrate(): boolean {
    return this.shelfConflict !== null && this.shelfConflict.canMigrate;
  }

  /**
   * 共存：把当前这本作为**独立记录**加入书架，书架里已有的那本原封不动。
   * 分组沿用已有那本 —— 同一部作品被用户分到一起是合理预期。
   *
   * 与上游一致：共存**不搬运任何阅读记录**，两本各自计时。
   */
  async coexistWithShelf(): Promise<boolean> {
    const conflict: ShelfConflict | null = this.shelfConflict;
    if (conflict === null) {
      return false;
    }
    const groupId: number = conflict.existingGroupId;
    this.shelfConflict = null;
    this.skipShelfConflictCheck = true;
    try {
      return await this.addToShelf(groupId);
    } finally {
      this.skipShelfConflictCheck = false;
    }
  }

  /**
   * 迁移：用当前源替换书架里已有的那本（等价于换源）。
   *
   * 保留旧书的进度（按新目录重算）、分组、阅读配置、自定义封面等用户数据，
   * 并把阅读会话与已下载章节的缓存目录一起改挂到新地址。
   * 目录为空时拒绝迁移：replaceBook 会先删旧书，删完又没有新目录 = 进度直接丢失。
   */
  async migrateIntoShelf(): Promise<boolean> {
    const conflict: ShelfConflict | null = this.shelfConflict;
    if (conflict === null) {
      return false;
    }
    const repo: BookRepository | null = this.bookRepo;
    if (repo === null) {
      this.loadError = '数据库未就绪';
      return false;
    }
    if (this.chapters.length === 0) {
      this.loadError = '还没有解析到目录，无法迁移（可先刷新目录再试）';
      return false;
    }
    let existing: Book | null = null;
    try {
      existing = await repo.getBook(conflict.existingUrl);
    } catch (raw) {
      this.loadError = '读取书架数据失败：' + BookInfoViewModel.reasonOf(raw);
      return false;
    }
    if (existing === null) {
      // 已有那本在面板打开期间被删了：退化成普通上架
      this.shelfConflict = null;
      this.skipShelfConflictCheck = true;
      try {
        return await this.addToShelf();
      } finally {
        this.skipShelfConflictCheck = false;
      }
    }
    const oldBook: Book = existing;
    const oldUrl: string = oldBook.bookUrl;
    const nextBook: Book = BookInfoViewModel.shelfBookOfState(oldBook, this.bookUrl, this.name,
      this.author, this.kind, this.wordCount, this.coverUrl, this.introText,
      this.latestChapterTitle, '', this.origin, this.originName);
    // 旧目录地址属于旧源，必须清掉（shelfBookOfState 只在非空时覆盖）
    nextBook.tocUrl = '';
    nextBook.infoHtml = '';
    nextBook.tocHtml = '';
    nextBook.totalChapterNum = this.chapters.length;
    BookInfoViewModel.remapProgress(oldBook, nextBook, this.chapters, oldBook.totalChapterNum);
    BookInfoViewModel.resyncBookType(nextBook, this.currentSource);
    this.isLoadingInfo = true;
    try {
      await repo.replaceBook(oldBook, nextBook);
      const saved: Book = await repo.saveToc(nextBook, this.chapters, nextBook.bookUrl);
      this.book = saved;
      this.applyBookEntity(saved);
      this.applyChapters(this.chapters);
      this.inBookshelf = true;
      this.shelfConflict = null;
      this.cachedCoverPath = '';
      this.cachedCoverSource = '';
      this.loadedOnce = true;
      await this.migrateBookSideData(oldUrl, saved);
      this.noticeText = `已用「${this.originName}」替换书架里的旧来源`;
      return true;
    } catch (raw) {
      this.loadError = '迁移失败：' + BookInfoViewModel.reasonOf(raw);
      return false;
    } finally {
      this.isLoadingInfo = false;
    }
  }

  /** 当前来源的展示文案（详情页「书源」一行用；本地书没有书源） */
  sourceLabel(): string {
    if (this.originName.length > 0) {
      return this.originName;
    }
    if (this.isLocal) {
      return '本地图书';
    }
    return this.origin.length > 0 ? this.origin : '未知书源';
  }

  /**
   * 当前展示状态 → SearchBook（纯转换，可单测）。
   * 注意：SearchBook 是搜索快照实体，字段口径与书源搜索结果一致；
   * 这里的 type 里不能带「未上架」位，否则 convertSearchBook 之后书架会过滤掉它。
   */  currentSearchBook(): SearchBook {
    const searchBook: SearchBook = new SearchBook();
    searchBook.name = this.name;
    searchBook.author = this.author;
    searchBook.kind = this.kind;
    searchBook.wordCount = this.wordCount;
    searchBook.bookUrl = this.bookUrl;
    searchBook.origin = this.origin;
    searchBook.originName = this.originName;
    searchBook.coverUrl = this.coverUrl;
    searchBook.intro = this.introText;
    searchBook.latestChapterTitle = this.latestChapterTitle;
    searchBook.tocUrl = this.bookTocUrl();
    const sourceType: number = this.currentSource === null ? 0 : this.currentSource.bookSourceType;
    searchBook.type = BookInfoViewModel.shelfBookType(this.isLocal, sourceType);
    searchBook.time = Date.now();
    return searchBook;
  }

  /**
   * 上架用的 type 位（都不带 NOT_SHELF）。
   *
   * 旧实现硬编码 `isLocal ? 256 : 8`，**把书源类型整个丢掉** ——
   * 漫画书源（bookSourceType=2）的书因此被写成 TEXT(8)，打开章节时
   * 走文字阅读器，图片地址被当文本显示（用户实测现象）。
   *
   * 现在对齐上游 BookSource.getBookType()：按书源类型给位，
   * file 类型是 text|webFile（见 SearchViewModel.bookTypeOfSourceType）。
   *
   * @param sourceType 书源 bookSourceType（0 文本 / 1 音频 / 2 图片 / 3 文件 / 4 视频）
   */
  static shelfBookType(isLocal: boolean, sourceType: number = 0): number {
    if (isLocal) {
      return 256;
    }
    return bookTypeOfSourceType(sourceType);
  }

  /**
   * 直接由展示字段拼 Book（本地书上架用；网络书走 convertSearchBook）。
   * 与 BookRepository.convertSearchBook 的字段口径保持一致。
   */
  static shelfBookOfState(base: Book | null, bookUrl: string, name: string, author: string,
    kind: string, wordCount: string, coverUrl: string, intro: string, latestChapterTitle: string,
    tocUrl: string, origin: string, originName: string): Book {
    const book: Book = base === null ? new Book() : BookInfoViewModel.cloneBook(base);
    book.bookUrl = bookUrl;
    book.name = name;
    book.author = author;
    book.kind = kind;
    book.wordCount = wordCount;
    book.coverUrl = coverUrl;
    book.intro = intro;
    book.listIntro = intro;
    book.latestChapterTitle = latestChapterTitle;
    if (tocUrl.length > 0) {
      book.tocUrl = tocUrl;
    }
    if (origin.length > 0) {
      book.origin = origin;
    }
    if (originName.length > 0) {
      book.originName = originName;
    }
    book.type = book.type & ~BOOK_TYPE_NOT_SHELF;
    return book;
  }

  /**
   * 按当前书源重设「可从书源转换」的类型位。
   *
   * 上游 getBookInfoAwait 每次刷新详情都做
   * `book.removeAllBookType(); book.addType(bookSource.getBookType())`，
   * 所以旧书被写成 TEXT 之后，只要刷新详情/换源就会纠正回漫画。
   * 不做这一步的话，历史书架里 type 已经是 8 的漫画书永远变不回来。
   *
   * 本地书不动（它的类型由导入流程决定，PDF = IMAGE）。
   */
  static resyncBookType(book: Book, source: BookSource | null): void {
    if (source === null || book.isLocal()) {
      return;
    }
    BookInfoViewModel.resyncBookTypeBySourceType(book, source.bookSourceType);
  }

  /** 同上，但直接给书源类型数字（换源时手上只有候选，还没有 BookSource 实体） */
  static resyncBookTypeBySourceType(book: Book, sourceType: number): void {
    if (book.isLocal()) {
      return;
    }
    book.removeAllBookType();
    book.addType(bookTypeOfSourceType(sourceType));
  }

  /* ═══════════ 换源：搜索结果预填 ═══════════ */

  /**
   * 路由参数 → 预填候选（`[{"origin","originName","bookUrl","name","author"}]`）。
   * 解析失败一律当「没有预填」，不能因为一个坏参数把换源入口堵死。
   */
  static parsePreloadedSources(raw: string): SourceCandidate[] {
    const text: string = raw === null || raw === undefined ? '' : StringUtils.trim(raw);
    if (text.length === 0) {
      return [];
    }
    let rows: Record<string, ESObject>[] = [];
    try {
      rows = JSON.parse(text) as Record<string, ESObject>[];
    } catch (raw0) {
      console.warn('[BookInfoViewModel] 预填来源解析失败: ' + BookInfoViewModel.reasonOf(raw0));
      return [];
    }
    if (!Array.isArray(rows)) {
      return [];
    }
    const out: SourceCandidate[] = [];
    for (const row of rows) {
      if (row === null || row === undefined) {
        continue;
      }
      const candidate: SourceCandidate = new SourceCandidate();
      candidate.sourceUrl = BookInfoViewModel.textOf(row, 'origin');
      candidate.sourceName = BookInfoViewModel.textOf(row, 'originName');
      candidate.bookUrl = BookInfoViewModel.textOf(row, 'bookUrl');
      candidate.name = BookInfoViewModel.textOf(row, 'name');
      candidate.author = BookInfoViewModel.textOf(row, 'author');
      if (candidate.bookUrl.length === 0) {
        continue;
      }
      out.push(candidate);
    }
    return out;
  }

  /** 从 Record 里取字符串字段（缺字段/类型不对一律空串） */
  private static textOf(row: Record<string, ESObject>, key: string): string {
    const value: ESObject = row[key];
    if (value === null || value === undefined) {
      return '';
    }
    return typeof value === 'string' ? StringUtils.trim(value as string) : '';
  }

  /**
   * 把「搜索结果本次命中的其它来源」预填成换源候选。
   *
   * 背景：搜索结果里一本书常常有 3~5 个源（列表上显示「N 源」），但详情页只知道
   * 当前这一个源，点换源就得把全网再搜一遍。这里直接把这些已命中的源列出来，
   * 点一下就能切过去；想找更多再点「重新搜索」。
   *
   * @returns 预填后的候选总数
   */
  seedCandidates(items: SourceCandidate[]): number {
    if (items.length === 0) {
      return this.candidates.length;
    }
    const seen: Set<string> = new Set<string>();
    const unique: SourceCandidate[] = [];
    for (const item of items) {
      const url: string = StringUtils.trim(item.bookUrl);
      if (url.length === 0) {
        continue;
      }
      item.bookUrl = url;
      // 当前源不用列进「可换源」
      if (item.sourceUrl.length > 0 && item.sourceUrl === this.origin) {
        continue;
      }
      item.fromSearchResult = true;
      if (StringUtils.trim(item.name).length === 0) {
        item.name = this.name;
      }
      if (StringUtils.trim(item.author).length === 0) {
        item.author = this.author;
      }
      const key: string = BookInfoViewModel.candidateKey(item);
      if (seen.has(key)) {
        continue;
      }
      seen.add(key);
      unique.push(item);
    }
    if (unique.length === 0) {
      return this.candidates.length;
    }
    this.preloaded = unique;
    // 已有候选（重进页面 / 之前搜过）时合并而不是覆盖
    const merged: SourceCandidate[] = unique.slice();
    for (const old of this.candidates) {
      if (!seen.has(BookInfoViewModel.candidateKey(old))) {
        merged.push(old);
      }
    }
    this.applyCandidates(merged);
    return this.candidates.length;
  }

  /* ═══════════ 换源：候选搜索 ═══════════ */

  /**
   * 停止换源搜索（用户在弹层里点「停止」）。
   * 只置标志位：当前这个源会跑完，循环在下一个源开始前退出，已找到的候选保留。
   */
  cancelSearchSources(): void {
    if (this.isSearchingSources) {
      this.searchCancelled = true;
    }
  }

  /**
   * 换源搜索：逐个启用书源用 ruleSearch 按书名搜，解析出候选后统一评分排序。
   * @param name 搜索关键字（默认当前书名；换源也可按作者搜，传参覆盖）
   * @returns 候选条数
   */
  async searchChangeSources(keyword: string = ''): Promise<number> {
    if (this.isLocal) {
      this.noticeText = '本地书不需要换源';
      return 0;
    }
    const repo: BookSourceRepository | null = this.sourceRepo;
    if (repo === null) {
      this.noticeText = '书源库未就绪';
      return 0;
    }
    const key: string = StringUtils.trim(keyword.length > 0 ? keyword : this.name);
    if (key.length === 0) {
      this.noticeText = '书名为空，无法换源';
      return 0;
    }
    this.isSearchingSources = true;
    this.hasSearchedSources = true;
    this.searchCancelled = false;
    this.searchProgressText = '正在搜索…';
    this.searchedSourceCount = 0;
    this.totalSourceCount = 0;
    try {
      const all: BookSource[] = await repo.getEnabledSources();
      const sources: BookSource[] = BookInfoViewModel.searchableSources(all, this.origin, this.bookTypeMask());
      this.totalSourceCount = sources.length;
      // 搜索结果预填的候选先留在列表里：用户点「重新搜索」是补充，不是把已知的源清掉
      const collected: SourceCandidate[] = this.preloaded.slice();
      for (let i = 0; i < sources.length; i++) {
        if (this.searchCancelled) {
          // 用户点了「停止」：保留已经找到的候选，不再继续跑剩下的源
          this.searchProgressText = `已停止搜索（找到 ${this.candidates.length} 个可换源）`;
          break;
        }
        const source: BookSource = sources[i];
        this.searchProgressText = `正在搜索 ${source.bookSourceName}（${i + 1}/${sources.length}）`;
        let list: SourceCandidate[] = [];
        try {
          list = await this.searchOneSource(source, key);
        } catch (raw) {
          // 单个书源失败不影响整体：记警告继续
          console.warn(`[BookInfoViewModel] ${source.bookSourceName} 搜索失败: `
            + BookInfoViewModel.reasonOf(raw));
          list = [];
        }
        for (const candidate of list) {
          collected.push(candidate);
        }
        this.searchedSourceCount = i + 1;
        // 渐进式刷新：搜完一个源就重排一次，页面能边搜边看到结果
        this.applyCandidates(collected);
      }
      this.applyCandidates(collected);
      if (!this.searchCancelled) {
        this.searchProgressText = this.candidates.length > 0
          ? `找到 ${this.candidates.length} 个可换源` : '没有找到同名书籍';
      }
      return this.candidates.length;
    } catch (raw) {
      this.noticeText = '换源搜索失败：' + BookInfoViewModel.reasonOf(raw);
      return 0;
    } finally {
      this.isSearchingSources = false;
    }
  }

  /** 是否音频书（详情页据此决定「阅读」按钮进音频播放页还是文字阅读页） */
  isAudioBook(): boolean {
    return this.book !== null && (this.book.type & BOOK_TYPE_AUDIO) > 0;
  }

  /** 是否视频书 */
  isVideoBook(): boolean {
    return this.book !== null && (this.book.type & BOOK_TYPE_VIDEO) > 0;
  }

  /** 是否图片书（漫画） */
  isImageBook(): boolean {
    return this.book !== null && (this.book.type & BOOK_TYPE_IMAGE) > 0;
  }

  /**
   * 书的 type 位（给页面选阅读器路由用）。
   * 没上架/没有实体时返回 0 → 走文字阅读器。
   */
  bookTypeBits(): number {
    return this.book === null ? 0 : this.book.type;
  }

  /** 书的媒体类型位（音频/图片/视频书只能换同类源；文本源的类型是 0） */
  private bookTypeMask(): number {
    const type: number = this.book === null ? 0 : this.book.type;
    if ((type & BOOK_TYPE_AUDIO) > 0) {
      return BOOK_SOURCE_TYPE_AUDIO;
    }
    if ((type & BOOK_TYPE_IMAGE) > 0) {
      return BOOK_SOURCE_TYPE_IMAGE;
    }
    if ((type & BOOK_TYPE_VIDEO) > 0) {
      return BOOK_SOURCE_TYPE_VIDEO;
    }
    return BOOK_SOURCE_TYPE_TEXT;
  }

  /**
   * 可作为换源目标的书源（纯函数）：
   *   ① 启用、配了搜索地址与 ruleSearch.bookList（缺一不可搜）
   *   ② 不是当前书源（换源是把这本书换到别的源）
   *   ③ 类型同类（文本书不换到音频源；文本源的类型值是 0，所以这里必须按等值比）
   */
  static searchableSources(sources: BookSource[], currentOrigin: string, typeMask: number): BookSource[] {
    const out: BookSource[] = [];
    for (const source of sources) {
      if (!source.enabled) {
        continue;
      }
      if (source.bookSourceUrl === currentOrigin) {
        continue;
      }
      if (source.searchUrl.trim().length === 0) {
        continue;
      }
      if (source.ruleSearch.bookList.trim().length === 0) {
        continue;
      }
      if (source.bookSourceType !== typeMask) {
        continue;
      }
      out.push(source);
    }
    out.sort((a: BookSource, b: BookSource): number => {
      if (a.customOrder !== b.customOrder) {
        return a.customOrder - b.customOrder;
      }
      return StringUtils.compareByCodePoint(a.bookSourceUrl, b.bookSourceUrl);
    });
    return out;
  }

  /**
   * 在单个书源里搜一本同名书。
   * 对应上游 WebBook.searchBookAwait(source, name) + ChangeSourceSearchUseCase 的过滤：
   * 上游是 `fName == name && fAuthor.contains(author)` 的硬过滤；这里改成
   * 「全部解析出来 → 交给 scoreCandidate 打分 → 阈值淘汰」，更容易解释也更好调。
   */
  async searchOneSource(source: BookSource, key: string): Promise<SourceCandidate[]> {
    const rule: SearchRule = source.ruleSearch;
    const searchUrl: string = source.searchUrl.trim();
    if (searchUrl.length === 0 || rule.bookList.trim().length === 0) {
      return [];
    }
    const startedAt: number = Date.now();
    const resp: StrResponse = await this.fetcher.fetchText(searchUrl, source, key);
    const respondTimeMs: number = Date.now() - startedAt;
    if (!resp.ok) {
      throw new Error(BookInfoViewModel.httpFailText('搜索页', resp));
    }
    const pageUrl: string = resp.finalUrl.length > 0 ? resp.finalUrl : searchUrl;
    const analyzer: AnalyzeRule = BookInfoViewModel.buildAnalyzer(resp.body, pageUrl, source,
      this.name, this.author, this.bookUrl);
    // 上游 BookList：bookList 以 '-' 开头表示结果倒序，'+' 仅剥控制符
    const rawListRule: string = rule.bookList.trim();
    const reverseList: boolean = rawListRule.startsWith('-');
    const listRule: string = (reverseList || rawListRule.startsWith('+'))
      ? rawListRule.substring(1).trim() : rawListRule;
    const elements: ESObject[] = analyzer.getElements(listRule);
    if (reverseList) {
      elements.reverse();
    }
    const out: SourceCandidate[] = [];
    for (let i = 0; i < elements.length; i++) {
      const element: ESObject = elements[i];
      const candidate: SourceCandidate | null = await BookInfoViewModel.parseSearchItem(analyzer, rule,
        element, source, respondTimeMs);
      if (candidate === null) {
        continue;
      }
      out.push(candidate);
    }
    return out;
  }

  /** 搜索结果里的一项 → 候选（纯函数；名字或地址缺失时返回 null） */
  static async parseSearchItem(analyzer: AnalyzeRule, rule: SearchRule, element: ESObject,
    source: BookSource, respondTimeMs: number): Promise<SourceCandidate | null> {
    const name: string = BookInfoViewModel.formatBookName(
      BookInfoViewModel.cleanText(await analyzer.getStringAsync(rule.name, element)));
    const rawUrl: string = (await analyzer.getStringAsync(rule.bookUrl, element)).trim();
    if (name.length === 0 || rawUrl.length === 0) {
      return null;
    }
    // 链式 bookList 规则（`class.list@tag.div`）可能把容器本身也算进来：
    // 容器行的取值是整段文本拼接（含换行），据此剔除，避免产生一条假候选。
    if (name.indexOf('\n') >= 0 || rawUrl.indexOf('\n') >= 0) {
      return null;
    }
    const candidate: SourceCandidate = new SourceCandidate();
    candidate.sourceUrl = source.bookSourceUrl;
    candidate.sourceName = source.bookSourceName;
    candidate.originOrder = source.customOrder;
    candidate.name = name;
    candidate.author = BookInfoViewModel.formatBookAuthor(
      BookInfoViewModel.cleanText(await analyzer.getStringAsync(rule.author, element)));
    candidate.kind = BookInfoViewModel.cleanText(await analyzer.getStringAsync(rule.kind, element));
    candidate.wordCount = BookInfoViewModel.cleanText(await analyzer.getStringAsync(rule.wordCount, element));
    candidate.intro = BookInfoViewModel.plainText(await analyzer.getStringAsync(rule.intro, element));
    candidate.latestChapterTitle =
      BookInfoViewModel.cleanText(await analyzer.getStringAsync(rule.lastChapter, element));
    candidate.bookUrl = analyzer.getAbsoluteUrl(rawUrl);
    const cover: string = (await analyzer.getStringAsync(rule.coverUrl, element)).trim();
    candidate.coverUrl = cover.length > 0 ? analyzer.getAbsoluteUrl(cover) : '';
    candidate.respondTimeMs = respondTimeMs;
    return candidate;
  }

  /**
   * 候选评分（纯函数，**这是换源的核心算法**）。
   *
   * 三段加权，总分 0..100：
   *   ① 书名（0..60）：归一后相同 60；互相包含 48；编辑距离相似度分档 42/32/20/10；
   *      低于 0.35 记 0（名字都不像，基本不是同一本书）
   *   ② 作者（0..25）：相同 25；互相包含 18；相似 ≥0.6 给 10；
   *      候选没作者 → 中性 8（不奖励不淘汰）；有作者但完全不像 → 0
   *   ③ 章节数（0..15）：按 min/max 的比例给分（总章数未知时给中性 8）
   *
   * 阈值：总分 ≥ MATCH_ACCEPT_SCORE 且书名分 ≥ MATCH_ACCEPT_NAME_SCORE 才算候选
   *       （避免「作者撞对但书是另一本」混进来）。
   */
  static scoreCandidate(name: string, author: string, candidate: SourceCandidate,
    bookTotalChapterNum: number): CandidateScore {
    const bookName: string = BookInfoViewModel.normalizeName(name);
    const candName: string = BookInfoViewModel.normalizeName(candidate.name);
    const bookAuthor: string = BookInfoViewModel.normalizeAuthor(author);
    const candAuthor: string = BookInfoViewModel.normalizeAuthor(candidate.author);
    const nameScore: number = BookInfoViewModel.nameScoreOf(bookName, candName, candidate);
    const authorScore: number = BookInfoViewModel.authorScoreOf(bookAuthor, candAuthor, candidate);
    const chapterScore: number = BookInfoViewModel.chapterScoreOf(candidate.chapterCount, bookTotalChapterNum);
    return new CandidateScore(nameScore, authorScore, chapterScore);
  }

  /** 书名分（同时把 isSameName / isNameContained 写到候选上，供 UI 展示） */
  private static nameScoreOf(bookName: string, candName: string, candidate: SourceCandidate): number {
    if (bookName.length === 0 || candName.length === 0) {
      return 0;
    }
    if (bookName === candName) {
      candidate.isSameName = true;
      return MATCH_NAME_WEIGHT;
    }
    if (candName.indexOf(bookName) >= 0 || bookName.indexOf(candName) >= 0) {
      candidate.isNameContained = true;
      return 48;
    }
    const similarity: number = StringUtils.similarity(bookName, candName);
    if (similarity >= 0.8) {
      return 42;
    }
    if (similarity >= 0.65) {
      return 32;
    }
    if (similarity >= 0.5) {
      return 20;
    }
    if (similarity >= 0.35) {
      return 10;
    }
    return 0;
  }

  /** 作者分 */
  private static authorScoreOf(bookAuthor: string, candAuthor: string, candidate: SourceCandidate): number {
    if (candAuthor.length === 0) {
      return MATCH_UNKNOWN_AUTHOR_SCORE;
    }
    if (bookAuthor.length === 0) {
      return MATCH_UNKNOWN_AUTHOR_SCORE;
    }
    if (bookAuthor === candAuthor) {
      candidate.isSameAuthor = true;
      return MATCH_AUTHOR_WEIGHT;
    }
    if (candAuthor.indexOf(bookAuthor) >= 0 || bookAuthor.indexOf(candAuthor) >= 0) {
      candidate.isSameAuthor = true;
      return 18;
    }
    if (StringUtils.similarity(bookAuthor, candAuthor) >= 0.6) {
      return 10;
    }
    return 0;
  }

  /** 章节数分：min/max 比例，未知给中性分 */
  private static chapterScoreOf(candidateChapterCount: number, bookTotalChapterNum: number): number {
    if (candidateChapterCount <= 0) {
      return 0;
    }
    if (bookTotalChapterNum <= 0) {
      return MATCH_UNKNOWN_CHAPTER_SCORE;
    }
    const max: number = Math.max(candidateChapterCount, bookTotalChapterNum);
    const min: number = Math.min(candidateChapterCount, bookTotalChapterNum);
    if (max <= 0) {
      return MATCH_UNKNOWN_CHAPTER_SCORE;
    }
    const score: number = Math.round(MATCH_CHAPTER_WEIGHT * (min / max));
    return score < 3 ? 3 : score;
  }

  /**
   * 候选打分 + 过滤 + 排序 + 去重，然后整体替换 this.candidates。
   * 排序口径（对齐上游 filterResults 的思路，分档可解释）：
   *   总分 ↓ → 章节数 ↓ → 耗时 ↑ → 源顺序 ↑ → 书源名（码点序）↑
   */
  applyCandidates(raw: SourceCandidate[]): void {
    this.candidates = BookInfoViewModel.rankCandidates(raw, this.name, this.author, this.totalChapterNum);
    this.candidateCount = this.candidates.length;
    this.hasCandidates = this.candidates.length > 0;
  }

  /** 打分 + 过滤 + 去重 + 排序（纯函数，可单测） */
  static rankCandidates(raw: SourceCandidate[], name: string, author: string,
    bookTotalChapterNum: number): SourceCandidate[] {
    const accepted: SourceCandidate[] = [];
    for (const candidate of raw) {
      const score: CandidateScore = BookInfoViewModel.scoreCandidate(name, author, candidate,
        bookTotalChapterNum);
      candidate.nameScore = score.nameScore;
      candidate.authorScore = score.authorScore;
      candidate.chapterScore = score.chapterScore;
      candidate.score = score.total;
      // 搜索结果预填的源在搜索阶段已按同名同作者验过，不再过阈值（否则会被
      // 「没有章节数」「标题带（精校版）」这类打分缺口误杀）
      if (!candidate.fromSearchResult) {
        if (score.total < MATCH_ACCEPT_SCORE || score.nameScore < MATCH_ACCEPT_NAME_SCORE) {
          continue;
        }
      }
      accepted.push(candidate);
    }
    // 去重：同一 bookUrl 只留最高分（同一个源可能重复给出同一本）
    const byUrl: Map<string, SourceCandidate> = new Map<string, SourceCandidate>();
    const keys: string[] = [];
    for (const candidate of accepted) {
      const key: string = BookInfoViewModel.candidateKey(candidate);
      const existing: SourceCandidate | undefined = byUrl.get(key);
      if (existing === undefined) {
        byUrl.set(key, candidate);
        keys.push(key);
      } else if (candidate.score > existing.score) {
        byUrl.set(key, candidate);
      }
    }
    const deduped: SourceCandidate[] = [];
    for (const key of keys) {
      const kept: SourceCandidate | undefined = byUrl.get(key);
      if (kept !== undefined) {
        deduped.push(kept);
      }
    }
    deduped.sort((a: SourceCandidate, b: SourceCandidate): number => {
      // 搜索结果已经命中的源排最前：它们是「确定能读这本」的，用户进换源弹窗
      // 第一眼就该看到，而不是被一个还没补目录的候选压下去。
      if (a.fromSearchResult !== b.fromSearchResult) {
        return a.fromSearchResult ? -1 : 1;
      }
      if (a.score !== b.score) {
        return b.score - a.score;
      }
      if (a.chapterCount !== b.chapterCount) {
        return b.chapterCount - a.chapterCount;
      }
      const bucketA: number = BookInfoViewModel.respondBucket(a.respondTimeMs);
      const bucketB: number = BookInfoViewModel.respondBucket(b.respondTimeMs);
      if (bucketA !== bucketB) {
        return bucketA - bucketB;
      }
      if (a.originOrder !== b.originOrder) {
        return a.originOrder - b.originOrder;
      }
      return StringUtils.compareByCodePoint(a.sourceName, b.sourceName);
    });
    return deduped;
  }

  /**
   * 耗时 → 排序桶。没测到耗时（≤0）排最后。
   * 见 RANK_TIME_BUCKET_MS 的注释：毫秒级噪声不该影响排名。
   */
  static respondBucket(respondTimeMs: number): number {
    if (respondTimeMs <= 0) {
      return Number.MAX_SAFE_INTEGER;
    }
    return Math.floor(respondTimeMs / RANK_TIME_BUCKET_MS);
  }

  /** 候选去重键：地址优先，缺地址时退化成「源+书名+作者」 */
  static candidateKey(candidate: SourceCandidate): string {
    const url: string = candidate.bookUrl.trim();
    if (url.length > 0) {
      return url;
    }
    return `${candidate.sourceUrl}|${candidate.name}|${candidate.author}`;
  }

  /**
   * 给前 N 个候选补「目录条数 / 封面 / 简介」（换源列表要展示这些）。
   * 顺序拉，失败只跳过该候选（不清空已补到的信息）。
   * @returns 实际补到的条数
   */
  async enrichCandidates(limit: number = CANDIDATE_ENRICH_LIMIT): Promise<number> {
    const repo: BookSourceRepository | null = this.sourceRepo;
    if (repo === null || this.candidates.length === 0) {
      return 0;
    }
    const capped: number = Math.min(limit, this.candidates.length);
    let filled: number = 0;
    const snapshot: SourceCandidate[] = this.candidates.slice();
    for (let i = 0; i < capped; i++) {
      const candidate: SourceCandidate = snapshot[i];
      if (candidate.chapterCount > 0) {
        continue;
      }
      try {
        const source: BookSource | null = await repo.getSource(candidate.sourceUrl);
        if (source === null) {
          continue;
        }
        const draft: BookDetailDraft = await this.fetchInfo(source, candidate.bookUrl,
          candidate.name, candidate.author);
        if (candidate.coverUrl.length === 0 && draft.coverUrl.length > 0) {
          candidate.coverUrl = draft.coverUrl;
        }
        if (candidate.intro.length === 0 && draft.intro.length > 0) {
          candidate.intro = BookInfoViewModel.truncate(draft.intro, 200);
        }
        if (draft.kind.length > 0 && candidate.kind.length === 0) {
          candidate.kind = draft.kind;
        }
        const list: BookChapter[] = await this.fetchToc(source, draft.tocUrl, candidate.bookUrl);
        candidate.chapterCount = list.length;
        const latest: string = BookRepository.lastChapterTitle(list);
        if (latest.length > 0) {
          candidate.latestChapterTitle = latest;
        }
        filled++;
      } catch (raw) {
        console.warn('[BookInfoViewModel] 候选补详情失败: ' + BookInfoViewModel.reasonOf(raw));
      }
    }
    // 章节数变了 → 分数要重算 → 整体重排
    this.applyCandidates(this.candidates);
    return filled;
  }

  /* ═══════════ 换源：应用 ═══════════ */

  /**
   * 应用某个候选（换源）。
   *   · 已在书架：删旧书插新书（replaceBook），再把新目录写进去（saveToc）
   *   · 不在书架：只改内存里的身份，不进库
   * 阅读进度/分组/自定义封面等用户数据从旧书原样带到新书（上游 ChangeBookSourceUseCase 也这么做）。
   */
  async applySourceCandidate(index: number): Promise<boolean> {
    if (index < 0 || index >= this.candidates.length) {
      return false;
    }
    const candidate: SourceCandidate = this.candidates[index];
    const oldBook: Book | null = this.book;
    const oldBookUrl: string = oldBook === null ? this.bookUrl : oldBook.bookUrl;
    const nextBook: Book = BookInfoViewModel.bookFromCandidate(oldBook, candidate);
    // 先把身份切过去（页面立刻能看到新源的书名/地址），失败再回滚字段
    this.origin = candidate.sourceUrl;
    this.originName = candidate.sourceName;
    this.bookUrl = candidate.bookUrl;
    this.name = candidate.name;
    this.author = candidate.author.length > 0 ? candidate.author : this.author;
    if (candidate.coverUrl.length > 0) {
      this.coverUrl = candidate.coverUrl;
    }
    if (candidate.intro.length > 0) {
      this.introText = candidate.intro;
      this.introCanExpand = this.introText.length > INTRO_EXPAND_THRESHOLD;
    }
    this.book = nextBook;
    this.currentSource = null;
    const repo: BookRepository | null = this.bookRepo;
    if (repo === null || !this.inBookshelf) {
      // 没上架：只改内存，随后照常用新源重新拉详情
      this.cachedCoverPath = '';
      this.cachedCoverSource = '';
      this.noticeText = `已切换到 ${candidate.sourceName}`;
      await this.loadDetail(true);
      return true;
    }
    this.isLoadingInfo = true;
    try {
      const sourceRepo: BookSourceRepository = this.requireSourceRepo();
      const source: BookSource | null = await sourceRepo.getSource(candidate.sourceUrl);
      if (source === null) {
        throw new Error(`书源不存在：${candidate.sourceUrl}`);
      }
      this.currentSource = source;
      const draft: BookDetailDraft = await this.fetchInfo(source, candidate.bookUrl,
        candidate.name, candidate.author);
      this.applyDraft(draft);
      const list: BookChapter[] = await this.fetchToc(source, draft.tocUrl, candidate.bookUrl);
      if (oldBook === null) {
        throw new Error('换源失败：当前书实体丢失');
      }
      // ① 阅读进度按新目录重算：新源的章节序号和旧源没有任何对应关系，
      //    原样搬过去会让「读到第 800 章」落到另一本书的段落上。
      const oldTotal: number = oldBook.totalChapterNum > 0
        ? oldBook.totalChapterNum : this.chapters.length;
      BookInfoViewModel.remapProgress(oldBook, nextBook, list, oldTotal);
      // ② 换源后类型必须跟**新源**走：旧源是文字、新源是漫画时，
      // 不重设就会继续用文字阅读器把图片地址当文本显示。
      BookInfoViewModel.resyncBookType(nextBook, source);
      // ③ 换行（旧 bookUrl 的孤儿章节由 replaceBook 清掉）
      await repo.replaceBook(oldBook, nextBook);
      // ④ 新目录落库
      const saved: Book = await repo.saveToc(nextBook, list, nextBook.bookUrl);
      this.book = saved;
      this.applyChapters(list);
      this.applyBookEntity(saved);
      this.cachedCoverPath = '';
      this.cachedCoverSource = '';
      this.loadedOnce = true;
      // ⑤ 侧数据跟着换身份：已下载章节的缓存目录 + 阅读会话（时长统计）
      await this.migrateBookSideData(oldBookUrl, saved);
      this.noticeText = `已换源到 ${candidate.sourceName}`;
      return true;
    } catch (raw) {
      // 回滚到旧身份，避免页面停在一个不存在的书上
      if (oldBook !== null) {
        this.applyBookEntity(oldBook);
        this.currentSource = null;
        await this.loadDetail(false);
      }
      this.loadError = '换源失败：' + BookInfoViewModel.reasonOf(raw);
      console.warn(`[BookInfoViewModel] 换源失败(${oldBookUrl} → ${candidate.bookUrl}): `
        + BookInfoViewModel.reasonOf(raw));
      return false;
    } finally {
      this.isLoadingInfo = false;
    }
  }

  /**
   * 换源后把阅读进度映射到新目录（纯函数，可单测）。
   *
   * 上游 ChangeBookSourceUseCase → Book.migrateInto → BookHelp.getDurChapter 同义：
   * 按「章节名相似度 + 章节号」认同一章，认不出就按新旧目录比例落点，且永不越界。
   * durChapterPos（页内位置）原样保留 —— 同一章的正文长度通常接近，比归零体验好。
   */
  static remapProgress(oldBook: Book, newBook: Book, chapters: BookChapter[],
    oldChapterCount: number): void {
    const titles: string[] = [];
    for (const chapter of chapters) {
      titles.push(chapter.title);
    }
    const matched: number = ChapterMatch.matchIndex(oldBook.durChapterIndex,
      oldBook.durChapterTitle, titles, oldChapterCount);
    newBook.durChapterIndex = matched;
    newBook.durChapterPos = oldBook.durChapterPos;
    newBook.durChapterTime = oldBook.durChapterTime;
    if (titles.length > 0) {
      const safe: number = matched < 0 ? 0 : (matched > titles.length - 1 ? titles.length - 1 : matched);
      newBook.durChapterTitle = titles[safe];
    } else {
      newBook.durChapterTitle = oldBook.durChapterTitle;
    }
  }

  /**
   * 换源成功后搬「跟着 bookUrl 走」的侧数据：
   *   ① 已下载章节的缓存目录（ChapterCache 按 bookUrl 哈希命名，不改名就全部失联）
   *   ② 阅读会话（旧副本从书架消失后，时长必须记到新副本头上）
   *
   * 两步都吞异常：换源本身已经成功，侧数据迁移失败只能降级（用户重新下载/时长从零开始），
   * 不能因此把页面回滚成旧书。
   */
  private async migrateBookSideData(oldBookUrl: string, newBook: Book): Promise<void> {
    if (oldBookUrl.length === 0 || oldBookUrl === newBook.bookUrl) {
      return;
    }
    try {
      const moved: boolean = await ChapterCache.migrateBook(oldBookUrl, newBook.bookUrl, newBook.name);
      if (moved) {
        console.info(`[BookInfoViewModel] 章节缓存已随换源迁移：${oldBookUrl} → ${newBook.bookUrl}`);
      }
    } catch (raw) {
      console.warn('[BookInfoViewModel] 章节缓存迁移失败: ' + BookInfoViewModel.reasonOf(raw));
    }
    const migrator: ReadSessionMigrator | null = this.sessionMigrator;
    if (migrator === null) {
      return;
    }
    try {
      await migrator(oldBookUrl, newBook.bookUrl, newBook.name, newBook.author);
    } catch (raw) {
      console.warn('[BookInfoViewModel] 阅读会话改挂失败: ' + BookInfoViewModel.reasonOf(raw));
    }
  }

  /**
   * 候选 → 新书实体（纯函数，可单测）。
   * 保留旧书的用户数据（分组/进度/自定义封面/阅读配置…），只换「来源 + 身份 + 源侧字段」。
   * **不修改入参 base**：换源失败要能回滚到旧实体，所以这里必须先深拷一份。
   */
  static bookFromCandidate(base: Book | null, candidate: SourceCandidate): Book {
    const book: Book = base === null ? new Book() : BookInfoViewModel.cloneBook(base);
    book.bookUrl = candidate.bookUrl;
    book.origin = candidate.sourceUrl;
    book.originName = candidate.sourceName;
    book.name = candidate.name;
    if (candidate.author.length > 0) {
      book.author = candidate.author;
    }
    if (candidate.kind.length > 0) {
      book.kind = candidate.kind;
    }
    if (candidate.wordCount.length > 0) {
      book.wordCount = candidate.wordCount;
    }
    if (candidate.coverUrl.length > 0) {
      book.coverUrl = candidate.coverUrl;
    }
    if (candidate.intro.length > 0) {
      book.intro = candidate.intro;
      book.listIntro = candidate.intro;
    }
    if (candidate.latestChapterTitle.length > 0) {
      book.latestChapterTitle = candidate.latestChapterTitle;
    }
    if (candidate.chapterCount > 0) {
      book.totalChapterNum = candidate.chapterCount;
    }
    // 目录地址要随源重新解析：旧 tocUrl 指向旧源，必须清掉
    book.tocUrl = '';
    book.infoHtml = '';
    book.tocHtml = '';
    book.type = book.type & ~BOOK_TYPE_NOT_SHELF;
    return book;
  }

  /**
   * 书实体深拷（字段逐项显式搬运）。
   * 换源要在「旧实体不被污染」的前提下造新书 —— ArkTS 禁止 Object.assign 拼类型，
   * 所以这里把 core/Book.ets 的字段全列一遍；漏字段会在 Node 断言里被抓到
   * （test/bookinfo_viewmodel_test.js 的 J 段逐个比对用户数据是否保留）。
   */
  static cloneBook(base: Book): Book {
    const book: Book = new Book();
    // BaseBook
    book.name = base.name;
    book.author = base.author;
    book.bookUrl = base.bookUrl;
    book.kind = base.kind;
    book.wordCount = base.wordCount;
    book.infoHtml = base.infoHtml;
    book.tocHtml = base.tocHtml;
    // RuleVariableEntity
    book.variable = base.variable;
    // Book
    book.tocUrl = base.tocUrl;
    book.origin = base.origin;
    book.originName = base.originName;
    book.customTag = base.customTag;
    book.seriesId = base.seriesId;
    book.seriesOrder = base.seriesOrder;
    book.coverUrl = base.coverUrl;
    book.customCoverUrl = base.customCoverUrl;
    book.intro = base.intro;
    book.customIntro = base.customIntro;
    book.remark = base.remark;
    book.charset = base.charset;
    book.type = base.type;
    book.group = base.group;
    book.isPrivate = base.isPrivate;
    book.latestChapterTitle = base.latestChapterTitle;
    book.latestChapterTime = base.latestChapterTime;
    book.lastCheckTime = base.lastCheckTime;
    book.lastCheckCount = base.lastCheckCount;
    book.totalChapterNum = base.totalChapterNum;
    book.durChapterTitle = base.durChapterTitle;
    book.durChapterIndex = base.durChapterIndex;
    book.durChapterPos = base.durChapterPos;
    book.durChapterTime = base.durChapterTime;
    book.canUpdate = base.canUpdate;
    book.disableReadRecord = base.disableReadRecord;
    book.order = base.order;
    book.originOrder = base.originOrder;
    book.readConfig = base.readConfig;
    book.syncTime = base.syncTime;
    book.listIntro = base.listIntro;
    book.downloadUrls = base.downloadUrls.slice();
    return book;
  }

  /* ═══════════ 封面下载（异步 + 沙箱缓存） ═══════════ */

  /**
   * 下载封面到沙箱缓存（已缓存且地址没变则直接命中）。
   * 失败不抛：返回空串，页面用封面地址直连兜底。
   * @returns 本地文件路径（失败/无封面时为空串）
   */
  async downloadCover(force: boolean = false): Promise<string> {
    const url: string = this.coverUrl.trim();
    if (url.length === 0) {
      return '';
    }
    // 已经是本地副本（应用网络封面后落库存的是 file:// 路径）：直接用，不再走网络
    if (url.indexOf('http://') !== 0 && url.indexOf('https://') !== 0) {
      const localPath: string = url.indexOf('file://') === 0 ? url.substring(7) : url;
      try {
        return (await FileUtils.exist(localPath)) ? localPath : '';
      } catch (raw) {
        return '';
      }
    }
    // 「缓存远程封面」开关关闭：不落盘，返回空串让调用方直接用远程 URL
    if (!SettingsBridge.bool(KEY_COVER_CACHE_REMOTE, true)) {
      return '';
    }
    if (!force && this.cachedCoverPath.length > 0 && this.cachedCoverSource === url) {
      return this.cachedCoverPath;
    }
    if (!FileUtils.isInited()) {
      // 页面还没初始化沙箱目录：跳过缓存，不报错（直连远程封面）
      return '';
    }
    const path: string = BookInfoViewModel.coverCachePath(this.bookUrl, url);
    try {
      if (!force) {
        const exists: boolean = await FileUtils.exist(path);
        if (exists) {
          this.cachedCoverPath = path;
          this.cachedCoverSource = url;
          return path;
        }
      }
      let bytes: Uint8Array = await this.fetchBytes(url);
      if (bytes.length === 0) {
        return '';
      }
      // 封面二次解密（上游 coverDecodeJs / ImageUtils.decode）。
      // 解密失败返回 null → 退回原始字节，不能让一张封面把整页拖垮。
      const decoded: Uint8Array | null = ImageDecode.evalDecode(this.currentSource, true, url,
        bytes, BookInfoViewModel.bookJsonForJs(this.book));
      if (decoded !== null) {
        bytes = decoded;
      }
      const written: boolean = await FileUtils.writeBytes(path, bytes);
      if (!written) {
        return '';
      }
      this.cachedCoverPath = path;
      this.cachedCoverSource = url;
      return path;
    } catch (raw) {
      console.warn('[BookInfoViewModel] 封面缓存失败: ' + BookInfoViewModel.reasonOf(raw));
      return '';
    }
  }

  /**
   * `@webJs` 预取（解析前跑 WebView，解析时查表）。
   *
   * 失败/没有 renderer 时静默跳过 —— 后续同步解析会退回老行为（DOM-free 脚本仍可跑）。
   */
  private static async prefetchWebJs(analyzer: AnalyzeRule, source: BookSource,
    ruleTexts: string[], pageUrl: string): Promise<void> {
    if (!WebJsPrefetch.has(ruleTexts)) {
      return;
    }
    try {
      const results: Map<string, string> =
        await WebJsPrefetch.prepare(ruleTexts, pageUrl, source.getHeaderMap(DEFAULT_USER_AGENT));
      if (results.size > 0) {
        analyzer.setWebJsResults(results);
      }
    } catch (raw) {
      console.warn('[BookInfoViewModel] @webJs 预取失败: ' + BookInfoViewModel.reasonOf(raw));
    }
  }

  /** 详情页这一轮可能用到的全部规则原文（`@webJs` 预取的输入） */
  static bookInfoRuleTexts(rule: BookInfoRule): string[] {
    return [rule.init, rule.name, rule.author, rule.kind, rule.wordCount, rule.intro,
      rule.coverUrl, rule.lastChapter, rule.tocUrl, rule.canReName, rule.downloadUrls];
  }

  /** 目录页这一轮可能用到的全部规则原文 */
  static tocRuleTexts(rule: TocRule): string[] {
    return [rule.chapterList, rule.chapterName, rule.chapterUrl, rule.isVolume, rule.isVip,
      rule.isPay, rule.nextTocUrl, rule.formatJs];
  }

  /** 给图片解密脚本的 `book` 绑定（只给脚本真会用到的那几个字段） */
  static bookJsonForJs(book: Book | null): string {
    if (book === null) {
      return '';
    }
    return JSON.stringify({
      'name': book.name,
      'author': book.author,
      'bookUrl': book.bookUrl,
      'origin': book.origin,
      'originName': book.originName,
    });
  }

  /** 封面缓存路径（纯函数）：covers/<书名哈希>_<封面地址哈希>.<后缀> */
  static coverCachePath(bookUrl: string, coverUrl: string): string {
    const dir: string = FileUtils.cacheDir();
    const name: string = md5Hex(`${bookUrl}|${coverUrl}`);
    const ext: string = BookInfoViewModel.coverSuffix(coverUrl);
    return `${dir}/${COVER_CACHE_DIR}/${name}${ext}`;
  }

  /** 封面后缀：取地址里的扩展名，认不出来按 .jpg（书源封面九成是 jpg） */
  static coverSuffix(coverUrl: string): string {
    const suffix: string = FileUtils.getSuffix(coverUrl, 'jpg').toLowerCase();
    if (suffix === 'jpeg' || suffix === 'jpg' || suffix === 'png' || suffix === 'webp'
      || suffix === 'gif' || suffix === 'bmp') {
      return '.' + suffix;
    }
    return '.jpg';
  }

  /**
   * 取原始字节（HttpClient 只给文本，封面必须走 ARRAY_BUFFER 通道）。
   * 「封面清晰度」档位通过 Accept 头表达偏好：high 允许 avif/webp 高清格式，
   * medium 限 webp/jpeg，low 只要 jpeg —— CDN/书源支持时返回不同质量，
   * 不支持时退化为同一张图（这是书源侧限制，不是本开关无效）。
   */
  private async fetchBytes(url: string): Promise<Uint8Array> {
    const request: http.HttpRequest = http.createHttp();
    try {
      const quality: string = SettingsBridge.text(KEY_COVER_QUALITY, 'medium').toLowerCase();
      let accept: string = 'image/webp,image/jpeg,image/*;q=0.8';
      if (quality === 'high') {
        accept = 'image/avif,image/webp,image/*,*/*;q=0.8';
      } else if (quality === 'low') {
        accept = 'image/jpeg,image/*;q=0.5';
      }
      const headers: Record<string, string> = {
        'user-agent': DEFAULT_USER_AGENT,
        'accept': accept,
      };
      // 豆瓣图床有防盗链：不带 Referer 直接 418 + 0 字节（表现为封面永远空白）
      const referer: string = BookInfoViewModel.coverReferer(url);
      if (referer.length > 0) {
        headers['referer'] = referer;
      }
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        header: headers,
        connectTimeout: COVER_CONNECT_TIMEOUT_MS,
        readTimeout: COVER_READ_TIMEOUT_MS,
      };
      const response: http.HttpResponse = await request.request(url, options);
      if (response.responseCode >= 400) {
        return new Uint8Array(0);
      }
      const raw: string | Object | ArrayBuffer = response.result;
      if (!(raw instanceof ArrayBuffer)) {
        return new Uint8Array(0);
      }
      return new Uint8Array(raw as ArrayBuffer);
    } finally {
      request.destroy();
    }
  }

  /* ═══════════ 豆瓣资料 ═══════════ */

  /**
   * 按当前书名查豆瓣完整资料（搜索页 + 详情页）。
   * 在详情解析完成后由页面调用一次；查不到静默（页面不显示豆瓣块）。
   */
  async loadDoubanMeta(): Promise<void> {
    const title: string = this.name.trim();
    // 「严格匹配书名和作者」开关：开=双字段严格校验，关（默认）=模糊匹配
    const strict: boolean = SettingsBridge.bool(KEY_COVER_STRICT_MATCH, false);
    const author: string = this.author.trim();
    if (title.length === 0 || this.doubanLoading) {
      return;
    }
    this.doubanLoading = true;
    try {
      // 漫画在豆瓣经常没有条目/封面：
      // ① Bangumi 拿漫画条目/封面/评分；② 它没有定价，用当当补定价等字段；
      // ③ 两级都失败才退回豆瓣。首页价格统计走同一个链（见 MangaMetaChain）。
      let meta: BookMeta | null = null;
      if (this.isImageBook()) {
        meta = await fetchMangaMeta(title, false, author, strict);
      }
      if (meta === null) {
        meta = await fetchBookMetaFull(title, author, strict);
      }
      this.doubanMeta = meta;
      // 豆瓣兜底封面：封面为空 / 自动生成的占位图时回填（详情页显示 + 书架都受益）。
      // 已换成本地副本的书不再重下（否则每次进详情都白下一张图）。
      // 「更多 → 封面 → 从豆瓣等补全封面」关掉后只跳过自动回填，评分/简介等资料照常显示；
      // 用户手动点刷新仍走 refreshCoverFromNetwork()，不受本开关影响。
      if (meta !== null && SettingsBridge.bool(KEY_COVER_AUTO_FILL_DOUBAN, true) &&
        (await this.coverNeedsNetwork())) {
        await this.applyNetworkCover(meta.cover);
      }
    } catch (e) {
      this.doubanMeta = null;
    } finally {
      this.doubanLoading = false;
    }
  }

  /**
   * 顶栏「刷新」时补封面：只处理「封面为空 / 自动生成的占位图」，且用户没设自定义封面。
   *
   * 与 loadDoubanMeta 的分工：
   *   · loadDoubanMeta 首次进页面跑一次，顺带取评分/出版社等资料，受 doubanLoading 节流；
   *   · 本方法由刷新显式触发，不受节流限制，每次刷新都真的重新查一次网络，
   *     且只关心封面（评分等资料不随刷新变化）。
   * @returns 是否换到了新封面；任何失败静默，不阻塞刷新流程。
   */
  async refreshCoverFromNetwork(): Promise<boolean> {
    if (this.customCoverUrl.length > 0) {
      return false;
    }
    if (!(await this.coverNeedsNetwork())) {
      return false;
    }
    const title: string = this.name.trim();
    if (title.length === 0) {
      return false;
    }
    try {
      // 复用本页已查到的豆瓣资料，避免同一次打开里重复请求
      let meta: BookMeta | null = this.doubanMeta;
      if (meta === null) {
        const strict: boolean = SettingsBridge.bool(KEY_COVER_STRICT_MATCH, false);
        meta = await fetchBookMeta(title, this.author.trim(), strict);
        this.doubanMeta = meta;
      }
      if (meta === null) {
        return false;
      }
      return await this.applyNetworkCover(meta.cover);
    } catch (e) {
      return false;
    }
  }

  /**
   * 当前封面是否「实际没有可用图」，值得去网络换一张。
   *
   * 只靠 isPlaceholderCover 会漏掉本地导入这一路：那时 coverUrl 是一条沙箱路径
   * （`<filesDir>/epub-extract/epub-cover/cover.jpg` 之类），URL 特征完全正常，
   * 但文件早已被后续导入覆盖或目录清理抹掉 → 封面位置渲染成空白框，缓存也下不动
   * （日志表现为「封面缓存失败: Invalid URL format or missing URL」）。所以按协议分开判：
   *   · http / https → 交给 isPlaceholderCover（只有站点默认灰图才换）
   *   · 其余（裸沙箱路径 / file://）→ 文件真在就不动，不在就视为无封面
   */
  private async coverNeedsNetwork(): Promise<boolean> {
    if (BookInfoViewModel.isPlaceholderCover(this.coverUrl)) {
      return true;
    }
    const url: string = this.coverUrl.trim();
    if (url.indexOf('http://') === 0 || url.indexOf('https://') === 0) {
      // 豆瓣图床直连必 418（防盗链），URL 看着再正常书架也显示不出来 ——
      // 这种情况也要重下一次，换成能直连的本地副本。
      return BookInfoViewModel.coverReferer(url).length > 0;
    }
    const path: string = url.indexOf('file://') === 0 ? url.substring(7) : url;
    try {
      return !(await FileUtils.exist(path));
    } catch (e) {
      return true;
    }
  }

  /**
   * 把一张网络封面应用到详情：更新展示 → 书架实体落库 → 重下缓存。
   * 空串 / 占位图直接忽略（避免把站点默认灰图写进库）。
   * @returns 是否真的换了封面
   */
  private async applyNetworkCover(url: string): Promise<boolean> {
    if (url.length === 0 || BookInfoViewModel.isPlaceholderCover(url)) {
      return false;
    }
    this.coverUrl = url;
    // 先落盘再落库：书架那边是 Image 直连 URL，没有能力带 Referer，
    // 豆瓣图床直连一律 418 → 书架永远空白框。所以有本地副本就存本地路径，
    // 只有下载失败时才退回远程 URL（详情页还能靠直连试一次）。
    let stored: string = url;
    try {
      const cached: string = await this.downloadCover(true);
      if (cached.length > 0) {
        stored = 'file://' + cached;
      }
    } catch (raw) {
      // 缓存失败不影响远程直连显示
    }
    // 展示值必须跟着落库值走。留豆瓣 http 地址会有两个后遗症：
    //   · 下次 coverNeedsNetwork 又判「豆瓣图要本地副本」→ 重复下载；
    //   · updateBook 广播 dcb:books → 本页 onBooksChanged → reload → 再补封面 → 再广播，
    //     顶栏永远停在「刷新中」。
    this.coverUrl = stored;
    this.lastSelfCoverWriteAt = Date.now();
    // 书架里的书必须同步落库：否则详情页换了封面，回到书架仍是首字色块
    const book: Book | null = this.book;
    if (book !== null && this.inBookshelf) {
      book.coverUrl = stored;
      try {
        await this.requireBookRepo().updateBook(book);
      } catch (raw) {
        // 落库失败不影响详情页展示；下次刷新会再试
      }
    }
    return true;
  }

  /**
   * 封面是否属于「空 / 自动生成的占位图」。
   * 空串 → BookCoverView 画书名首字色块；命中文末特征的是站点默认灰图。
   * 这类封面在刷新时都值得从网络换一张。
   */
  static isPlaceholderCover(coverUrl: string): boolean {
    const url: string = coverUrl.trim().toLowerCase();
    if (url.length === 0) {
      return true;
    }
    for (let i = 0; i < COVER_PLACEHOLDER_MARKERS.length; i++) {
      if (url.indexOf(COVER_PLACEHOLDER_MARKERS[i]) >= 0) {
        return true;
      }
    }
    return false;
  }

  /**
   * 封面下载要带的 Referer。
   * 豆瓣图床（img1~img9.doubanio.com）开了防盗链：不带 Referer 一律回 418 + 0 字节，
   * 结果是封面 URL 明明解析成功、界面却永远是空白框。伪装成豆瓣图书详情页来图即可。
   * 其余站点不带（不给第三方站点乱发 referer）。
   */
  static coverReferer(url: string): string {
    const lower: string = url.toLowerCase();
    if (lower.indexOf('doubanio.com') >= 0 || lower.indexOf('douban.com') >= 0) {
      return 'https://book.douban.com/';
    }
    return '';
  }

  /** 豆瓣字段展示值：空 → 「无」 */
  static doubanValue(v: string): string {
    return v.length > 0 ? v : '无';
  }

  /** 豆瓣评分展示值：0 → 「无」 */
  static doubanRating(v: number): string {
    return v > 0 ? v.toFixed(1) : '无';
  }

  /* ═══════════ 展示派生（都放这里，build() 只读） ═══════════ */

  /** 简介展开/折叠 */
  toggleIntro(): void {
    if (!this.introCanExpand) {
      return;
    }
    this.introExpanded = !this.introExpanded;
  }

  /** 简介最大行数：折叠 4 行，展开后放开 */
  introMaxLines(): number {
    return this.introExpanded ? INTRO_MAX_LINES : INTRO_COLLAPSED_LINES;
  }

  /** 展示封面：自定义封面 > 本地缓存 > 远程地址 */
  coverDisplayUrl(): string {
    if (this.customCoverUrl.length > 0) {
      return this.customCoverUrl;
    }
    if (this.cachedCoverPath.length > 0) {
      return 'file://' + this.cachedCoverPath;
    }
    if (this.coverUrl.length > 0) {
      return this.coverUrl;
    }
    // 无书封 → 默认封面相册随机占位（未选相册时返回空串，页面退回首字占位）
    return CoverAlbumRuntime.defaultCoverFor(this.bookUrl, false);
  }

  /** 副信息行：分类 · 字数 · 来源（空项自动跳过） */
  metaText(): string {
    const parts: string[] = [];
    if (this.kind.length > 0) {
      parts.push(this.kind);
    }
    if (this.wordCount.length > 0) {
      parts.push(this.wordCount);
    }
    if (this.originName.length > 0) {
      parts.push(this.originName);
    }
    return parts.join(' · ');
  }

  /** 最新章节文案 */
  latestText(): string {
    if (this.latestChapterTitle.length > 0) {
      return `最新：${this.latestChapterTitle}`;
    }
    return this.totalChapterNum > 0 ? `共 ${this.totalChapterNum} 章` : '暂无目录';
  }

  /** 目录标题：共 N 章 / 预览 N 章 */
  tocHeaderText(): string {
    if (this.totalChapterNum <= 0) {
      return this.isLoadingToc ? '目录加载中…' : '暂无目录';
    }
    if (this.previewCount >= this.totalChapterNum) {
      return `目录（共 ${this.totalChapterNum} 章）`;
    }
    return `最新章节（共 ${this.totalChapterNum} 章）`;
  }

  /** 能不能开始阅读（有目录或有阅读进度） */
  canRead(): boolean {
    return this.previewCount > 0 || this.totalChapterNum > 0 || this.inBookshelf;
  }

  /** 加入书架按钮文案 */
  shelfButtonText(): string {
    return this.inBookshelf ? '已在书架' : '加入书架';
  }

  /** 换源按钮是否可点（本地书不能换源） */
  canChangeSource(): boolean {
    return !this.isLocal && this.bookUrl.length > 0;
  }

  /**
   * 除当前源之外还有几个可换的源（头部徽标用）。
   * 换过一次源之后当前源也在候选列表里，直接数 candidates 会把「当前」算进去。
   */
  otherSourceCount(): number {
    let count: number = 0;
    for (const candidate of this.candidates) {
      if (candidate.sourceUrl !== this.origin) {
        count++;
      }
    }
    return count;
  }

  /** 换源面板标题 */
  changeSourceTitle(): string {
    if (this.isSearchingSources) {
      return this.searchProgressText.length > 0 ? this.searchProgressText : '正在搜索…';
    }
    if (this.candidates.length === 0) {
      return '换源';
    }
    return `可换源（${this.otherSourceCount()}）`;
  }

  /** 读走一次性提示（页面 toast 后清空） */
  takeNotice(): string {
    const text: string = this.noticeText;
    this.noticeText = '';
    return text;
  }

  /* ═══════════ 静态工具（全部可断言） ═══════════ */

  /** 建规则解析器：注入书名/作者变量 + 页面地址（相对链接按它补全） */
  static buildAnalyzer(html: string, pageUrl: string, source: BookSource | null, bookName: string,
    bookAuthor: string, bookUrl: string, variables: Map<string, string> | null = null): AnalyzeRule {
    // 注入同步 @js 求值器：详情/目录规则里的 @js 段否则会被跳过
    const analyzer: AnalyzeRule = new AnalyzeRule(SHARED_JS_EVALUATOR);
    // 书实体变量先入表：书源常用 @put 暂存中间件（喜马拉雅 book=albumId），
    // 后续规则再用 @get:{book} 取回。漏掉这一步会算出 albumId= 的空目录地址，
    // 表现为「书加进书架了但目录一条都没有」。固定字段随后 put，优先级高于变量名。
    if (variables !== null) {
      variables.forEach((value: string, key: string) => {
        analyzer.put(key, value);
      });
    }
    if (source !== null) {
      // 注入源级 cookie / header，供 @js 里的 java.getCookie() / java.getHeaderMap() 使用
      injectSourceContext(analyzer, source);
      analyzer.setRuleName(source.bookSourceName);
      // 书源里的 {{cookie}} / {{bookName}} 一类占位从变量表取（JS 段未注入会原样保留）
      source.getHeaderMap(DEFAULT_USER_AGENT).forEach((value: string, key: string) => {
        if (key.toLowerCase() === 'cookie') {
          analyzer.put('cookie', value);
        }
      });
    }
    analyzer.put('bookName', bookName);
    analyzer.put('bookAuthor', bookAuthor);
    analyzer.put('bookUrl', bookUrl);
    analyzer.put('baseUrl', pageUrl);
    analyzer.setContent(html, pageUrl);
    return analyzer;
  }

  /**
   * 书名展示清洗（对齐上游 BookHelp.formatBookName + AppPattern.nameRegex）。
   *
   * 上游正则只有两条，很克制：`\s+作\s*者.*`（尾部「作者：…」）与 `\s+\S+\s+著`（「 xx 著」）。
   * 之所以不在这里删「最新章节」一类字样：那是换源匹配的事（normalizeName 负责），
   * 展示层擅自改书名会让用户对不上自己在站点上看到的标题。
   *
   * 应用点：详情页字段与搜索结果字段（两处都是"给用户看的原始书名"）。
   */
  static formatBookName(raw: string): string {
    const text: string = raw === null || raw === undefined ? '' : raw;
    if (text.length === 0) {
      return '';
    }
    return text.replace(DISPLAY_NAME_NOISE, '').trim();
  }

  /** 作者展示清洗（对齐上游 BookHelp.formatBookAuthor + AppPattern.authorRegex） */
  static formatBookAuthor(raw: string): string {
    const text: string = raw === null || raw === undefined ? '' : raw;
    if (text.length === 0) {
      return '';
    }
    return text.replace(DISPLAY_AUTHOR_NOISE, '').trim();
  }

  /** 书名归一：去 HTML / 书名号 / 站点噪声 / 空白与分隔符，转小写 */
  static normalizeName(raw: string): string {
    let text: string = StringUtils.delHtmlTag(raw === null || raw === undefined ? '' : raw);
    text = text.replace(INTRO_TAG_PATTERN, '');
    for (const noise of BOOK_NAME_NOISE) {
      text = text.split(noise).join('');
    }
    text = text.replace(/[《》「」『』【】\[\]()（）<>""''"']/g, '');
    text = text.replace(/[\s\-_·・—–,，.。:：!！?？]/g, '');
    return text.toLowerCase();
  }

  /** 作者归一：去 HTML / 括号注释 / 「作者：」前缀 / 著·作·编·译 尾巴 / 空白，转小写 */
  static normalizeAuthor(raw: string): string {
    let text: string = StringUtils.delHtmlTag(raw === null || raw === undefined ? '' : raw);
    text = text.replace(/[（(【\[][^）)】\]]*[）)】\]]/g, '');
    // 站点常见前缀：「作者：xxx」「著者: xxx」（只吃带冒号的，避免削掉作者名本身的字）
    text = text.replace(/^\s*(作者|著者|原作|作)\s*[:：]\s*/, '');
    text = text.replace(/[\s\-_·・]/g, '');
    for (const noise of AUTHOR_NOISE) {
      if (text.length > noise.length && text.endsWith(noise)) {
        text = text.substring(0, text.length - noise.length);
      }
    }
    return text.toLowerCase();
  }

  /** 取规则结果并清干净（去标签、解实体、折空白） */
  static cleanText(raw: string): string {
    if (raw === null || raw === undefined || raw.length === 0) {
      return '';
    }
    return StringUtils.delHtmlTag(raw).trim();
  }

  /** 转纯文本（简介展示用）：多段换行保留，标签与实体处理掉 */
  static plainText(raw: string): string {
    if (raw === null || raw === undefined || raw.length === 0) {
      return '';
    }
    return StringUtils.collapseSpace(StringUtils.delHtmlTag(raw));
  }

  /** 截断（带省略号） */
  static truncate(text: string, maxLength: number): string {
    if (maxLength <= 0 || text.length <= maxLength) {
      return text;
    }
    return text.substring(0, maxLength) + '…';
  }

  /** 规则结果当布尔用（空 / 'false' / '0' 视为假） */
  static truthy(value: string): boolean {
    const text: string = StringUtils.trim(value).toLowerCase();
    if (text.length === 0 || text === 'false' || text === '0' || text === 'null') {
      return false;
    }
    return true;
  }

  /** HTTP 失败文案（统一口径，便于排查是网络还是解析） */
  static httpFailText(pageName: string, resp: StrResponse): string {
    const reason: string = resp.error.length > 0 ? resp.error : `HTTP ${resp.code}`;
    return `${pageName}请求失败（${resp.code}）：${reason}`;
  }

  /** 错误原因提取（Error.message 优先，非 Error 走字符串化） */
  private static reasonOf(raw: ESObject): string {
    const err = raw as Error;
    if (err !== null && err !== undefined && err.message !== undefined && err.message.length > 0) {
      return err.message;
    }
    return `${raw}`;
  }
}

/**
 * BookChapter[] → 下载章节引用（纯函数，可单测）。
 * fromIndex 起截（含 from），url 为空的卷名/占位章剔除，index/title/url 原样拷贝。
 */
export function chaptersToRefs(list: BookChapter[], fromIndex: number): ChapterRef[] {
  const out: ChapterRef[] = [];
  const from: number = Number.isFinite(fromIndex) && fromIndex > 0 ? Math.floor(fromIndex) : 0;
  for (const ch of list) {
    if (ch.index < from) {
      continue;
    }
    if (ch.url.length === 0) {
      continue;
    }
    const ref: ChapterRef = { index: ch.index, title: ch.title, url: ch.url };
    out.push(ref);
  }
  return out;
}
