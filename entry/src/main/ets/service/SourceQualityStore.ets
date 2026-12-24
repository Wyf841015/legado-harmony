/**
 * 书源搜索质量统计与调度（纯逻辑，Node 可测）。
 *
 * 记录每个书源在搜索中的成功 / 无结果 / 失败与耗时，按成功率、平均耗时、
 * 连续失败计算 0~100 质量分：
 *   · 书源列表/搜索排序仍以用户权重为第一优先；
 *   · 权重相同时，有历史统计的源按质量分高者为先；
 *   · 连续失败 >= 3 的源排到同权重末尾（软熔断，仍会执行，避免误杀已恢复的源）。
 *
 * 持久化走 PrefsSettingsStore 的 preferences 缓存；测试 / 未初始化 prefs 时
 * 自动退化为内存统计，不抛错、不污染其它测试。
 */
import { BookSource } from '../core/BookSource';
import { JsonUtils } from '../utils/JsonUtils';
import { StringUtils } from '../utils/StringUtils';
import { PrefsSettingsStore } from '../utils/PrefsSettingsStore';

export const SOURCE_QUALITY_PREF_KEY: string = 'source.search.quality.v1';

export const QUALITY_OUTCOME_SUCCESS: number = 1;
export const QUALITY_OUTCOME_EMPTY: number = 2;
export const QUALITY_OUTCOME_FAILED: number = 3;

/** 连续失败达到该次数后把该源排到同权重末尾（软熔断） */
export const SOURCE_DEFER_FAILURE_THRESHOLD: number = 3;
/** 至少有这么多条历史后才参与质量排序，避免第一次偶发结果就重排全部书源 */
export const SOURCE_QUALITY_MIN_SAMPLES: number = 2;

export class SourceQualityRecord {
  sourceUrl: string = '';
  attempts: number = 0;
  successes: number = 0;
  empties: number = 0;
  failures: number = 0;
  consecutiveFailures: number = 0;
  totalElapsedMs: number = 0;
  lastAt: number = 0;

  toObject(): Record<string, ESObject> {
    const out: Record<string, ESObject> = {
      'sourceUrl': this.sourceUrl,
      'attempts': this.attempts,
      'successes': this.successes,
      'empties': this.empties,
      'failures': this.failures,
      'consecutiveFailures': this.consecutiveFailures,
      'totalElapsedMs': this.totalElapsedMs,
      'lastAt': this.lastAt
    };
    return out;
  }

  static fromObject(obj: Record<string, ESObject>): SourceQualityRecord {
    const rec = new SourceQualityRecord();
    rec.sourceUrl = JsonUtils.getString(obj, 'sourceUrl', '');
    rec.attempts = Math.max(0, JsonUtils.getInt(obj, 'attempts', 0));
    rec.successes = Math.max(0, JsonUtils.getInt(obj, 'successes', 0));
    rec.empties = Math.max(0, JsonUtils.getInt(obj, 'empties', 0));
    rec.failures = Math.max(0, JsonUtils.getInt(obj, 'failures', 0));
    rec.consecutiveFailures = Math.max(0, JsonUtils.getInt(obj, 'consecutiveFailures', 0));
    rec.totalElapsedMs = Math.max(0, JsonUtils.getInt(obj, 'totalElapsedMs', 0));
    rec.lastAt = Math.max(0, JsonUtils.getInt(obj, 'lastAt', 0));
    return rec;
  }
}

export class SourceQualityStore {
  private records: Map<string, SourceQualityRecord> = new Map<string, SourceQualityRecord>();

  /** 从 preferences 读取历史统计；未初始化 / 无数据返回空 store */
  static load(): SourceQualityStore {
    const store = new SourceQualityStore();
    if (!PrefsSettingsStore.isReady()) {
      return store;
    }
    try {
      const prefs = new PrefsSettingsStore();
      const text: string = prefs.readString(SOURCE_QUALITY_PREF_KEY);
      if (text.length === 0) {
        return store;
      }
      const arr: ESObject[] | null = JsonUtils.parseArray(text);
      if (arr === null) {
        return store;
      }
      for (let i = 0; i < arr.length; i++) {
        const item: ESObject = arr[i];
        if (!JsonUtils.isPlainObject(item)) {
          continue;
        }
        const rec: SourceQualityRecord =
          SourceQualityRecord.fromObject(item as Record<string, ESObject>);
        if (rec.sourceUrl.length > 0) {
          store.records.set(rec.sourceUrl, rec);
        }
      }
    } catch (e) {
      // 坏数据不应阻断搜索，退回空统计
    }
    return store;
  }

  get(sourceUrl: string): SourceQualityRecord | null {
    const rec: SourceQualityRecord | undefined = this.records.get(sourceUrl);
    return rec !== undefined ? rec : null;
  }

  /** 全部统计记录（供设置页展示与重置） */
  allRecords(): SourceQualityRecord[] {
    const out: SourceQualityRecord[] = [];
    this.records.forEach((rec: SourceQualityRecord): void => {
      out.push(rec);
    });
    return out;
  }

  /** 清空统计并同步落盘；不改动任何书源本身 */
  clear(): void {
    this.records.clear();
    this.save();
  }

  hasHistory(sourceUrl: string): boolean {
    const rec: SourceQualityRecord | null = this.get(sourceUrl);
    return rec !== null && rec.attempts > 0;
  }

  /** 有足够样本且连续失败达到阈值 → 同权重内排到最后 */
  shouldDefer(sourceUrl: string): boolean {
    const rec: SourceQualityRecord | null = this.get(sourceUrl);
    if (rec === null) {
      return false;
    }
    return rec.consecutiveFailures >= SOURCE_DEFER_FAILURE_THRESHOLD;
  }

  /** 质量分 0~100；无记录按中性 50 分 */
  scoreFor(sourceUrl: string): number {
    const rec: SourceQualityRecord | null = this.get(sourceUrl);
    if (rec === null || rec.attempts <= 0) {
      return 50;
    }
    // 无结果不算失败（可能只是没这本书），但权重低于真正搜到书
    const effectiveSuccess: number = rec.successes + rec.empties * 0.5;
    const successRate: number = effectiveSuccess / rec.attempts;
    const avgElapsed: number = rec.totalElapsedMs / rec.attempts;
    const latencyPenalty: number = Math.min(30, avgElapsed / 300);
    const failurePenalty: number = Math.min(45, rec.consecutiveFailures * 15);
    let score: number = Math.round(100 * successRate - latencyPenalty - failurePenalty);
    if (score < 0) {
      score = 0;
    }
    if (score > 100) {
      score = 100;
    }
    return score;
  }

  /**
   * 记录一次搜索终态。
   * 注意：取消 / 暂停退回的源不调用本方法；只统计真实请求结果。
   */
  recordOutcome(sourceUrl: string, outcome: number, elapsedMs: number, nowMs: number = Date.now()): SourceQualityRecord {
    let rec: SourceQualityRecord | undefined = this.records.get(sourceUrl);
    if (rec === undefined) {
      rec = new SourceQualityRecord();
      rec.sourceUrl = sourceUrl;
      this.records.set(sourceUrl, rec);
    }
    rec.attempts = rec.attempts + 1;
    rec.totalElapsedMs = rec.totalElapsedMs + (elapsedMs > 0 ? Math.round(elapsedMs) : 0);
    rec.lastAt = nowMs;
    if (outcome === QUALITY_OUTCOME_SUCCESS) {
      rec.successes = rec.successes + 1;
      rec.consecutiveFailures = 0;
    } else if (outcome === QUALITY_OUTCOME_EMPTY) {
      rec.empties = rec.empties + 1;
      rec.consecutiveFailures = 0;
    } else {
      rec.failures = rec.failures + 1;
      rec.consecutiveFailures = rec.consecutiveFailures + 1;
    }
    return rec;
  }

  /** 写回 preferences；未初始化 prefs 时只保留内存，不影响本次搜索结果 */
  save(): void {
    if (!PrefsSettingsStore.isReady()) {
      return;
    }
    try {
      const arr: ESObject[] = [];
      this.records.forEach((rec: SourceQualityRecord): void => {
        arr.push(rec.toObject() as ESObject);
      });
      const prefs = new PrefsSettingsStore();
      prefs.writeString(SOURCE_QUALITY_PREF_KEY, JsonUtils.stringify(arr));
    } catch (e) {
      // 统计落盘失败不能影响搜索
    }
  }
}

/**
 * 带质量加权的书源顺序。
 * 权重始终第一优先；同权重时：
 *   1. 连续失败 >= 3 的源排到后面；
 *   2. 有 >= 2 条历史样本的源按质量分降序；
 *   3. 都没有/相同则沿用 customOrder + 名称（与 compareSourceOrder 一致）。
 */
export function compareSourcesByQuality(a: BookSource, b: BookSource,
  store: SourceQualityStore): number {
  let diff: number = b.weight - a.weight;
  if (diff === 0) {
    const aReliable: boolean = store.hasHistory(a.bookSourceUrl)
      && (store.get(a.bookSourceUrl) as SourceQualityRecord).attempts >= SOURCE_QUALITY_MIN_SAMPLES;
    const bReliable: boolean = store.hasHistory(b.bookSourceUrl)
      && (store.get(b.bookSourceUrl) as SourceQualityRecord).attempts >= SOURCE_QUALITY_MIN_SAMPLES;
    if (aReliable || bReliable) {
      const aDefer: boolean = store.shouldDefer(a.bookSourceUrl);
      const bDefer: boolean = store.shouldDefer(b.bookSourceUrl);
      if (aDefer !== bDefer) {
        diff = aDefer ? 1 : -1;
      }
      if (diff === 0) {
        const qa: number = store.scoreFor(a.bookSourceUrl);
        const qb: number = store.scoreFor(b.bookSourceUrl);
        if (qa !== qb) {
          diff = qb - qa;
        }
      }
    }
  }
  if (diff === 0) {
    diff = a.customOrder - b.customOrder;
  }
  if (diff === 0) {
    diff = StringUtils.cnCompare(a.bookSourceName, b.bookSourceName);
  }
  return diff;
}
