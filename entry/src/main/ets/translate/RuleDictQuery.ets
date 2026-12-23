/**
 * 字典规则的网络实现：DictRule → 真实请求 → 词条
 *
 * 迁移自 legado:
 *   · app/src/main/java/io/legado/app/model/analyzeRule/AnalyzeUrl.kt（urlRule 展开成请求）
 *   · app/src/main/java/io/legado/app/model/analyzeRule/AnalyzeRule.kt 的 getString(showRule)
 *   · DictRule.kt：`suspend fun search(word)` 的实现体 ——
 *     `if (showRule.isBlank()) return body else AnalyzeRule().getString(showRule)`
 *
 * 为什么单独一个文件：
 *   DictLookup.ets 里全是纯逻辑（取词、优先级、合并），它必须在 Node 里能转译求值；
 *   一旦让它 import AnalyzeUrl（进而 import net/HttpClient 与 @kit.NetworkKit），
 *   断言就跑不起来了。所以「IO 适配」与「纯逻辑」分文件：本文件是唯一碰网络的那一半。
 *
 * 差异：
 *   · OkHttp → net/HttpClient（限流 / 重试 / 字符集识别都在那层）
 *   · 上游没有 JsEvaluator 时直接崩；这里 AnalyzeUrl/AnalyzeRule 拿 null jsBridge，
 *     JS 段跳过并记 warning（URL 规则里含 @js 的字典会退化成「请求空 URL → 报错」，
 *     错误信息进 DictResult.errors，不会崩 UI）。要支持 @js 字典，由调用方注入 JsEngine。
 */

import { HttpClient, StrResponse } from '../net/HttpClient';
import { AnalyzeRule } from '../rule/engine/AnalyzeRule';
import { AnalyzeUrl, AnalyzeUrlParams } from '../rule/engine/AnalyzeUrl';
import { DictRule } from '../core/DictRule';
import { DictEntry, DictLookup, DictQueryProvider } from './DictLookup';
import { LOCAL_DICT_PREFIX, LocalDictionaryStore, localDictIdFromUrl } from './LocalDictionaryStore';
import { SHARED_JS_EVALUATOR } from '../rule/js/JsEvaluatorAdapter';

/** 字典请求的读超时（ms）：查词是交互动作，不能像下载正文那样等 60 秒 */
export const DICT_READ_TIMEOUT_MS: number = 8000;

/** 字典请求的连接超时（ms） */
export const DICT_CONNECT_TIMEOUT_MS: number = 6000;

/**
 * 用 AnalyzeUrl（组请求）+ AnalyzeRule（跑 showRule）实现的字典查询器。
 *
 * 用法：
 *   const lookup = new DictLookup(new RuleDictQuery());
 */
export class RuleDictQuery implements DictQueryProvider {

  /** 限流桶 key（同一字典共用一个桶；空串让 HttpClient 按二级域名分桶） */
  private limiterKey: string;

  constructor(limiterKey: string = '') {
    this.limiterKey = limiterKey;
  }

  async query(word: string, rule: DictRule): Promise<DictEntry[]> {
    const keyword: string = word.trim();
    if (keyword.length === 0) {
      return [];
    }
    if (rule.urlRule.trim().length === 0) {
      throw new Error('字典「' + rule.name + '」没有取词 URL 规则');
    }
    // 本地词典：urlRule = local://<id>，不联网，直接读 filesDir/local_dicts/<id>
    if (rule.urlRule.trim().startsWith(LOCAL_DICT_PREFIX)) {
      const localId: string = localDictIdFromUrl(rule.urlRule);
      return await LocalDictionaryStore.query(localId, keyword, rule.name, rule.sortNumber);
    }
    const params: AnalyzeUrlParams = {
      key: keyword,
      page: 1,
      connectTimeout: DICT_CONNECT_TIMEOUT_MS,
      readTimeout: DICT_READ_TIMEOUT_MS,
      limiterKey: this.limiterKey.length > 0 ? this.limiterKey : ('dict:' + rule.name),
      // 字典规则也可能带 @js（URL 里拼签名、正文里清洗），不注入会被整段跳过
      jsEvaluator: SHARED_JS_EVALUATOR,
    };
    const analyzeUrl: AnalyzeUrl = new AnalyzeUrl(rule.urlRule, params);
    analyzeUrl.parse();
    const resp: StrResponse = await analyzeUrl.send();
    if (!resp.ok) {
      throw new Error('HTTP ' + resp.code + (resp.error.length > 0 ? ' ' + resp.error : '（取词失败）'));
    }
    const body: string = resp.body;
    if (body.trim().length === 0) {
      return [];
    }
    // showRule 为空 = 直接用响应体（对齐上游 `showRule.isBlank()` 分支）
    if (rule.useBodyAsResult()) {
      return DictLookup.parseBodyEntries(rule.name, rule.sortNumber, body);
    }
    const analyzer: AnalyzeRule = new AnalyzeRule(SHARED_JS_EVALUATOR);
    analyzer.setRuleName(rule.name);
    analyzer.setContent(body, resp.finalUrl.length > 0 ? resp.finalUrl : analyzeUrl.getRequestUrl());
    const extracted: string = analyzer.getString(rule.showRule);
    if (extracted === undefined || extracted === null || extracted.trim().length === 0) {
      return [];
    }
    return DictLookup.parseBodyEntries(rule.name, rule.sortNumber, extracted);
  }

  /** 直接取一次正文（调试/预览字典规则时用；不走 AnalyzeRule） */
  static async fetchBody(url: string): Promise<StrResponse> {
    return await HttpClient.get(url);
  }
}
