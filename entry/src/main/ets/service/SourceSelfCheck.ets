/**
 * 书源解析全链路自检 —— 真机批量跑书源成功率的入口。
 *
 * 为什么要有这个：真机上没法自动点 UI（hdc 注入的点击会被前台应用抢走），
 * 所以「这批书源到底能解析多少」只能靠程序自己跑一遍并把结果写日志。
 *
 * 跑的链路对齐阅读的真实路径，分四段独立判定，缺哪段一眼看得出来：
 *   ① 搜索   searchUrl → 请求 → ruleSearch.bookList 取得结果条数
 *   ② 详情   第一条结果的 bookUrl → ruleBookInfo 取书名/作者
 *   ③ 目录   tocUrl → ruleToc.chapterList 取得章节数
 *   ④ 正文   第一章 chapterUrl → ruleContent.content 取得正文字数
 *
 * 判定口径故意分开：搜索为 0 和正文为空是完全不同的故障，
 * 混成一个「成功率」会掩盖真实问题。
 *
 * 结果输出：
 *   · 每源一行 [SELFCHECK] i/n ... 便于 grep
 *   · 最后一行汇总各段成功率
 * 日志一律压成单行 —— hilog 遇到 \n 会截断，多行输出等于丢信息。
 */
import { BookSource } from '../core/BookSource';
import { BookSourceRepository } from '../data/repository/BookSourceRepository';
import { DbProvider } from '../data/db/DbProvider';
import { common } from '@kit.AbilityKit';
import { AnalyzeUrl, AnalyzeUrlParams } from '../rule/engine/AnalyzeUrl';
import { AnalyzeRule } from '../rule/engine/AnalyzeRule';
import { SHARED_JS_EVALUATOR } from '../rule/js/JsEvaluatorAdapter';
import { JsObjects } from '../rule/js/JsObjects';
import { injectSourceContext } from '../rule/engine/SourceContext';
import { HttpClient, StrResponse } from '../net/HttpClient';

const DOMAIN: number = 0xA00E01;
const TAG: string = 'Legado';

/** 单源自检结果 */
export class SelfCheckRow {
  index: number = 0;
  name: string = '';
  /** 搜索阶段：拿到几条 */
  searchCount: number = 0;
  /** 详情阶段：是否取到书名（含搜索结果兜底） */
  hasInfo: boolean = false;
  /** 书名来源：detail=详情规则取到，search=详情页没配/没取到、用搜索结果书名兜底 */
  nameFrom: string = '';
  /** 目录阶段：多少章 */
  chapterCount: number = 0;
  /** 正文阶段：多少字 */
  contentLength: number = 0;
  /** 第一个失败环节（空 = 全通） */
  failedAt: string = '';
  /** 失败原因（截断到 60 字，避免单行过长） */
  failReason: string = '';
  elapsedMs: number = 0;

  /** 整条链路是否全通 */
  fullPass(): boolean {
    return this.searchCount > 0 && this.hasInfo && this.chapterCount > 0 && this.contentLength > 0;
  }

  /** 一行摘要 */
  line(total: number): string {
    const s: string = this.searchCount > 0 ? 'S' : '-';
    const d: string = this.hasInfo ? 'D' : '-';
    const t: string = this.chapterCount > 0 ? 'T' : '-';
    const c: string = this.contentLength > 0 ? 'C' : '-';
    const tail: string = this.failedAt.length > 0
      ? ` fail=${this.failedAt}(${this.failReason})` : '';
    const from: string = this.nameFrom.length > 0 ? ` nameFrom=${this.nameFrom}` : '';
    return `[SELFCHECK] ${this.index}/${total} ${s}${d}${t}${c}` +
      ` search=${this.searchCount} toc=${this.chapterCount} content=${this.contentLength}` +
      ` ${this.elapsedMs}ms name=${this.name}${from}${tail}`;
  }
}

/** 汇总 */
export class SelfCheckSummary {
  total: number = 0;
  searchOk: number = 0;
  detailOk: number = 0;
  tocOk: number = 0;
  contentOk: number = 0;
  fullOk: number = 0;

  line(): string {
    const pct = (n: number): string => this.total === 0 ? '0' : `${Math.round(n * 100 / this.total)}`;
    return `[SELFCHECK] === 汇总 total=${this.total}` +
      ` 搜索${this.searchOk}(${pct(this.searchOk)}%)` +
      ` 详情${this.detailOk}(${pct(this.detailOk)}%)` +
      ` 目录${this.tocOk}(${pct(this.tocOk)}%)` +
      ` 正文${this.contentOk}(${pct(this.contentOk)}%)` +
      ` 全通${this.fullOk}(${pct(this.fullOk)}%) ===`;
  }
}

/** 每个源最多跑多久 */
const SOURCE_TIMEOUT_MS: number = 45000;

function cut(text: string, max: number): string {
  const t: string = text === null || text === undefined ? '' : text.replace(/[\r\n]+/g, ' ').trim();
  return t.length > max ? t.substring(0, max) + '…' : t;
}

export class SourceSelfCheck {
  /** 正在跑（防止重复触发） */
  private static running: boolean = false;

  /**
   * 跑一批书源的完整链路。
   *
   * @param limit     最多测多少个源（0 = 全部；真机上建议 40 以内，太长没耐心等）
   * @param keyword   搜索关键词
   */
  static async run(limit: number = 40, keyword: string = '斗破', seedUrl: string = '',
    context: common.Context | null = null): Promise<SelfCheckSummary> {
    const summary: SelfCheckSummary = new SelfCheckSummary();
    console.info('[SELFCHECK] run() 进入 limit=%s running=%s',
      limit, `${SourceSelfCheck.running}`);
    if (SourceSelfCheck.running) {
      console.warn('[SELFCHECK] 已有自检在跑，忽略本次触发');
      return summary;
    }
    SourceSelfCheck.running = true;
    const t0: number = Date.now();
    try {
      // onWindowStageCreate 里 DB 是异步 init 的，自检常常比它跑得早，
      // 此时 fromProvider() 会抛 DB_NOT_INITIALIZED。这里显式确保一次（init 是幂等的）。
      if (context !== null) {
        try {
          await DbProvider.init(context);
          console.info('[SELFCHECK] DB 初始化就绪');
        } catch (e) {
          console.warn('[SELFCHECK] DB 初始化失败（继续尝试）：%s', (e as Error).message);
        }
      }
      const repo: BookSourceRepository = BookSourceRepository.fromProvider();
      console.info('[SELFCHECK] repository 就绪，开始取书源');
      let all: BookSource[] = await repo.getEnabledSources();
      console.info('[SELFCHECK] 取到启用源 %s 个', all.length);
      if (all.length === 0) {
        // 库里没有书源时，从自检专用的拉取地址导入一次。
        // 为什么不用读文件：App 没有 ACL 受限的目录读取权限，
        // Documents 下的文件拿不到；而 HTTP 走的是已有的网络权限，最省事。
        const imported: number = await SourceSelfCheck.seedFromUrl(repo, seedUrl);
        if (imported > 0) {
          all = await repo.getEnabledSources();
          console.info('[SELFCHECK] 导入后启用源 %s 个', all.length);
        }
      }
      // 只测配了搜索地址的源：没有 searchUrl 的源本来就不参与搜索
      const candidates: BookSource[] = [];
      for (let i = 0; i < all.length; i++) {
        if (all[i].searchUrl.trim().length > 0) {
          candidates.push(all[i]);
        }
      }
      const take: number = limit > 0 && limit < candidates.length ? limit : candidates.length;
      summary.total = take;
      console.info('[SELFCHECK] 开始：候选源 %s / 启用源 %s，本次测 %s 个，关键词=%s',
        candidates.length, all.length, take, keyword);

      for (let i = 0; i < take; i++) {
        const row: SelfCheckRow = await SourceSelfCheck.checkOne(candidates[i], i + 1, take, keyword);
        console.info('%s', row.line(take));
        summary.searchOk += row.searchCount > 0 ? 1 : 0;
        summary.detailOk += row.hasInfo ? 1 : 0;
        summary.tocOk += row.chapterCount > 0 ? 1 : 0;
        summary.contentOk += row.contentLength > 0 ? 1 : 0;
        summary.fullOk += row.fullPass() ? 1 : 0;
      }
      console.info('%s', summary.line());
      console.info('[SELFCHECK] 总耗时 %s ms', Date.now() - t0);
      return summary;
    } catch (raw) {
      const msg: string = raw instanceof Error ? raw.message : String(raw);
      console.error('[SELFCHECK] 自检整体失败：%s', cut(msg, 200));
      return summary;
    } finally {
      SourceSelfCheck.running = false;
    }
  }

  /**
   * 从指定地址拉一份书源 JSON 并导入库。
   *
   * 只用于自检流程：真机上没法点 UI 导书源，App 又没有目录读权限，
   * 所以由自检自己通过 HTTP 把源拿进来。
   *
   * @returns 导入的源数量（失败返回 0，不抛）
   */
  private static async seedFromUrl(repo: BookSourceRepository, url: string): Promise<number> {
    const target: string = url.trim();
    if (target.length === 0) {
      return 0;
    }
    try {
      console.info('[SELFCHECK] 库为空，尝试从 %s 拉书源', target);
      const resp: StrResponse = await HttpClient.get(target);
      if (!resp.ok) {
        console.warn('[SELFCHECK] 拉取书源失败：HTTP %s', resp.code);
        return 0;
      }
      console.info('[SELFCHECK] 拉到书源 JSON %s 字节，开始导入', resp.body.length);
      const result = await repo.importSourcesJson(resp.body, false);
      console.info('[SELFCHECK] 导入完成：总计 %s / 新增 %s / 更新 %s / 跳过 %s',
        result.total, result.inserted, result.updated, result.skipped);
      return result.total;
    } catch (raw) {
      const msg: string = raw instanceof Error ? raw.message : String(raw);
      console.error('[SELFCHECK] 导入书源异常：%s', cut(msg, 150));
      return 0;
    }
  }

  /** 跑单个源的完整链路 */
  private static async checkOne(source: BookSource, index: number, total: number,
    keyword: string): Promise<SelfCheckRow> {
    const row: SelfCheckRow = new SelfCheckRow();
    row.index = index;
    row.name = cut(source.bookSourceName, 24);
    const t0: number = Date.now();

    // 校验用的关键字：书源把 checkKeyWord 写成固定词时用它替换
    // （上游 BookSource.getCheckKeyword，调用点在 BookSourceCheckRepository.checkSearchBranch）。
    // 有些源只对特定词出结果，用通用词校验会误判成「搜索失效」。
    const word: string = source.getCheckKeyword(keyword);

    // ── ① 搜索 ──
    let searchBody: string = '';
    let firstBookUrl: string = '';
    /** 搜索结果首条的书名（详情页没书名规则时的兜底） */
    let searchedBookName: string = '';
    let rule: AnalyzeRule | null = null;
    try {
      const params: AnalyzeUrlParams = {
        key: word, page: 1, baseUrl: source.bookSourceUrl
      };
      params.jsEvaluator = SHARED_JS_EVALUATOR;
      const au: AnalyzeUrl = new AnalyzeUrl(source.searchUrl, params);
      au.parse();   // 必须先 parse：URL 规则求值（{{key}} 替换 / @js / 相对地址补全）都在这步
      const resp: StrResponse = await au.send();
      if (!resp.ok) {
        row.failedAt = 'search';
        row.failReason = cut(`HTTP ${resp.code} ${resp.error}`, 60);
        row.elapsedMs = Date.now() - t0;
        return row;
      }
      searchBody = resp.body;
      rule = new AnalyzeRule(SHARED_JS_EVALUATOR);
      rule.setRuleName(source.bookSourceName);
      injectSourceContext(rule, source);
      rule.setContent(searchBody, source.bookSourceUrl);
      if (resp.finalUrl.length > 0) {
        rule.setRedirectUrl(resp.finalUrl);
      }
      const listRule: string = source.ruleSearch.bookList.trim();
      if (listRule.length === 0) {
        row.failedAt = 'search';
        row.failReason = '没有 bookList 规则';
        row.elapsedMs = Date.now() - t0;
        return row;
      }
      const items: ESObject[] = rule.getElements(listRule);
      row.searchCount = items.length;
      if (items.length === 0) {
        row.failedAt = 'search';
        // 把响应体的规模与开头片段带出来：
        //   body 很短 + 含「维护/禁止/验证」→ 站点限制，源没坏
        //   body 正常长度但取不到 → bookList 规则与站点当前结构不符
        const head: string = cut(searchBody, 120);
        row.failReason = cut(`bookList 命中 0 条 body=${searchBody.length}B head=${head}`, 150);
        row.elapsedMs = Date.now() - t0;
        return row;
      }
      // 取第一条的详情地址
      const rawUrl: string = rule.getString(source.ruleSearch.bookUrl, items[0]).trim();
      firstBookUrl = rawUrl.length > 0 ? rule.getAbsoluteUrl(rawUrl) : '';
      // 搜索结果里的书名：详情页 ruleBookInfo.name 为空时的兜底来源。
      // 真实阅读链路同样如此（SearchPage 带 name → BookInfoPage → shouldApplyIdentity
      // 在详情书名为空时保留它），自检口径必须对齐，否则把正常源误判成详情失败。
      const ruleSearchName: string = source.ruleSearch.name.trim();
      searchedBookName = ruleSearchName.length > 0
        ? rule.getString(ruleSearchName, items[0]).trim() : '';
    } catch (raw) {
      row.failedAt = 'search';
      row.failReason = cut(raw instanceof Error ? raw.message : String(raw), 60);
      row.elapsedMs = Date.now() - t0;
      return row;
    }

    // ── ② 详情 ──
    let tocUrl: string = '';
    try {
      if (firstBookUrl.length === 0) {
        row.failedAt = 'detail';
        row.failReason = '搜索结果的 bookUrl 为空';
        row.elapsedMs = Date.now() - t0;
        return row;
      }
      const infoUrlRule: string = source.ruleBookInfo.tocUrl.trim().length > 0
        ? source.ruleBookInfo.tocUrl : '';
      // 详情页就是 bookUrl 本身；tocUrl 规则通常相对详情页求值
      const params: AnalyzeUrlParams = {
        key: word, page: 1, baseUrl: firstBookUrl
      };
      params.jsEvaluator = SHARED_JS_EVALUATOR;
      const au: AnalyzeUrl = new AnalyzeUrl(firstBookUrl, params);
      au.parse();
      const resp: StrResponse = await au.send();
      if (!resp.ok) {
        row.failedAt = 'detail';
        row.failReason = cut(`HTTP ${resp.code}`, 60);
        row.elapsedMs = Date.now() - t0;
        return row;
      }
      const ar: AnalyzeRule = new AnalyzeRule(SHARED_JS_EVALUATOR);
      ar.setRuleName(source.bookSourceName);
      injectSourceContext(ar, source);
      JsObjects.inject(ar, source, null, null);
      ar.setContent(resp.body, resp.finalUrl.length > 0 ? resp.finalUrl : firstBookUrl);
      const nameRule: string = source.ruleBookInfo.name.trim();
      const detailName: string = nameRule.length > 0 ? ar.getString(nameRule).trim() : '';
      // 书名口径对齐真实阅读：详情规则取到就用详情的；取不到就用搜索结果书名兜底
      // （SearchPage → BookInfoPage → shouldApplyIdentity，详情书名为空时保留搜索名）。
      // 部分源把书名塞进 intro 的 {{...}} 模板、ruleBookInfo.name 本就为空 —— 不是详情失效。
      row.hasInfo = detailName.length > 0 || searchedBookName.length > 0;
      row.nameFrom = detailName.length > 0 ? 'detail' : (searchedBookName.length > 0 ? 'search' : '');
      // 目录地址：配了规则就求值，否则用详情页地址
      if (infoUrlRule.length > 0) {
        const rawToc: string = ar.getStringAsUrl(infoUrlRule);
        tocUrl = rawToc.length > 0 ? rawToc : firstBookUrl;
      } else {
        tocUrl = resp.finalUrl.length > 0 ? resp.finalUrl : firstBookUrl;
      }
      if (!row.hasInfo) {
        row.failedAt = 'detail';
        row.failReason = cut(detailName.length === 0 && nameRule.length === 0
          ? '详情和搜索都没配书名规则' : '书名规则没取到值', 60);
      }
    } catch (raw) {
      row.failedAt = 'detail';
      row.failReason = cut(raw instanceof Error ? raw.message : String(raw), 60);
      row.elapsedMs = Date.now() - t0;
      return row;
    }

    // ── ③ 目录 ──
    let firstChapterUrl: string = '';
    try {
      const params: AnalyzeUrlParams = { key: word, page: 1, baseUrl: tocUrl };
      params.jsEvaluator = SHARED_JS_EVALUATOR;
      const au: AnalyzeUrl = new AnalyzeUrl(tocUrl, params);
      au.parse();
      const resp: StrResponse = await au.send();
      if (!resp.ok) {
        row.failedAt = 'toc';
        row.failReason = cut(`HTTP ${resp.code}`, 60);
        row.elapsedMs = Date.now() - t0;
        return row;
      }
      const ar: AnalyzeRule = new AnalyzeRule(SHARED_JS_EVALUATOR);
      ar.setRuleName(source.bookSourceName);
      injectSourceContext(ar, source);
      JsObjects.inject(ar, source, null, null);
      ar.setContent(resp.body, resp.finalUrl.length > 0 ? resp.finalUrl : tocUrl);
      const chapters: ESObject[] = ar.getElements(source.ruleToc.chapterList);
      row.chapterCount = chapters.length;
      if (chapters.length === 0) {
        row.failedAt = 'toc';
        row.failReason = cut('chapterList 命中 0 章', 60);
        row.elapsedMs = Date.now() - t0;
        return row;
      }
      const rawChapter: string = ar.getString(source.ruleToc.chapterUrl, chapters[0]).trim();
      firstChapterUrl = rawChapter.length > 0 ? ar.getAbsoluteUrl(rawChapter) : '';
    } catch (raw) {
      row.failedAt = 'toc';
      row.failReason = cut(raw instanceof Error ? raw.message : String(raw), 60);
      row.elapsedMs = Date.now() - t0;
      return row;
    }

    // ── ④ 正文 ──
    try {
      if (firstChapterUrl.length === 0) {
        row.failedAt = 'content';
        row.failReason = '章节地址为空';
        row.elapsedMs = Date.now() - t0;
        return row;
      }
      const params: AnalyzeUrlParams = { key: word, page: 1, baseUrl: firstChapterUrl };
      params.jsEvaluator = SHARED_JS_EVALUATOR;
      const au: AnalyzeUrl = new AnalyzeUrl(firstChapterUrl, params);
      au.parse();
      const resp: StrResponse = await au.send();
      if (!resp.ok) {
        row.failedAt = 'content';
        row.failReason = cut(`HTTP ${resp.code}`, 60);
        row.elapsedMs = Date.now() - t0;
        return row;
      }
      const ar: AnalyzeRule = new AnalyzeRule(SHARED_JS_EVALUATOR);
      ar.setRuleName(source.bookSourceName);
      injectSourceContext(ar, source);
      JsObjects.inject(ar, source, null, null);
      ar.setContent(resp.body, resp.finalUrl.length > 0 ? resp.finalUrl : firstChapterUrl);
      const text: string = ar.getString(source.ruleContent.content);
      row.contentLength = text.trim().length;
      if (row.contentLength === 0) {
        row.failedAt = 'content';
        row.failReason = cut('content 规则取到空文本', 60);
      }
    } catch (raw) {
      row.failedAt = 'content';
      row.failReason = cut(raw instanceof Error ? raw.message : String(raw), 60);
    }
    row.elapsedMs = Date.now() - t0;
    return row;
  }
}
