/**
 * 书源仓储层 —— 增删改查、按分组/启用状态查、JSON 导入导出、权重与手动排序
 *
 * 迁移自 legado:
 *   · data/repository/BookSourceRepository.kt（查询、启用开关、置顶置底、分组更新、校验结果回写）
 *   · help/source/SourceHelp.kt 的删除/导入导出编排（本层只保留 JSON 序列化与落库，
 *     文件读写留给 UI/工具层 —— 仓储层不碰 FileUtils）
 *
 * 差异：
 *   · SQL 全部在 data/dao/BookSourceDao.ets，本层不写 SQL；多语句动作包连接级事务
 *   · Kotlin Flow<List<BookSourcePart>> → Promise<BookSourcePartRow[]>（一次性快照）
 *   · Kotlin `vararg` 的 update/insert/delete → ArkTS 可变参数方法（语法一致，调用传单个即可）
 *   · 源 JSON 的键名与 legado 导出的字段名完全一致（bookSourceUrl / ruleSearch …），
 *     好处是能和桌面端 legado 互导；**但 6 个规则字段的形态有差异**：
 *     legado 导出的是嵌套 JSON 对象，这里导出时同样写成嵌套对象（由 core 的
 *     xxxRuleToJson 生成后再解析成对象）；导入时对象和字符串两种写法都接受，
 *     字符串按规则 JSON 原文处理 —— 兼容旧版备份与手写配置。
 *   · 权重排序（weight）在 legado 里是 SQL 的 ORDER BY，这里改成内存排序：
 *     书源总量是「百级」，读全表再排比维护一堆专用查询更省事，也不把 SQL 漏到仓储层。
 */
import { relationalStore } from '@kit.ArkData';
import { DbProvider } from '../db/DbProvider';
import { runStoreTransaction } from '../db/StoreTransaction';
import {
  BookSourceDao,
  BookSourcePartRow,
  BOOK_SOURCE_PART_VIEW
} from '../dao/BookSourceDao';
import {
  BookSource,
  BOOK_SOURCE_TYPE_TEXT,
  BOOK_SOURCE_TYPE_VIDEO,
  DEFAULT_RESPOND_TIME,
  splitNotBlank,
  GROUP_SPLIT_REGEX
} from '../../core/BookSource';
import { JsonUtils } from '../../utils/JsonUtils';
import { StringUtils } from '../../utils/StringUtils';
import { SettingsBridge, KEY_STRICT_RULE_CHECK } from '../../utils/SettingsBridge';
import { validateBookSourceRules } from '../../rule/engine/RuleValidator';
import { DataChangeBus, DataChangeDomain } from '../../core/DataChangeBus';

/** SQLite 绑定参数上限（保守取值） */
export const SOURCE_MAX_BIND_PARAMETERS: number = 900;

/** 书源导出 JSON 的字段名（与 legado 导出格式一致，逐字段对齐 Kotlin 属性名） */
const SOURCE_JSON_KEYS: string[] = [
  'bookSourceUrl', 'bookSourceName', 'bookSourceGroup', 'bookSourceType',
  'bookUrlPattern', 'customOrder', 'enabled', 'enabledExplore',
  'loginCheckJs', 'coverDecodeJs', 'bookSourceComment', 'variableComment',
  'lastUpdateTime', 'respondTime', 'weight',
  'concurrentRate', 'loginUrl', 'loginUi', 'header', 'enabledCookieJar', 'jsLib',
  'exploreUrl', 'exploreScreen', 'ruleExplore', 'searchUrl', 'ruleSearch',
  'ruleBookInfo', 'ruleToc', 'ruleContent', 'ruleReview',
  'eventListener', 'customButton', 'homepageModules'
];

/** 一次导入的结果统计 */
export class SourceImportResult {
  /** 解析出的源总数 */
  total: number = 0;
  /** 新增条数 */
  inserted: number = 0;
  /** 覆盖更新条数 */
  updated: number = 0;
  /** 跳过条数（已存在且不允许覆盖 / 缺 url / 解析失败） */
  skipped: number = 0;
  /** 明细：被跳过的源与原因，供 UI 报告 */
  skippedReasons: string[] = [];

  /** 是否有源真的写进了库 */
  hasChanges(): boolean {
    return this.inserted > 0 || this.updated > 0;
  }

  /** 简报文本（UI toast 用） */
  summaryText(): string {
    return `共 ${this.total} 个书源：新增 ${this.inserted}，更新 ${this.updated}，跳过 ${this.skipped}`;
  }
}

/** 抽错误原因 */
function reasonOf(raw: ESObject): string {
  const e = raw as Error;
  if (e !== null && e !== undefined && e.message !== undefined && e.message.length > 0) {
    return e.message;
  }
  return `${raw}`;
}

/** 数组分块 */
function chunkOf<T>(list: T[], size: number): T[][] {
  const out: T[][] = [];
  let i = 0;
  while (i < list.length) {
    out.push(list.slice(i, i + size));
    i += size;
  }
  return out;
}

/** 规则字段取成 JSON 字符串：对象/数组原样再序列化，字符串当作规则 JSON 原文 */
function ruleJsonOf(obj: Record<string, ESObject>, name: string): string {
  const value: ESObject = obj[name];
  if (value === undefined || value === null) {
    return '';
  }
  const text: string = value as string;
  if (typeof text === 'string') {
    return text;
  }
  return JsonUtils.stringify(value);
}

/** 规则对象塞进导出结构（保留嵌套形态，与 legado 导出格式一致） */
function putRule(map: Record<string, ESObject>, name: string, ruleJson: string): void {
  if (ruleJson.length === 0) {
    map[name] = JsonUtils.parseObjectOrEmpty('{}');
    return;
  }
  map[name] = JsonUtils.parseObjectOrEmpty(ruleJson);
}

/** 书源分组串 → 去重后的分组名数组 */
function groupNamesOf(source: BookSource): string[] {
  return splitNotBlank(source.bookSourceGroup, GROUP_SPLIT_REGEX);
}

/**
 * 书源仓储。DAO 由注入的 RdbStore 构造；省掉注入可用 `BookSourceRepository.fromProvider()`。
 */
export class BookSourceRepository {

  private store: relationalStore.RdbStore;
  private sourceDao: BookSourceDao;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
    this.sourceDao = new BookSourceDao(store);
  }

  /** 用 DbProvider 已打开的库构造 */
  static fromProvider(): BookSourceRepository {
    try {
      return new BookSourceRepository(DbProvider.getStore());
    } catch (raw) {
      throw new Error('BookSourceRepository.fromProvider: ' + reasonOf(raw));
    }
  }

  /** 连接级事务（DAO 语句都走同一个 store） */
  private async runInTransaction(work: () => Promise<void>): Promise<void> {
    // 统一走共享事务守卫：可安全嵌套，不会二次 beginTransaction（P0-1）
    await runStoreTransaction(this.store, work);
  }

  /* ═══════════════════════ 单条查询 ═══════════════════════ */

  /** 按 url 取整条书源 */
  async getSource(sourceUrl: string): Promise<BookSource | null> {
    try {
      return await this.sourceDao.getBookSource(sourceUrl);
    } catch (raw) {
      throw new Error('BookSourceRepository.getSource: ' + reasonOf(raw));
    }
  }

  /** 按 url 取轻量投影（列表页用，不解析 6 个规则字段） */
  async getSourcePart(sourceUrl: string): Promise<BookSourcePartRow | null> {
    try {
      return await this.sourceDao.getBookSourcePart(sourceUrl);
    } catch (raw) {
      throw new Error('BookSourceRepository.getSourcePart: ' + reasonOf(raw));
    }
  }

  /** 库里是否已有该 url 的书源 */
  async hasSource(sourceUrl: string): Promise<boolean> {
    try {
      return await this.sourceDao.has(sourceUrl);
    } catch (raw) {
      throw new Error('BookSourceRepository.hasSource: ' + reasonOf(raw));
    }
  }

  /** 能「详见」加书（bookUrlPattern 非空）的书源 */
  async getAddBookSources(): Promise<BookSourcePartRow[]> {
    try {
      return await this.sourceDao.hasBookUrlPattern();
    } catch (raw) {
      throw new Error('BookSourceRepository.getAddBookSources: ' + reasonOf(raw));
    }
  }

  /** 按 baseUrl 找可用于「当前页加书」的书源 */
  async getSourceForAddBook(baseUrl: string): Promise<BookSource | null> {
    try {
      return await this.sourceDao.getBookSourceAddBook(baseUrl);
    } catch (raw) {
      throw new Error('BookSourceRepository.getSourceForAddBook: ' + reasonOf(raw));
    }
  }

  /* ═══════════════════════ 列表：全部 / 启用 / 分组 / 搜索 ═══════════════════════ */

  /** 全部书源（整条，规则字段已解析） */
  async getAllSources(): Promise<BookSource[]> {
    try {
      return await this.sourceDao.all();
    } catch (raw) {
      throw new Error('BookSourceRepository.getAllSources: ' + reasonOf(raw));
    }
  }

  /** 全部书源（轻量投影，列表页首选） */
  async getAllSourceParts(): Promise<BookSourcePartRow[]> {
    try {
      return await this.sourceDao.allPart();
    } catch (raw) {
      throw new Error('BookSourceRepository.getAllSourceParts: ' + reasonOf(raw));
    }
  }

  /** 已启用书源 */
  async getEnabledSources(): Promise<BookSource[]> {
    try {
      return await this.sourceDao.allEnabled();
    } catch (raw) {
      throw new Error('BookSourceRepository.getEnabledSources: ' + reasonOf(raw));
    }
  }

  /**
   * 已启用书源（搜索专用投影）。
   *
   * 与 `getEnabledSources()` 的差别：只解析 ruleSearch，跳过其余规则段的 JSON。
   * 全量搜索时能省掉约 5/6 的 JSON.parse，避免点搜索后 UI 线程卡顿。
   * 只能喂给搜索链路：详情/目录/正文还需要其它规则段，别拿它当通用实体用。
   */
  async getEnabledSourcesForSearch(): Promise<BookSource[]> {
    try {
      return await this.sourceDao.allEnabledForSearch();
    } catch (raw) {
      throw new Error('BookSourceRepository.getEnabledSourcesForSearch: ' + reasonOf(raw));
    }
  }

  /** 已启用书源（轻量投影） */
  async getEnabledSourceParts(): Promise<BookSourcePartRow[]> {
    try {
      return await this.sourceDao.allEnabledPart();
    } catch (raw) {
      throw new Error('BookSourceRepository.getEnabledSourceParts: ' + reasonOf(raw));
    }
  }

  /** 已禁用书源 */
  async getDisabledSources(): Promise<BookSource[]> {
    try {
      return await this.sourceDao.allDisabled();
    } catch (raw) {
      throw new Error('BookSourceRepository.getDisabledSources: ' + reasonOf(raw));
    }
  }

  /** 已启用的文本类书源（搜索页默认候选） */
  async getTextEnabledSourceParts(): Promise<BookSourcePartRow[]> {
    try {
      return await this.sourceDao.allTextEnabledPart();
    } catch (raw) {
      throw new Error('BookSourceRepository.getTextEnabledSourceParts: ' + reasonOf(raw));
    }
  }

  /** 按类型取已启用书源（0=文本 1=音频 2=漫画 3=文件 4=视频） */
  async getEnabledSourcesByType(type: number): Promise<BookSource[]> {
    try {
      return await this.sourceDao.getEnabledByType(type);
    } catch (raw) {
      throw new Error('BookSourceRepository.getEnabledSourcesByType: ' + reasonOf(raw));
    }
  }

  /** 某个分组的书源 */
  async getSourcesByGroup(group: string): Promise<BookSource[]> {
    try {
      const name: string = StringUtils.trim(group);
      if (name.length === 0) {
        return await this.sourceDao.allNoGroup();
      }
      return await this.sourceDao.getByGroup(name);
    } catch (raw) {
      throw new Error('BookSourceRepository.getSourcesByGroup: ' + reasonOf(raw));
    }
  }

  /** 某个分组里已启用的书源（搜索用） */
  async getEnabledSourcesByGroup(group: string): Promise<BookSource[]> {
    try {
      const name: string = StringUtils.trim(group);
      if (name.length === 0) {
        return await this.sourceDao.getEnabledByType(BOOK_SOURCE_TYPE_TEXT);
      }
      return await this.sourceDao.getEnabledByGroup(name);
    } catch (raw) {
      throw new Error('BookSourceRepository.getEnabledSourcesByGroup: ' + reasonOf(raw));
    }
  }

  /** 未分组书源 */
  async getNoGroupSources(): Promise<BookSource[]> {
    try {
      return await this.sourceDao.allNoGroup();
    } catch (raw) {
      throw new Error('BookSourceRepository.getNoGroupSources: ' + reasonOf(raw));
    }
  }

  /** 全部去重分组名（含未启用书源） */
  async getSourceGroups(): Promise<string[]> {
    try {
      return await this.sourceDao.allGroups();
    } catch (raw) {
      throw new Error('BookSourceRepository.getSourceGroups: ' + reasonOf(raw));
    }
  }

  /** 已启用书源的分组名 */
  async getEnabledSourceGroups(): Promise<string[]> {
    try {
      return await this.sourceDao.allEnabledGroups();
    } catch (raw) {
      throw new Error('BookSourceRepository.getEnabledSourceGroups: ' + reasonOf(raw));
    }
  }

  /** 发现（explore）相关分组 */
  async getExploreSourceGroups(): Promise<string[]> {
    try {
      return await this.sourceDao.flowExploreGroups();
    } catch (raw) {
      throw new Error('BookSourceRepository.getExploreSourceGroups: ' + reasonOf(raw));
    }
  }

  /** 关键字搜索书源（名称 / url / 分组） */
  async searchSources(keyword: string): Promise<BookSource[]> {
    try {
      const key: string = StringUtils.trim(keyword);
      if (key.length === 0) {
        return await this.sourceDao.all();
      }
      return await this.sourceDao.search(key);
    } catch (raw) {
      throw new Error('BookSourceRepository.searchSources: ' + reasonOf(raw));
    }
  }

  /** 关键字搜索（只查已启用，轻量投影） */
  async searchEnabledSourceParts(keyword: string): Promise<BookSourcePartRow[]> {
    try {
      const key: string = StringUtils.trim(keyword);
      if (key.length === 0) {
        return await this.sourceDao.allEnabledPart();
      }
      return await this.sourceDao.flowSearchEnabled(key);
    } catch (raw) {
      throw new Error('BookSourceRepository.searchEnabledSourceParts: ' + reasonOf(raw));
    }
  }

  /** 配置了登录的书源（登录态维护页用） */
  async getLoginSources(): Promise<BookSource[]> {
    try {
      return await this.sourceDao.allLogin();
    } catch (raw) {
      throw new Error('BookSourceRepository.getLoginSources: ' + reasonOf(raw));
    }
  }

  /** 首页模块提供者书源 */
  async getHomepageModuleSources(): Promise<BookSource[]> {
    try {
      return await this.sourceDao.flowHomepageModules();
    } catch (raw) {
      throw new Error('BookSourceRepository.getHomepageModuleSources: ' + reasonOf(raw));
    }
  }

  /** 已启用发现的书源 */
  async getExploreEnabledSources(): Promise<BookSource[]> {
    try {
      return await this.sourceDao.allEnabledExplore();
    } catch (raw) {
      throw new Error('BookSourceRepository.getExploreEnabledSources: ' + reasonOf(raw));
    }
  }

  /** 书源总数 */
  async getSourceCount(): Promise<number> {
    try {
      return await this.sourceDao.allCount();
    } catch (raw) {
      throw new Error('BookSourceRepository.getSourceCount: ' + reasonOf(raw));
    }
  }

  /* ═══════════════════════ 权重排序 ═══════════════════════ */

  /**
   * 按权重排序（weight 越大越优先；同权重按 customOrder 升序，再按名称中文序，保证结果稳定）。
   * @returns 新数组，不改入参
   */
  static sortByWeight(parts: BookSourcePartRow[], descending: boolean): BookSourcePartRow[] {
    const out: BookSourcePartRow[] = parts.slice();
    out.sort((a: BookSourcePartRow, b: BookSourcePartRow): number => {
      let diff: number = a.weight - b.weight;
      if (diff === 0) {
        diff = a.customOrder - b.customOrder;
      }
      if (diff === 0) {
        diff = StringUtils.cnCompare(a.bookSourceName, b.bookSourceName);
      }
      return descending ? -diff : diff;
    });
    return out;
  }

  /**
   * 按权重取书源（搜索源优先级用）。
   * @param enabledOnly 只取已启用的
   * @returns 权重高的在前
   */
  async getSourcesByWeight(enabledOnly: boolean): Promise<BookSourcePartRow[]> {
    try {
      const parts: BookSourcePartRow[] = enabledOnly
        ? await this.sourceDao.allEnabledPart()
        : await this.sourceDao.allPart();
      return BookSourceRepository.sortByWeight(parts, true);
    } catch (raw) {
      throw new Error('BookSourceRepository.getSourcesByWeight: ' + reasonOf(raw));
    }
  }

  /** 写权重（整行更新，只改 weight 一个字段值） */
  async setSourceWeight(sourceUrl: string, weight: number): Promise<BookSource | null> {
    try {
      const source: BookSource | null = await this.sourceDao.getBookSource(sourceUrl);
      if (source === null) {
        return null;
      }
      source.weight = weight;
      await this.sourceDao.update(source);
      return source;
    } catch (raw) {
      throw new Error('BookSourceRepository.setSourceWeight: ' + reasonOf(raw));
    }
  }

  /* ═══════════════════════ 手动排序（customOrder） ═══════════════════════ */

  /** 置顶单条：customOrder = minOrder - 1；返回新序号，源不存在返回 null */
  async moveSourceToTop(sourceUrl: string): Promise<number | null> {
    try {
      return await this.sourceDao.moveToTop(sourceUrl);
    } catch (raw) {
      throw new Error('BookSourceRepository.moveSourceToTop: ' + reasonOf(raw));
    }
  }

  /** 置底单条：customOrder = maxOrder + 1 */
  async moveSourceToBottom(sourceUrl: string): Promise<number | null> {
    try {
      return await this.sourceDao.moveToBottom(sourceUrl);
    } catch (raw) {
      throw new Error('BookSourceRepository.moveSourceToBottom: ' + reasonOf(raw));
    }
  }

  /**
   * 批量置顶/置底：按当前 customOrder 的相对顺序重排到两端。
   * @param toTop true=置顶，false=置底
   * @returns 重排的源数
   */
  async moveSourcesToEdge(parts: BookSourcePartRow[], toTop: boolean): Promise<number> {
    try {
      if (parts.length === 0) {
        return 0;
      }
      const ordered: BookSourcePartRow[] = parts.slice();
      ordered.sort((a: BookSourcePartRow, b: BookSourcePartRow): number => a.customOrder - b.customOrder);
      const minOrder: number = await this.sourceDao.minOrder();
      const maxOrder: number = await this.sourceDao.maxOrder();
      const start: number = toTop ? minOrder - ordered.length : maxOrder + 1;
      const changed: BookSourcePartRow[] = [];
      for (let i = 0; i < ordered.length; i++) {
        const row: BookSourcePartRow = ordered[i];
        const next: number = start + i;
        if (row.customOrder !== next) {
          row.customOrder = next;
          changed.push(row);
        }
      }
      if (changed.length > 0) {
        await this.runInTransaction(async (): Promise<void> => {
          await this.sourceDao.upOrderParts(changed);
        });
      }
      return changed.length;
    } catch (raw) {
      throw new Error('BookSourceRepository.moveSourcesToEdge: ' + reasonOf(raw));
    }
  }

  /** 直接写某条书源的 customOrder */
  async updateSourceOrder(sourceUrl: string, customOrder: number): Promise<void> {
    try {
      await this.sourceDao.upOrder(sourceUrl, customOrder);
      // 排序也算结构变化：发现页 order by customOrder，顺序变了要重查
      DataChangeBus.bump(DataChangeDomain.SOURCES);
    } catch (raw) {
      throw new Error('BookSourceRepository.updateSourceOrder: ' + reasonOf(raw));
    }
  }

  /** 批量写 customOrder（拖拽排序落库） */
  async updateSourceOrders(parts: BookSourcePartRow[]): Promise<void> {
    try {
      if (parts.length === 0) {
        return;
      }
      await this.runInTransaction(async (): Promise<void> => {
        const chunks: BookSourcePartRow[][] = chunkOf<BookSourcePartRow>(parts, SOURCE_MAX_BIND_PARAMETERS);
        for (const part of chunks) {
          await this.sourceDao.upOrderParts(part);
        }
      });
      DataChangeBus.bump(DataChangeDomain.SOURCES);
    } catch (raw) {
      throw new Error('BookSourceRepository.updateSourceOrders: ' + reasonOf(raw));
    }
  }

  /** 是否存在重复的 customOrder（导入后校验，重复会让排序不稳） */
  async hasDuplicateOrder(): Promise<boolean> {
    try {
      return await this.sourceDao.hasDuplicateOrder();
    } catch (raw) {
      throw new Error('BookSourceRepository.hasDuplicateOrder: ' + reasonOf(raw));
    }
  }

  /** 最小 / 最大 customOrder */
  async getOrderRange(): Promise<number[]> {
    try {
      const min: number = await this.sourceDao.minOrder();
      const max: number = await this.sourceDao.maxOrder();
      return [min, max];
    } catch (raw) {
      throw new Error('BookSourceRepository.getOrderRange: ' + reasonOf(raw));
    }
  }

  /* ═══════════════════════ 启用开关 / 分组 / 校验结果 ═══════════════════════ */

  /** 单条启用/禁用 */
  async setSourceEnabled(sourceUrl: string, enabled: boolean): Promise<void> {
    try {
      await this.sourceDao.enable(sourceUrl, enabled);
      // 发现页只显示启用源：开关一变，缓存必须失效
      DataChangeBus.bump(DataChangeDomain.SOURCES);
    } catch (raw) {
      throw new Error('BookSourceRepository.setSourceEnabled: ' + reasonOf(raw));
    }
  }

  /** 批量启用/禁用 */
  async setSourcesEnabled(enabled: boolean, parts: BookSourcePartRow[]): Promise<void> {
    try {
      if (parts.length === 0) {
        return;
      }
      await this.runInTransaction(async (): Promise<void> => {
        await this.sourceDao.enableParts(enabled, parts);
      });
      // 体检自动禁用走的就是这里，必须让发现页重查
      DataChangeBus.bump(DataChangeDomain.SOURCES);
    } catch (raw) {
      throw new Error('BookSourceRepository.setSourcesEnabled: ' + reasonOf(raw));
    }
  }

  /** 单条启用/禁用「发现」 */
  async setExploreEnabled(sourceUrl: string, enabled: boolean): Promise<void> {
    try {
      await this.sourceDao.enableExplore(sourceUrl, enabled);
      DataChangeBus.bump(DataChangeDomain.SOURCES);
    } catch (raw) {
      throw new Error('BookSourceRepository.setExploreEnabled: ' + reasonOf(raw));
    }
  }

  /** 批量启用/禁用「发现」 */
  async setSourcesExploreEnabled(enabled: boolean, parts: BookSourcePartRow[]): Promise<void> {
    try {
      if (parts.length === 0) {
        return;
      }
      await this.runInTransaction(async (): Promise<void> => {
        await this.sourceDao.enableExploreParts(enabled, parts);
      });
    } catch (raw) {
      throw new Error('BookSourceRepository.setSourcesExploreEnabled: ' + reasonOf(raw));
    }
  }

  /**
   * 只回写校验产出的分组 / 注释 / 响应时间，避免整行更新覆盖并发编辑
   * （启用开关、排序、权重仍然以库里为准）。
   */
  async updateCheckResult(source: BookSource): Promise<void> {
    try {
      await this.sourceDao.updateCheckResult(source.bookSourceUrl, source.bookSourceGroup,
        source.bookSourceComment, source.respondTime);
    } catch (raw) {
      throw new Error('BookSourceRepository.updateCheckResult: ' + reasonOf(raw));
    }
  }

  /** 批量写分组（分组管理页拖拽/批量改） */
  async updateSourceGroups(parts: BookSourcePartRow[]): Promise<void> {
    try {
      if (parts.length === 0) {
        return;
      }
      await this.runInTransaction(async (): Promise<void> => {
        await this.sourceDao.upGroupParts(parts);
      });
    } catch (raw) {
      throw new Error('BookSourceRepository.updateSourceGroups: ' + reasonOf(raw));
    }
  }

  /** 单条加分组（BookSource.addGroup 去重逻辑在 core） */
  async addSourceGroup(sourceUrl: string, group: string): Promise<BookSource | null> {
    try {
      const source: BookSource | null = await this.sourceDao.getBookSource(sourceUrl);
      if (source === null) {
        return null;
      }
      const before: string = source.bookSourceGroup;
      source.addGroup(group);
      if (source.bookSourceGroup === before) {
        return source;
      }
      await this.sourceDao.update(source);
      return source;
    } catch (raw) {
      throw new Error('BookSourceRepository.addSourceGroup: ' + reasonOf(raw));
    }
  }

  /** 单条移除分组 */
  async removeSourceGroup(sourceUrl: string, group: string): Promise<BookSource | null> {
    try {
      const source: BookSource | null = await this.sourceDao.getBookSource(sourceUrl);
      if (source === null) {
        return null;
      }
      const before: string = source.bookSourceGroup;
      source.removeGroup(group);
      if (source.bookSourceGroup === before) {
        return source;
      }
      await this.sourceDao.update(source);
      return source;
    } catch (raw) {
      throw new Error('BookSourceRepository.removeSourceGroup: ' + reasonOf(raw));
    }
  }

  /** 分组改名：把所有书源里 oldName 换成 newName（同事务） */
  async renameGroup(oldName: string, newName: string): Promise<number> {
    try {
      const from: string = StringUtils.trim(oldName);
      const to: string = StringUtils.trim(newName);
      if (from.length === 0 || to.length === 0 || from === to) {
        return 0;
      }
      const parts: BookSourcePartRow[] = await this.sourceDao.getPartByGroup(from);
      if (parts.length === 0) {
        return 0;
      }
      const changed: BookSourcePartRow[] = [];
      for (const row of parts) {
        const names: string[] = splitNotBlank(row.bookSourceGroup, GROUP_SPLIT_REGEX);
        const out: string[] = [];
        for (const name of names) {
          if (name === from) {
            out.push(to);
          } else if (out.indexOf(name) < 0) {
            out.push(name);
          }
        }
        const next: string = out.join(',');
        if (next !== row.bookSourceGroup) {
          row.bookSourceGroup = next;
          changed.push(row);
        }
      }
      if (changed.length === 0) {
        return 0;
      }
      await this.runInTransaction(async (): Promise<void> => {
        await this.sourceDao.upGroupParts(changed);
      });
      return changed.length;
    } catch (raw) {
      throw new Error('BookSourceRepository.renameGroup: ' + reasonOf(raw));
    }
  }

  /** 清掉书源里不合法的分组名（对应 Kotlin removeInvalidGroups），返回清理条数 */
  async cleanInvalidGroups(sources: BookSource[]): Promise<number> {
    try {
      const changed: BookSource[] = [];
      for (const source of sources) {
        const before: string = source.bookSourceGroup;
        source.removeInvalidGroups();
        if (source.bookSourceGroup !== before) {
          changed.push(source);
        }
      }
      if (changed.length === 0) {
        return 0;
      }
      await this.runInTransaction(async (): Promise<void> => {
        for (const source of changed) {
          await this.sourceDao.update(source);
        }
      });
      return changed.length;
    } catch (raw) {
      throw new Error('BookSourceRepository.cleanInvalidGroups: ' + reasonOf(raw));
    }
  }

  /* ═══════════════════════ 增删改 ═══════════════════════ */

  /**
   * 新增书源：customOrder 为空（0）时自动排到末尾。
   * @returns 实际写入的源
   */
  async addSource(source: BookSource): Promise<BookSource> {
    try {
      const url: string = StringUtils.trim(source.bookSourceUrl);
      if (url.length === 0) {
        throw new Error('bookSourceUrl 为空，无法保存书源');
      }
      source.bookSourceUrl = url;
      if (source.bookSourceName.length === 0) {
        source.bookSourceName = url;
      }
      // 「规则严格校验」开关：导入前静态检查规则语法，坏规则直接拒绝并说明原因
      if (SettingsBridge.bool(KEY_STRICT_RULE_CHECK, false)) {
        const problems: string[] = validateBookSourceRules(source);
        if (problems.length > 0) {
          throw new Error(`书源规则校验未通过（${source.bookSourceName}）：${problems.join('；')}`);
        }
      }
      // 类型位只认 0..4（文本/音频/漫画/文件/视频），越界按文本处理
      if (source.bookSourceType < BOOK_SOURCE_TYPE_TEXT || source.bookSourceType > BOOK_SOURCE_TYPE_VIDEO) {
        source.bookSourceType = BOOK_SOURCE_TYPE_TEXT;
      }
      if (source.respondTime <= 0) {
        source.respondTime = DEFAULT_RESPOND_TIME;
      }
      if (source.customOrder === 0) {
        const maxOrder: number = await this.sourceDao.maxOrder();
        source.customOrder = maxOrder + 1;
      }
      await this.sourceDao.insert(source);
      // 结构变化（新增）→ 通知观察者。发现页/书源列表都靠这个版本号判断要不要重查
      DataChangeBus.bump(DataChangeDomain.SOURCES);
      return source;
    } catch (raw) {
      throw new Error('BookSourceRepository.addSource: ' + reasonOf(raw));
    }
  }

  /** 整行更新单条书源 */
  async updateSource(source: BookSource): Promise<void> {
    try {
      await this.sourceDao.update(source);
      DataChangeBus.bump(DataChangeDomain.SOURCES);
    } catch (raw) {
      throw new Error('BookSourceRepository.updateSource: ' + reasonOf(raw));
    }
  }

  /** 批量整行更新 */
  async updateSources(sources: BookSource[]): Promise<void> {
    try {
      if (sources.length === 0) {
        return;
      }
      await this.runInTransaction(async (): Promise<void> => {
        for (const source of sources) {
          await this.sourceDao.update(source);
        }
      });
      DataChangeBus.bump(DataChangeDomain.SOURCES);
    } catch (raw) {
      throw new Error('BookSourceRepository.updateSources: ' + reasonOf(raw));
    }
  }

  /** 按 url 删单条 */
  async deleteSource(sourceUrl: string): Promise<void> {
    try {
      await this.sourceDao.deleteByUrl(sourceUrl);
      DataChangeBus.bump(DataChangeDomain.SOURCES);
    } catch (raw) {
      throw new Error('BookSourceRepository.deleteSource: ' + reasonOf(raw));
    }
  }

  /** 批量删（列表多选） */
  async deleteSources(sources: BookSource[]): Promise<number> {
    try {
      if (sources.length === 0) {
        return 0;
      }
      await this.runInTransaction(async (): Promise<void> => {
        for (const source of sources) {
          await this.sourceDao.deleteByUrl(source.bookSourceUrl);
        }
      });
      DataChangeBus.bump(DataChangeDomain.SOURCES);
      return sources.length;
    } catch (raw) {
      throw new Error('BookSourceRepository.deleteSources: ' + reasonOf(raw));
    }
  }

  /** 按轻量投影批量删（列表页拿的就是投影，不用先转整条） */
  async deleteSourceParts(parts: BookSourcePartRow[]): Promise<number> {
    try {
      if (parts.length === 0) {
        return 0;
      }
      await this.runInTransaction(async (): Promise<void> => {
        await this.sourceDao.deleteParts(parts);
      });
      DataChangeBus.bump(DataChangeDomain.SOURCES);
      return parts.length;
    } catch (raw) {
      throw new Error('BookSourceRepository.deleteSourceParts: ' + reasonOf(raw));
    }
  }

  /* ═══════════════════════ JSON 导出 ═══════════════════════ */

  /** 单条源 → 导出结构（键名与 legado 一致，规则写成嵌套对象） */
  static toJsonMap(source: BookSource): Record<string, ESObject> {
    const map: Record<string, ESObject> = {};
    map['bookSourceUrl'] = source.bookSourceUrl;
    map['bookSourceName'] = source.bookSourceName;
    map['bookSourceGroup'] = source.bookSourceGroup;
    map['bookSourceType'] = source.bookSourceType;
    map['bookUrlPattern'] = source.bookUrlPattern;
    map['customOrder'] = source.customOrder;
    map['enabled'] = source.enabled;
    map['enabledExplore'] = source.enabledExplore;
    map['loginCheckJs'] = source.loginCheckJs;
    map['coverDecodeJs'] = source.coverDecodeJs;
    map['bookSourceComment'] = source.bookSourceComment;
    map['variableComment'] = source.variableComment;
    map['lastUpdateTime'] = source.lastUpdateTime;
    map['respondTime'] = source.respondTime;
    map['weight'] = source.weight;
    map['concurrentRate'] = source.concurrentRate;
    map['loginUrl'] = source.loginUrl;
    map['loginUi'] = source.loginUi;
    map['header'] = source.header;
    map['enabledCookieJar'] = source.enabledCookieJar;
    map['jsLib'] = source.jsLib;
    map['exploreUrl'] = source.exploreUrl;
    map['exploreScreen'] = source.exploreScreen;
    putRule(map, 'ruleExplore', source.ruleExploreJson());
    map['searchUrl'] = source.searchUrl;
    putRule(map, 'ruleSearch', source.ruleSearchJson());
    putRule(map, 'ruleBookInfo', source.ruleBookInfoJson());
    putRule(map, 'ruleToc', source.ruleTocJson());
    putRule(map, 'ruleContent', source.ruleContentJson());
    putRule(map, 'ruleReview', source.ruleReviewJson());
    map['eventListener'] = source.eventListener;
    map['customButton'] = source.customButton;
    map['homepageModules'] = source.homepageModules;
    return map;
  }

  /** 一批源 → JSON 数组文本（格式化输出，便于用户手改后重新导入） */
  static sourcesToJson(sources: BookSource[]): string {
    const arr: ESObject[] = [];
    for (const source of sources) {
      arr.push(BookSourceRepository.toJsonMap(source));
    }
    return JsonUtils.stringifyPretty(arr as ESObject, 2);
  }

  /** 导出全部书源 JSON */
  async exportAllSourcesJson(): Promise<string> {
    try {
      const sources: BookSource[] = await this.sourceDao.all();
      return BookSourceRepository.sourcesToJson(sources);
    } catch (raw) {
      throw new Error('BookSourceRepository.exportAllSourcesJson: ' + reasonOf(raw));
    }
  }

  /** 导出选中书源 JSON（多选分享） */
  async exportSourcesJson(sourceUrls: string[]): Promise<string> {
    try {
      const sources: BookSource[] = [];
      for (const url of sourceUrls) {
        const source: BookSource | null = await this.sourceDao.getBookSource(url);
        if (source !== null) {
          sources.push(source);
        }
      }
      return BookSourceRepository.sourcesToJson(sources);
    } catch (raw) {
      throw new Error('BookSourceRepository.exportSourcesJson: ' + reasonOf(raw));
    }
  }

  /* ═══════════════════════ JSON 导入 ═══════════════════════ */

  /** 导入结构 → 书源实体（缺字段走默认值；规则字段对象/字符串两种写法都接受） */
  static fromJsonMap(obj: Record<string, ESObject>): BookSource {
    const source: BookSource = new BookSource();
    source.bookSourceUrl = JsonUtils.getString(obj, 'bookSourceUrl', '');
    source.bookSourceName = JsonUtils.getString(obj, 'bookSourceName', '');
    source.bookSourceGroup = JsonUtils.getString(obj, 'bookSourceGroup', '');
    source.bookSourceType = JsonUtils.getInt(obj, 'bookSourceType', BOOK_SOURCE_TYPE_TEXT);
    source.bookUrlPattern = JsonUtils.getString(obj, 'bookUrlPattern', '');
    source.customOrder = JsonUtils.getInt(obj, 'customOrder', 0);
    source.enabled = JsonUtils.getBoolean(obj, 'enabled', true);
    source.enabledExplore = JsonUtils.getBoolean(obj, 'enabledExplore', true);
    source.loginCheckJs = JsonUtils.getString(obj, 'loginCheckJs', '');
    source.coverDecodeJs = JsonUtils.getString(obj, 'coverDecodeJs', '');
    source.bookSourceComment = JsonUtils.getString(obj, 'bookSourceComment', '');
    source.variableComment = JsonUtils.getString(obj, 'variableComment', '');
    source.lastUpdateTime = JsonUtils.getInt(obj, 'lastUpdateTime', 0);
    source.respondTime = JsonUtils.getInt(obj, 'respondTime', DEFAULT_RESPOND_TIME);
    source.weight = JsonUtils.getInt(obj, 'weight', 0);
    source.concurrentRate = JsonUtils.getString(obj, 'concurrentRate', '');
    source.loginUrl = JsonUtils.getString(obj, 'loginUrl', '');
    source.loginUi = JsonUtils.getString(obj, 'loginUi', '');
    source.header = JsonUtils.getString(obj, 'header', '');
    source.enabledCookieJar = JsonUtils.getBoolean(obj, 'enabledCookieJar', true);
    source.jsLib = JsonUtils.getString(obj, 'jsLib', '');
    source.exploreUrl = JsonUtils.getString(obj, 'exploreUrl', '');
    source.exploreScreen = JsonUtils.getString(obj, 'exploreScreen', '');
    source.setRuleExploreJson(ruleJsonOf(obj, 'ruleExplore'));
    source.searchUrl = JsonUtils.getString(obj, 'searchUrl', '');
    source.setRuleSearchJson(ruleJsonOf(obj, 'ruleSearch'));
    source.setRuleBookInfoJson(ruleJsonOf(obj, 'ruleBookInfo'));
    source.setRuleTocJson(ruleJsonOf(obj, 'ruleToc'));
    source.setRuleContentJson(ruleJsonOf(obj, 'ruleContent'));
    source.setRuleReviewJson(ruleJsonOf(obj, 'ruleReview'));
    source.eventListener = JsonUtils.getBoolean(obj, 'eventListener', false);
    source.customButton = JsonUtils.getBoolean(obj, 'customButton', false);
    source.homepageModules = JsonUtils.getString(obj, 'homepageModules', '');
    return source;
  }

  /**
   * 解析书源 JSON。兼容三种输入：`[…源…]` 数组、单个对象、以及带 BOM/前后空白的文本。
   * 缺 bookSourceUrl 的条目会被丢掉（无法做主键），其余全部返回（是否落库由调用方定）。
   */
  static parseSourcesJson(text: string): BookSource[] {
    const out: BookSource[] = [];
    const raw: string = StringUtils.trim(text);
    if (raw.length === 0) {
      return out;
    }
    const arr: ESObject[] | null = JsonUtils.parseArray(raw);
    if (arr !== null) {
      for (let i = 0; i < arr.length; i++) {
          const item: ESObject = arr[i];
        const obj: Record<string, ESObject> | null = JsonUtils.isPlainObject(item)
          ? JsonUtils.deepCopyObject(item as Record<string, ESObject>)
          : null;
        if (obj === null) {
          continue;
        }
        const source: BookSource = BookSourceRepository.fromJsonMap(obj);
        if (StringUtils.trim(source.bookSourceUrl).length === 0) {
          continue;
        }
        out.push(source);
      }
      return out;
    }
    const single: Record<string, ESObject> | null = JsonUtils.parseObject(raw);
    if (single !== null) {
      const source: BookSource = BookSourceRepository.fromJsonMap(single);
      if (StringUtils.trim(source.bookSourceUrl).length > 0) {
        out.push(source);
      }
    }
    return out;
  }

  /**
   * 导入 JSON 并落库。
   * @param overwrite true = 同 url 覆盖库里已有的；false = 同 url 跳过
   * @returns 导入统计（新增/更新/跳过与跳过原因）
   */
  async importSourcesJson(text: string, overwrite: boolean): Promise<SourceImportResult> {
    try {
      const parsed: BookSource[] = BookSourceRepository.parseSourcesJson(text);
      const result: SourceImportResult = new SourceImportResult();
      result.total = parsed.length;
      if (parsed.length === 0) {
        result.skippedReasons.push('没有可解析的书源');
        return result;
      }
      await this.runInTransaction(async (): Promise<void> => {
        let nextOrder: number = await this.sourceDao.maxOrder() + 1;
        const seen: Set<string> = new Set<string>();
        for (const source of parsed) {
          const url: string = StringUtils.trim(source.bookSourceUrl);
          if (seen.has(url)) {
            result.skipped++;
            result.skippedReasons.push(`${url} 重复出现，只保留首个`);
            continue;
          }
          seen.add(url);
          const exists: boolean = await this.sourceDao.has(url);
          if (exists && !overwrite) {
            result.skipped++;
            result.skippedReasons.push(`${url} 已存在，跳过`);
            continue;
          }
          if (source.bookSourceName.length === 0) {
            source.bookSourceName = url;
          }
          if (source.respondTime <= 0) {
            source.respondTime = DEFAULT_RESPOND_TIME;
          }
          if (exists) {
            await this.sourceDao.update(source);
            result.updated++;
          } else {
            if (source.customOrder === 0) {
              source.customOrder = nextOrder;
              nextOrder++;
            }
            await this.sourceDao.insert(source);
            result.inserted++;
          }
        }
      });
      return result;
    } catch (raw) {
      throw new Error('BookSourceRepository.importSourcesJson: ' + reasonOf(raw));
    }
  }

  /** 书源的 6 个规则字段转 JSON 文本（书源编辑页展示/校验用） */
  static rulesToJson(source: BookSource): string {
    const map: Record<string, ESObject> = {};
    putRule(map, 'ruleSearch', source.ruleSearchJson());
    putRule(map, 'ruleExplore', source.ruleExploreJson());
    putRule(map, 'ruleBookInfo', source.ruleBookInfoJson());
    putRule(map, 'ruleToc', source.ruleTocJson());
    putRule(map, 'ruleContent', source.ruleContentJson());
    putRule(map, 'ruleReview', source.ruleReviewJson());
    return JsonUtils.stringifyPretty(map as ESObject, 2);
  }

  /** 导出结构的字段名清单（UI 的「导出预览」列头用） */
  static getJsonKeys(): string[] {
    return SOURCE_JSON_KEYS.slice();
  }

  /** 书源的分组名数组（去重、已 trim） */
  static groupNames(source: BookSource): string[] {
    return groupNamesOf(source);
  }

  /** 当前使用的轻量投影视图名（诊断日志用） */
  static getPartViewName(): string {
    return BOOK_SOURCE_PART_VIEW;
  }
}
