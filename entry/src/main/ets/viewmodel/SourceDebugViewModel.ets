/**
 * 规则调试 ViewModel（对应上游 BookSourceDebugViewModel / RssSourceDebugViewModel）。
 *
 * 迁移来源（GPL-3.0，legado 上游 HapeLee/legado-with-MD3）：
 *   ui/book/source/debug/BookSourceDebugViewModel.kt
 *   ui/rss/source/debug/RssSourceDebugViewModel.kt
 *   上游的调试器是「挂进真实搜索流程里抓事件」；本工程改成**分步回放**：
 *   把一次搜索拆成「生成 URL → 发请求 → 逐条规则求值」三步，每步都单独给结果和耗时。
 *
 * 为什么用分步回放而不是挂事件：本工程的规则引擎（AnalyzeUrl / AnalyzeRule）是纯函数式的，
 *   没有全局事件总线可挂。分步回放反而更好用 —— 能直接看到「哪一条规则返回空」，
 *   而真实流程里失败信号会被上层吞成「没搜到书」。
 *
 * 三样东西全部复用既有实现，本文件不重复造轮子：
 *   rule/engine/AnalyzeUrl.ets    —— URL 模板求值 + HTTP 请求（含字符集/重试/限流）
 *   rule/engine/AnalyzeRule.ets   —— 规则求值（CSS/XPath/JSONPath/正则/@js）
 *   net/HttpClient / StrResponse  —— 响应对象（由 AnalyzeUrl.send 返回）
 */
import { AnalyzeRule } from '../rule/engine/AnalyzeRule';
import { DEBUG_JS_EVALUATOR } from '../rule/js/JsEvaluatorAdapter';
import { AnalyzeUrl, AnalyzeUrlParams } from '../rule/engine/AnalyzeUrl';
import { StrResponse } from '../net/HttpClient';
import { BookSource, SearchRule } from '../core/BookSource';
import { RssSource } from '../core/RssSource';

/** 一步执行结果 */
export class DebugStep {
  /** 步骤名 */
  title: string = '';
  ok: boolean = false;
  /** 一行摘要（URL / 状态码 / 规则数…） */
  summary: string = '';
  /** 详细内容（可选展开） */
  detail: string = '';
  elapsedMs: number = 0;

  constructor(title: string, ok: boolean, summary: string, detail: string, elapsedMs: number) {
    this.title = title;
    this.ok = ok;
    this.summary = summary;
    this.detail = detail;
    this.elapsedMs = elapsedMs;
  }
}

/** 单条规则的求值结果 */
export class RuleOutcome {
  /** 字段名（书名 / 作者 / 封面…） */
  fieldName: string = '';
  /** 规则原文 */
  rule: string = '';
  ok: boolean = false;
  /** 结果文本（列表用换行连接，过长截断） */
  value: string = '';
  error: string = '';

  constructor(fieldName: string, rule: string) {
    this.fieldName = fieldName;
    this.rule = rule;
  }

  /** 是否为空结果（规则能跑但没取到东西 —— 调试最常查的就是这个） */
  isEmpty(): boolean {
    return this.ok && this.value.length === 0;
  }
}

/** 一次完整调试的产出 */
export class DebugReport {
  steps: DebugStep[] = [];
  outcomes: RuleOutcome[] = [];
  /** 原始响应体（供「查看原始 HTML」） */
  rawBody: string = '';
  /** 解析器的全局警告（AnalyzeRule.getWarnings） */
  warnings: string[] = [];
  /** 致命错误（到此为止，后面的步骤没跑） */
  fatal: string = '';

  /** 成功取到值的规则数 / 总数 */
  filledCount(): number {
    let n: number = 0;
    for (let i = 0; i < this.outcomes.length; i++) {
      if (this.outcomes[i].ok && this.outcomes[i].value.length > 0) {
        n++;
      }
    }
    return n;
  }

  /** 总耗时 */
  totalMs(): number {
    let t: number = 0;
    for (let i = 0; i < this.steps.length; i++) {
      t += this.steps[i].elapsedMs;
    }
    return t;
  }
}

/** 结果值最大展示长度（超过截断，避免一屏塞不下） */
const MAX_VALUE_LEN: number = 240;

function clip(s: string): string {
  const one: string = s.replace(/\r/g, '');
  return one.length > MAX_VALUE_LEN ? `${one.substring(0, MAX_VALUE_LEN)}…` : one;
}

export class SourceDebugViewModel {
  /**
   * 书源调试：生成搜索 URL → 请求 → 对搜索规则逐条求值。
   *
   * 求值顺序与手册一致：先拿 bookList 定位书列表，再在列表上下文里取每个字段。
   * 但为了「单条规则也能单独看」，这里对每个字段都用完整规则（bookList + '@' + 字段）
   * 独立求值 —— 与真实搜索等价，且失败时能一眼看出是哪一段断了。
   */
  static async debugBookSource(source: BookSource, keyword: string): Promise<DebugReport> {
    const report = new DebugReport();
    const kw: string = keyword.trim();
    if (kw.length === 0) {
      report.fatal = '请先输入搜索关键词';
      return report;
    }
    if (source.searchUrl.trim().length === 0) {
      report.fatal = '该书源没有配置搜索地址（searchUrl），无法调试搜索';
      return report;
    }

    // ── Step 1：生成搜索 URL ──
    const t0: number = Date.now();
    let finalUrl: string = '';
    try {
      const params: AnalyzeUrlParams = {
        key: kw,
        page: 1,
        baseUrl: source.bookSourceUrl
      };
      const au = new AnalyzeUrl(source.searchUrl, params);
      finalUrl = au.getRequestUrl();
      const ms: number = Date.now() - t0;
      if (finalUrl.length === 0) {
        report.steps.push(new DebugStep('生成搜索 URL', false, '结果为空', `规则：${source.searchUrl}`, ms));
        report.fatal = 'URL 规则求值结果为空';
        return report;
      }
      report.steps.push(new DebugStep('生成搜索 URL', true, finalUrl, `规则：${source.searchUrl}`, ms));
    } catch (raw) {
      const msg: string = raw instanceof Error ? raw.message : String(raw);
      report.steps.push(new DebugStep('生成搜索 URL', false, msg, `规则：${source.searchUrl}`, Date.now() - t0));
      report.fatal = `URL 求值抛错：${msg}`;
      return report;
    }

    // ── Step 2：发请求 ──
    const t1: number = Date.now();
    let body: string = '';
    try {
      const params: AnalyzeUrlParams = {
        key: kw,
        page: 1,
        baseUrl: source.bookSourceUrl
      };
      const au = new AnalyzeUrl(source.searchUrl, params);
      const resp: StrResponse = await au.send();
      const ms: number = Date.now() - t1;
      body = resp.body;
      report.rawBody = body;
      const okFlag: boolean = resp.ok;
      const summary: string = okFlag
        ? `HTTP ${resp.code} · ${body.length} 字符 · ${resp.charset.length > 0 ? resp.charset : '未知编码'} · ${ms}ms`
        : `HTTP ${resp.code}${resp.error.length > 0 ? ' · ' + resp.error : ''}`;
      report.steps.push(new DebugStep('请求页面', okFlag, summary,
        `最终地址：${resp.finalUrl.length > 0 ? resp.finalUrl : finalUrl}`, ms));
      if (!okFlag) {
        report.fatal = `请求失败：HTTP ${resp.code}${resp.error.length > 0 ? ' · ' + resp.error : ''}`;
        return report;
      }
      if (body.trim().length === 0) {
        report.fatal = '响应体为空（可能需要登录、被反爬拦截，或站点返回了空页面）';
        return report;
      }
    } catch (raw) {
      const msg: string = raw instanceof Error ? raw.message : String(raw);
      report.steps.push(new DebugStep('请求页面', false, msg, '', Date.now() - t1));
      report.fatal = `请求抛错：${msg}`;
      return report;
    }

    // ── Step 3：逐条规则求值 ──
    const t2: number = Date.now();
    const engine = new AnalyzeRule(DEBUG_JS_EVALUATOR);
    try {
      engine.setContent(body, finalUrl);
    } catch (raw) {
      const msg: string = raw instanceof Error ? raw.message : String(raw);
      report.steps.push(new DebugStep('解析页面', false, msg, '', Date.now() - t2));
      report.fatal = `HTML 解析失败：${msg}`;
      return report;
    }

    const rs: SearchRule = source.ruleSearch;
    // bookList 单独先看：它取不到的话后面所有字段都注定为空
    const listOutcome = new RuleOutcome('书籍列表容器', rs.bookList);
    await SourceDebugViewModel.evalString(engine, rs.bookList, '', listOutcome);
    report.outcomes.push(listOutcome);

    const pairs: RuleOutcome[] = [
      new RuleOutcome('书名', rs.name),
      new RuleOutcome('作者', rs.author),
      new RuleOutcome('简介', rs.intro),
      new RuleOutcome('分类', rs.kind),
      new RuleOutcome('最新章节', rs.lastChapter),
      new RuleOutcome('更新时间', rs.updateTime),
      new RuleOutcome('书籍链接', rs.bookUrl),
      new RuleOutcome('封面链接', rs.coverUrl),
      new RuleOutcome('字数', rs.wordCount)
    ];
    for (let i = 0; i < pairs.length; i++) {
      // 与真实搜索同口径：列表规则 + '@' + 字段规则
      const full: string = rs.bookList.trim().length > 0 && pairs[i].rule.trim().length > 0
        ? `${rs.bookList}@${pairs[i].rule}`
        : pairs[i].rule;
      await SourceDebugViewModel.evalString(engine, full, '', pairs[i]);
      report.outcomes.push(pairs[i]);
    }

    report.warnings = engine.getWarnings();
    const ms2: number = Date.now() - t2;
    const filled: number = report.filledCount();
    report.steps.push(new DebugStep('规则求值', filled > 1,
      `${filled} / ${report.outcomes.length} 条规则取到值`, '', ms2));
    return report;
  }

  /**
   * 订阅源调试：生成文章列表 URL → 请求 → 对订阅规则逐条求值。
   *
   * 订阅源的入口 URL 有三种可能（singleUrl / sortUrl / searchUrl），按优先级挑一个；
   * 用户也可以直接手填 URL 覆盖。
   */
  static async debugRssSource(source: RssSource, manualUrl: string): Promise<DebugReport> {
    const report = new DebugReport();
    let entry: string = manualUrl.trim();
    if (entry.length === 0) {
      if (source.singleUrl && source.sortUrl.trim().length > 0) {
        entry = source.sortUrl;
      } else if (source.sortUrl.trim().length > 0) {
        entry = source.sortUrl;
      } else if (source.sourceUrl.trim().length > 0) {
        entry = source.sourceUrl;
      }
    }
    if (entry.length === 0) {
      report.fatal = '没有可用的入口地址：订阅源未配置分类地址（sortUrl），也没手填 URL';
      return report;
    }

    const t0: number = Date.now();
    let finalUrl: string = entry;
    try {
      const params: AnalyzeUrlParams = {
        baseUrl: source.sourceUrl
      };
      const au = new AnalyzeUrl(entry, params);
      finalUrl = au.getRequestUrl();
      report.steps.push(new DebugStep('生成入口 URL', finalUrl.length > 0,
        finalUrl, `规则：${entry}`, Date.now() - t0));
      if (finalUrl.length === 0) {
        report.fatal = 'URL 求值结果为空';
        return report;
      }
    } catch (raw) {
      const msg: string = raw instanceof Error ? raw.message : String(raw);
      report.steps.push(new DebugStep('生成入口 URL', false, msg, `规则：${entry}`, Date.now() - t0));
      report.fatal = `URL 求值抛错：${msg}`;
      return report;
    }

    // ── 请求 ──
    const t1: number = Date.now();
    let body: string = '';
    try {
      const params: AnalyzeUrlParams = {
        baseUrl: source.sourceUrl
      };
      const au = new AnalyzeUrl(finalUrl, params);
      const resp: StrResponse = await au.send();
      const ms: number = Date.now() - t1;
      body = resp.body;
      report.rawBody = body;
      report.steps.push(new DebugStep('请求页面', resp.ok,
        resp.ok
          ? `HTTP ${resp.code} · ${body.length} 字符 · ${resp.charset.length > 0 ? resp.charset : '未知编码'} · ${ms}ms`
          : `HTTP ${resp.code}${resp.error.length > 0 ? ' · ' + resp.error : ''}`,
        `最终地址：${resp.finalUrl.length > 0 ? resp.finalUrl : finalUrl}`, ms));
      if (!resp.ok) {
        report.fatal = `请求失败：HTTP ${resp.code}`;
        return report;
      }
      if (body.trim().length === 0) {
        report.fatal = '响应体为空';
        return report;
      }
    } catch (raw) {
      const msg: string = raw instanceof Error ? raw.message : String(raw);
      report.steps.push(new DebugStep('请求页面', false, msg, '', Date.now() - t1));
      report.fatal = `请求抛错：${msg}`;
      return report;
    }

    // ── 规则求值 ──
    const t2: number = Date.now();
    const engine = new AnalyzeRule(DEBUG_JS_EVALUATOR);
    try {
      engine.setContent(body, finalUrl);
    } catch (raw) {
      const msg: string = raw instanceof Error ? raw.message : String(raw);
      report.steps.push(new DebugStep('解析页面', false, msg, '', Date.now() - t2));
      report.fatal = `HTML 解析失败：${msg}`;
      return report;
    }

    const listOutcome = new RuleOutcome('文章列表容器', source.ruleArticles);
    await SourceDebugViewModel.evalString(engine, source.ruleArticles, '', listOutcome);
    report.outcomes.push(listOutcome);

    const pairs: RuleOutcome[] = [
      new RuleOutcome('标题', source.ruleTitle),
      new RuleOutcome('链接', source.ruleLink),
      new RuleOutcome('发布时间', source.rulePubDate),
      new RuleOutcome('描述', source.ruleDescription),
      new RuleOutcome('图片', source.ruleImage),
      new RuleOutcome('下一页', source.ruleNextPage)
    ];
    for (let i = 0; i < pairs.length; i++) {
      const full: string = source.ruleArticles.trim().length > 0 && pairs[i].rule.trim().length > 0
        ? `${source.ruleArticles}@${pairs[i].rule}`
        : pairs[i].rule;
      await SourceDebugViewModel.evalString(engine, full, '', pairs[i]);
      report.outcomes.push(pairs[i]);
    }
    // 正文规则单独（它在详情页上下文，不是列表上下文）
    const contentOutcome = new RuleOutcome('正文（详情页上下文）', source.ruleContent);
    await SourceDebugViewModel.evalString(engine, source.ruleContent, '', contentOutcome);
    report.outcomes.push(contentOutcome);

    report.warnings = engine.getWarnings();
    const filled: number = report.filledCount();
    report.steps.push(new DebugStep('规则求值', filled > 1,
      `${filled} / ${report.outcomes.length} 条规则取到值`, '', Date.now() - t2));
    return report;
  }

  /** 单条规则求值（内部用；规则为空直接标记跳过） */
  /**
   * 单条规则求值。
   *
   * 用 `getStringAsync` 而不是 `getString`：规则里可能带 `java.webView` 族，
   * 同步求值只会抛「需要异步」然后整条被记成失败 —— 而书源在真实搜索里是好的，
   * 调试页却报错，会让人以为书源坏了。
   */
  private static async evalString(engine: AnalyzeRule, rule: string, ctx: string,
    out: RuleOutcome): Promise<void> {
    if (rule.trim().length === 0) {
      out.ok = false;
      out.error = '未配置该规则';
      return;
    }
    try {
      const v: string = await engine.getStringAsync(rule, null);
      out.ok = true;
      out.value = clip(v !== null && v !== undefined ? v : '');
    } catch (raw) {
      out.ok = false;
      out.error = raw instanceof Error ? raw.message : String(raw);
    }
  }
}
