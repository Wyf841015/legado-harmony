/**
 * 规则订阅拉取（书源 / 订阅源 / 替换规则 / 自动识别）+ 自动更新调度。
 *
 * 页面手动点「拉取」和后台「自动更新」共用同一套逻辑：HttpClient 拉文本 → 按类型合并入库 → 标记更新时间。
 * 自动更新在应用前台触发（EntryAbility.onForeground）：只处理 autoUpdate=true 且距上次更新 >= 24h 的订阅。
 */
import { relationalStore } from '@kit.ArkData';
import { HttpClient, StrResponse } from '../net/HttpClient';
import { ReplaceRuleDao, ReplaceRuleRow } from '../data/dao/ReplaceRuleDao';
import { ReplaceRule } from '../core/ReplaceRule';
import { RuleSubDao } from '../data/dao/RssExtraDaos';
import { BookSourceDao } from '../data/dao/BookSourceDao';
import { RssSourceDao } from '../data/dao/RssSourceDao';
import { RuleSub, RULE_SUB_TYPE_BOOK_SOURCE, RULE_SUB_TYPE_RSS_SOURCE,
  RULE_SUB_TYPE_REPLACE_RULE, RULE_SUB_TYPE_AUTO } from '../core/RuleSub';
import { importWithMerge, BookSourceMergeMode, BookSourceMergeResult } from '../backup/BookSourceIO';
import { parseRssSources, RssSourceParseResult } from '../backup/RssSourceIO';
import { RssSource } from '../core/RssSource';

const AUTO_UPDATE_INTERVAL_MS: number = 24 * 60 * 60 * 1000;

export class RuleSubPullResult {
  ok: boolean = false;
  message: string = '';
}

function parseReplaceRules(body: string): ReplaceRule[] {
  const out: ReplaceRule[] = [];
  const text: string = body.trim();
  if (text.length === 0) {
    return out;
  }
  const items: string[] = [];
  try {
    if (text.startsWith('[')) {
      const arr: Record<string, ESObject>[] = JSON.parse(text) as Record<string, ESObject>[];
      for (let i = 0; i < arr.length; i++) {
        items.push(JSON.stringify(arr[i]));
      }
    } else {
      const obj: Record<string, ESObject> = JSON.parse(text) as Record<string, ESObject>;
      const wrapped: ESObject = obj.replaceRules;
      if (Array.isArray(wrapped)) {
        const arr = wrapped as Record<string, ESObject>[];
        for (let i = 0; i < arr.length; i++) {
          items.push(JSON.stringify(arr[i]));
        }
      } else {
        items.push(JSON.stringify(obj));
      }
    }
  } catch (e) {
    return out;
  }
  for (let i = 0; i < items.length; i++) {
    const rule: ReplaceRule | null = ReplaceRule.replaceRuleFromJson(items[i]);
    if (rule !== null) {
      out.push(rule);
    }
  }
  return out;
}

function toReplaceRuleRow(src: ReplaceRule): ReplaceRuleRow {
  const row: ReplaceRuleRow = new ReplaceRuleRow();
  row.id = 0;
  row.name = src.name;
  row.group = src.group;
  row.pattern = src.pattern;
  row.replacement = src.replacement;
  row.scope = src.scope;
  row.scopeTitle = src.scopeTitle;
  row.scopeContent = src.scopeContent;
  row.excludeScope = src.excludeScope;
  row.isEnabled = src.isEnabled;
  row.isRegex = src.isRegex;
  row.timeoutMillisecond = src.timeoutMillisecond;
  row.sortOrder = src.sortOrder;
  return row;
}

export class RuleSubPuller {
  private static running: boolean = false;

  /** 拉取一个规则订阅并合并入库（永不 reject，失败放在 result.message） */
  static async pull(store: relationalStore.RdbStore, r: RuleSub): Promise<RuleSubPullResult> {
    const result: RuleSubPullResult = new RuleSubPullResult();
    try {
      const resp: StrResponse = await HttpClient.get(r.url);
      if (!resp.ok) {
        result.message = resp.code === 0 ? `拉取失败：${resp.error}` : `HTTP ${resp.code}`;
        return result;
      }
      const body: string = resp.body;
      if (body.length === 0) {
        result.message = '响应内容为空';
        return result;
      }

      if (r.type === RULE_SUB_TYPE_REPLACE_RULE) {
        const parsed: ReplaceRule[] = parseReplaceRules(body);
        if (parsed.length === 0) {
          result.message = '没有解析到替换规则（期望 JSON 数组，字段见替换净化页）';
          return result;
        }
        const ruleDao: ReplaceRuleDao = new ReplaceRuleDao(store);
        let added: number = 0;
        for (let i = 0; i < parsed.length; i++) {
          const rule: ReplaceRule = parsed[i];
          if (rule.name.length === 0 || rule.pattern.length === 0) {
            continue;
          }
          await ruleDao.insert(toReplaceRuleRow(rule));
          added++;
        }
        await new RuleSubDao(store).markUpdated(r.id, Date.now());
        result.ok = true;
        result.message = `已导入替换规则 ${added} 条`;
        return result;
      }

      let asBookSource: boolean = r.type === RULE_SUB_TYPE_BOOK_SOURCE;
      let asRss: boolean = r.type === RULE_SUB_TYPE_RSS_SOURCE;
      if (r.type === RULE_SUB_TYPE_AUTO) {
        const probe: string = body.length > 200000 ? body.substring(0, 200000) : body;
        const hasBook: boolean = probe.indexOf('"bookSourceUrl"') >= 0
          || probe.indexOf('"ruleSearch"') >= 0;
        const hasRss: boolean = probe.indexOf('"ruleArticles"') >= 0
          || probe.indexOf('"sourceName"') >= 0;
        asRss = hasRss && !hasBook;
        asBookSource = hasBook || (!hasRss && !hasBook);
      }

      let summary: string = '';
      if (asBookSource) {
        const resultMerge: BookSourceMergeResult =
          await importWithMerge(new BookSourceDao(store), body, BookSourceMergeMode.OVERWRITE);
        summary = `书源 新增 ${resultMerge.inserted} / 覆盖 ${resultMerge.updated} / 跳过 ${resultMerge.skipped}`;
      } else if (asRss) {
        const parsed: RssSourceParseResult = parseRssSources(body);
        if (parsed.isEmpty()) {
          result.message = '没有解析到订阅源';
          return result;
        }
        const rssDao: RssSourceDao = new RssSourceDao(store);
        let added: number = 0;
        let updated: number = 0;
        for (let i = 0; i < parsed.sources.length; i++) {
          const src: RssSource = parsed.sources[i];
          const exists: boolean = await rssDao.has(src.sourceUrl);
          await rssDao.insert(src);
          if (exists) {
            updated++;
          } else {
            added++;
          }
        }
        summary = `订阅源 新增 ${added} / 覆盖 ${updated}`;
      } else {
        result.message = '数据层未就绪';
        return result;
      }

      await new RuleSubDao(store).markUpdated(r.id, Date.now());
      result.ok = true;
      result.message = `已更新：${summary}`;
      return result;
    } catch (raw) {
      result.message = `拉取失败：${raw instanceof Error ? raw.message : String(raw)}`;
      return result;
    }
  }

  /** 前台触发：只跑开启自动更新且已过期的订阅；同一时刻只允许一轮 */
  static async runAutoUpdateIfDue(store: relationalStore.RdbStore): Promise<number> {
    if (RuleSubPuller.running) {
      return 0;
    }
    RuleSubPuller.running = true;
    let count: number = 0;
    try {
      const dao: RuleSubDao = new RuleSubDao(store);
      const subs: RuleSub[] = await dao.all();
      const now: number = Date.now();
      for (let i = 0; i < subs.length; i++) {
        const r: RuleSub = subs[i];
        if (!r.autoUpdate) {
          continue;
        }
        if (!r.isStale(now, AUTO_UPDATE_INTERVAL_MS)) {
          continue;
        }
        const result: RuleSubPullResult = await RuleSubPuller.pull(store, r);
        if (result.ok) {
          count++;
        }
      }
    } catch (raw) {
      console.warn('[RuleSubAutoUpdater] 自动更新失败: ' + `${raw}`);
    } finally {
      RuleSubPuller.running = false;
    }
    return count;
  }
}
