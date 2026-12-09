/**
 * 发现页 ViewModel。
 *
 * 迁移来源：legado app/src/main/java/io/legado/app/ui/main/explore/
 *   · ExploreViewModel.kt（selectedGroup / expandedId / exploreKinds / refreshKinds）
 *   · ExploreScreen.kt（分组条、可展开的源列表、长按菜单）
 *
 * 数据层复用 data/dao/BookSourceDao.ets 中已与 Kotlin 对齐的查询：
 *   · explorePartRows()    → 启用发现的**轻量行**（8 列，含 exploreUrl 用于解析分类）
 *   · flowExploreGroups()  → 发现分组清单
 * 这两个方法此前已实现但没有 UI 引用，本次接入。
 *
 * 分类（ExploreKind）解析：本工程尚未移植 Kotlin 的 ExploreKindUiUseCase / JsEngine
 * 的 @js 分支出，故这里只处理**静态 JSON 形态**的 exploreUrl —— 即社区主流写法：
 *   [{"title":"玄幻","url":"..."},{"title":"都市","url":"..."}]
 *   {"title":"全部","url":"..."}
 * 以 '@' / '<js>' / 'js:' 开头或非 JSON 的规则标记为 JS_REQUIRED，由 UI 明确提示
 * 「需 JS 引擎解析」，不静默失败、也不假装有分类。
 */
import { relationalStore } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { AppPrefs } from '../utils/AppPrefs';
import { DbProvider } from '../data/db/DbProvider';
import { BookSourceDao } from '../data/dao/BookSourceDao';
import { BookSource } from '../core/BookSource';
import { ExploreSourcePartRow } from '../data/dao/BookSourceDao';
import { DataChangeBus, DataChangeDomain } from '../core/DataChangeBus';

/** preferences 键：发现页置顶源（按置顶先后，换行分隔） */
const EXPLORE_PINNED_KEY: string = 'explore_pinned_urls';

/** 分组筛选：全部 */
export const EXPLORE_GROUP_ALL: string = '';

/** 分类解析结果类型 */
export enum ExploreKindStatus {
  /** 无分类（exploreUrl 为空） */
  NONE = 0,
  /** 已解析出静态分类 */
  PARSED = 1,
  /** 需 JS 引擎（@js / js: / 非 JSON） */
  JS_REQUIRED = 2,
  /** JSON 结构不识别 */
  UNKNOWN = 3,
}

/** 一个发现分类（对应 Kotlin ExploreKind 的 title/url 两个字段） */
export class ExploreKindRow {
  name: string = '';
  url: string = '';

  constructor(name: string, url: string) {
    this.name = name;
    this.url = url;
  }
}

/** 一个可发现的源 + 其分类解析态 */
export class ExploreSourceRow {
  url: string = '';
  name: string = '';
  group: string = '';
  /** 分类解析状态 */
  status: ExploreKindStatus = ExploreKindStatus.NONE;
  /** 解析出的分类（status = PARSED 时有效） */
  kinds: ExploreKindRow[] = [];
  /** 是否已展开 */
  expanded: boolean = false;
  /** 是否配了登录地址（对应上游 ExploreSourceHeader 的 hasLogin） */
  hasLogin: boolean = false;

  constructor(url: string, name: string, group: string) {
    this.url = url;
    this.name = name;
    this.group = group;
  }
}

/** 分组项 */
export class ExploreGroupOption {
  group: string = '';
  label: string = '';
  count: number = 0;

  constructor(group: string, label: string, count: number) {
    this.group = group;
    this.label = label;
    this.count = count;
  }
}

/** 从 JSON 元素里尽力取名字：title / name / kind，取不到用序号 */
function kindName(o: Record<string, ESObject>, fallbackIndex: number): string {
  const cands: string[] = ['title', 'name', 'kind', 'text'];
  for (let i = 0; i < cands.length; i++) {
    const v: ESObject = o[cands[i]];
    if (typeof v === 'string' && (v as string).length > 0) {
      return v as string;
    }
  }
  return `分类 ${fallbackIndex + 1}`;
}

/** 从 JSON 元素里尽力取 url */
function kindUrl(o: Record<string, ESObject>): string {
  const cands: string[] = ['url', 'link', 'href'];
  for (let i = 0; i < cands.length; i++) {
    const v: ESObject = o[cands[i]];
    if (typeof v === 'string') {
      return v as string;
    }
  }
  return '';
}

@Observed
export class ExploreViewModel {
  private dao: BookSourceDao | null = null;

  /* ── 数据 ── */

  /**
   * 可发现源（轻量行）。**不再是完整 BookSource** —— 发现页只要 8 个字段，
   * 拉全量会把每行的 ruleSearch/ruleToc/… 一并取出再丢掉，开页白等。
   */
  sources: ExploreSourcePartRow[] = [];
  /** 分类解析缓存：url → 解析结果（同一个源的 exploreUrl 在一次加载内不会变） */
  private kindsCache: Map<string, ExploreSourceRow> = new Map<string, ExploreSourceRow>();
  /** 数据是否已变脏（置顶/删除后置 true，下次进页才重新全量拉） */
  private dirty: boolean = true;
  /** 上次加载时 DataChangeBus 里 SOURCES 的版本号：书源增删改会 bump，版本变了才重查 */
  private lastSourceVersion: number = -1;
  /** 过滤后的可见行（UI 绑这个） */
  rows: ExploreSourceRow[] = [];
  /** 分组项 */
  groupOptions: ExploreGroupOption[] = [];

  /* ── 查询态 ── */

  groupFilter: string = EXPLORE_GROUP_ALL;
  /** 当前展开的源 url（'' = 全收起；一次只展开一个，对齐上游 expandedId） */
  expandedUrl: string = '';

  /* ── 状态 ── */

  loadError: string = '';
  loadedOnce: boolean = false;
  lastMessage: string = '';

  /** 搜索关键字（本地过滤） */
  keyword: string = '';
  isEmpty: boolean = false;
  /**
   * 是否正在加载（首次为 true）。
   *
   * 原来初值是 false 且页面从不读它 —— 打开发现页的首帧走的是
   * 「不是空态 → 渲染 ForEach(rows=[])」，也就是**纯空白**，
   * 用户看到的是一动不动的一张白板，自然以为卡死。
   */
  isLoading: boolean = true;
  emptyText: string = '当前没有发现源！';

  constructor(dao: BookSourceDao | null) {
    this.dao = dao;
  }

  static async create(): Promise<ExploreViewModel> {
    const store: relationalStore.RdbStore = await DbProvider.awaitStore();
    return new ExploreViewModel(new BookSourceDao(store));
  }

  private requireDao(): BookSourceDao {
    if (this.dao === null) {
      throw new Error('EXPLORE_NO_DAO: 未注入 BookSourceDao');
    }
    return this.dao;
  }

  static reasonOf(raw: Object): string {
    if (raw instanceof Error) {
      return raw.message;
    }
    return String(raw);
  }

  /* ── 加载 ── */

  /**
   * 拉取可发现源。
   * @param force 为 false 时，若已加载过且数据没变脏就直接返回 ——
   *        页面每次可见（onPageShow）都会调 refresh，无脑重查等于每次切 Tab 都等一遍。
   */
  async loadSources(force: boolean = false): Promise<void> {
    const ver: number = DataChangeBus.version(DataChangeDomain.SOURCES);
    if (!force && this.loadedOnce && !this.dirty && ver === this.lastSourceVersion
      && this.sources.length > 0) {
      // 没有变更就直接复用内存数据：切 Tab 回到发现页不必再等一次查询
      return;
    }
    this.isLoading = true;
    this.loadError = '';
    try {
      const dao: BookSourceDao = this.requireDao();
      this.sources = await dao.explorePartRows();
      // 按展示名**一次性**排好：以前 rebuildVisible 每次（切分组/搜索/展开源）
      // 都对全量做 localeCompare 排序，中文 ICU 比较在源多时是可感知的卡顿。
      // 过滤不改变相对顺序，所以这里排一次就够了。
      // 展示顺序只按名称：customOrder 是导入时生成的**唯一**时间戳（实测 -2085959039 起），
      // 按它排等于按导入顺序排，会把名称顺序打乱 —— 不能拿它当排序键。
      // 「置顶」另走 pinnedUrls（见 setTop / pinnedRank）。
      this.sortSources();
      this.kindsCache.clear();
      this.groupMembersCache.clear();
      this.dirty = false;
      this.lastSourceVersion = ver;
      this.loadedOnce = true;
      this.rebuildVisible();
      this.rebuildGroupOptions();
    } catch (raw) {
      this.loadError = ExploreViewModel.reasonOf(raw);
      this.sources = [];
      this.rows = [];
      this.isEmpty = true;
      this.groupOptions = [];
    } finally {
      this.isLoading = false;
    }
  }

  async refresh(force: boolean = false): Promise<void> {
    this.expandedUrl = '';
    await this.loadSources(force);
  }

  /* ── 过滤 ── */

  setGroup(group: string): void {
    this.groupFilter = group;
    this.expandedUrl = '';
    this.rebuildVisible();
  }

  groupLabel(): string {
    return this.groupFilter.length === 0 ? '全部' : this.groupFilter;
  }

  /** 分组串 → 成员 */
  /** 分组串解析缓存：源多时每个源都 split+trim 一次是白费（同分组串大量重复） */
  private groupMembersCache: Map<string, string[]> = new Map<string, string[]>();

  private groupMembers(group: string): string[] {
    const hit: string[] | undefined = this.groupMembersCache.get(group);
    if (hit !== undefined) {
      return hit;
    }
    const out: string[] = [];
    const parts: string[] = group.split(/[,;，；]/);
    for (let i = 0; i < parts.length; i++) {
      const t: string = parts[i].trim();
      if (t.length > 0) {
        out.push(t);
      }
    }
    this.groupMembersCache.set(group, out);
    return out;
  }

  private matchGroup(src: ExploreSourcePartRow): boolean {
    if (this.groupFilter.length === 0) {
      return true;
    }
    const members: string[] = this.groupMembers(src.bookSourceGroup);
    for (let i = 0; i < members.length; i++) {
      if (members[i] === this.groupFilter) {
        return true;
      }
    }
    return false;
  }

  /**
   * 解析 exploreUrl 为静态分类。
   * 只认 JSON 数组 / JSON 对象；其余形态如实标记 JS_REQUIRED 或 UNKNOWN。
   */
  /** 解析分类（带缓存；exploreUrl 变化时 loadSources 会整体清空缓存） */
  private parseKindsCached(url: string, exploreUrl: string): ExploreSourceRow {
    const hit: ExploreSourceRow | undefined = this.kindsCache.get(url);
    if (hit !== undefined) {
      return hit;
    }
    const parsed: ExploreSourceRow = this.parseKinds(exploreUrl);
    this.kindsCache.set(url, parsed);
    return parsed;
  }

  parseKinds(exploreUrl: string): ExploreSourceRow {
    const row: ExploreSourceRow = new ExploreSourceRow('', '', '');
    const raw: string = exploreUrl.trim();
    if (raw.length === 0) {
      row.status = ExploreKindStatus.NONE;
      return row;
    }
    const lower: string = raw.toLowerCase();
    if (raw.startsWith('@') || lower.startsWith('js:') || lower.startsWith('<js>')) {
      row.status = ExploreKindStatus.JS_REQUIRED;
      return row;
    }
    // 既不是 JSON 也不是 JS 的，分两种：
    //   ① 旧式文本分类表：每行 `名称::URL`，URL 留空的那行是分组标题
    //   ② 一条普通地址规则（含 {{page}} 占位）：上游当「单分类」，这里按「全部」处理
    //
    // 上游 BookSourceExtensions.exploreKinds 的写法就是二选一：
    //   isJsonArray() → GSON 解析；否则按 (&&|\n)+ 切段、每段再按 :: 切。
    // 早先只实现了 JSON 分支，库里大量旧式文本分类表全被判成 UNKNOWN ——
    // 表现就是「进入发现源没有分类、点进去也加载不出来」。
    if (!raw.startsWith('[') && !raw.startsWith('{')) {
      if (raw.indexOf('::') >= 0) {
        const segs: string[] = raw.split(/\n+|&&+/);
        const textKinds: ExploreKindRow[] = [];
        for (let i = 0; i < segs.length; i++) {
          const line: string = segs[i].trim();
          if (line.length === 0) {
            continue;
          }
          const parts: string[] = line.split('::');
          const name: string = parts[0].trim();
          const url: string = parts.length > 1 ? parts[1].trim() : '';
          // URL 为空的是分组标题（如「排行::」），点不出列表，跳过
          if (name.length === 0 || url.length === 0) {
            continue;
          }
          textKinds.push(new ExploreKindRow(name, url));
        }
        if (textKinds.length > 0) {
          row.kinds = textKinds;
          row.status = ExploreKindStatus.PARSED;
          return row;
        }
        row.status = ExploreKindStatus.NONE;
        return row;
      }
      if (lower.startsWith('http') || raw.indexOf('{{') >= 0 || raw.startsWith('/')) {
        row.kinds = [new ExploreKindRow('全部', raw)];
        row.status = ExploreKindStatus.PARSED;
        return row;
      }
      row.status = ExploreKindStatus.UNKNOWN;
      return row;
    }
    try {
      if (raw.startsWith('[')) {
        const arr: Record<string, ESObject>[] = JSON.parse(raw) as Record<string, ESObject>[];
        const kinds: ExploreKindRow[] = [];
        for (let i = 0; i < arr.length; i++) {
          const item: Record<string, ESObject> = arr[i];
          kinds.push(new ExploreKindRow(kindName(item, i), kindUrl(item)));
        }
        row.kinds = kinds;
        row.status = kinds.length > 0 ? ExploreKindStatus.PARSED : ExploreKindStatus.NONE;
        return row;
      }
      const obj: Record<string, ESObject> = JSON.parse(raw) as Record<string, ESObject>;
      const kinds: ExploreKindRow[] = [new ExploreKindRow(kindName(obj, 0), kindUrl(obj))];
      row.kinds = kinds;
      row.status = ExploreKindStatus.PARSED;
      return row;
    } catch (e) {
      row.status = ExploreKindStatus.UNKNOWN;
      return row;
    }
  }

  /** 关键字过滤（按书源名/分组，本地筛选，不联网） */
  setKeyword(keyword: string): void {
    this.keyword = keyword.trim();
    this.rebuildVisible();
  }

  /** 关键字是否命中（源名或分组名包含即算命中） */
  private matchKeyword(s: ExploreSourcePartRow): boolean {
    const kw: string = this.keyword.toLowerCase();
    if (s.bookSourceName.toLowerCase().indexOf(kw) >= 0) {
      return true;
    }
    return s.bookSourceGroup.toLowerCase().indexOf(kw) >= 0;
  }

  /**
   * 这个源能不能出现在发现页。
   *
   * 三道关：启用 → 开了「发现」开关 → 真有发现规则（exploreUrl 非空）。
   * 第三关是本次新增：导入的书源常见「开关开着但没写规则」，列表里点进去是空，
   * 纯属假入口。可见行和分组计数都必须走这里，否则会出现
   * 「分组写着 5 个源，点进去只有 3 个」。
   */
  private isDiscoverable(s: ExploreSourcePartRow): boolean {
    return s.enabled && s.exploreUrl.trim().length > 0;
  }

  /** 重建可见行（含每个源的分类解析结果与展开态） */
  rebuildVisible(): void {
    const rows: ExploreSourceRow[] = [];
    for (let i = 0; i < this.sources.length; i++) {
      const s: ExploreSourcePartRow = this.sources[i];
      // 兜底：DAO 已经只查 enabled = 1 且 exploreUrl 非空，但内存里可能是
      // 禁用/编辑前的旧快照（缓存还没重查），这里再挡一次。
      if (!this.isDiscoverable(s)) {
        continue;
      }
      if (!this.matchGroup(s)) {
        continue;
      }
      if (this.keyword.length > 0 && !this.matchKeyword(s)) {
        continue;
      }
      // 分类解析按 url 缓存：搜索每敲一个字、切分组、展开某源都会重建可见行，
      // 以前每次都把每个源的 exploreUrl 重新解析一遍（文本分类表还要切段+切 ::），
      // 源一多，输入框就明显打字卡顿。
      const parsed: ExploreSourceRow = this.parseKindsCached(s.bookSourceUrl, s.exploreUrl);
      const row: ExploreSourceRow = new ExploreSourceRow(s.bookSourceUrl, s.bookSourceName, s.bookSourceGroup);
      row.status = parsed.status;
      row.kinds = parsed.kinds;
      row.hasLogin = s.hasLoginUrl;
      row.expanded = this.expandedUrl.length > 0 && this.expandedUrl === s.bookSourceUrl;
      rows.push(row);
    }
    // 不在这里排序：sources 已在 loadSources 里按名排好，过滤保持相对顺序
    this.rows = rows;
    this.isEmpty = rows.length === 0;
  }

  /** 重建分组项 */
  rebuildGroupOptions(): void {
    const order: string[] = [];
    const counts: Map<string, number> = new Map<string, number>();
    let visibleCount: number = 0;
    for (let i = 0; i < this.sources.length; i++) {
      // 计数口径必须和可见行走同一个判断：否则分组写着「5 个源」，
      // 点进去只列出 3 个（无 exploreUrl 的源被过滤掉了）。
      if (!this.isDiscoverable(this.sources[i])) {
        continue;
      }
      visibleCount++;
      const members: string[] = this.groupMembers(this.sources[i].bookSourceGroup);
      for (let j = 0; j < members.length; j++) {
        const g: string = members[j];
        const prev: number | undefined = counts.get(g);
        if (prev === undefined) {
          order.push(g);
          counts.set(g, 1);
        } else {
          counts.set(g, prev + 1);
        }
      }
    }
    order.sort((a: string, b: string): number => a.localeCompare(b));
    const options: ExploreGroupOption[] = [];
    options.push(new ExploreGroupOption(EXPLORE_GROUP_ALL, '全部', visibleCount));
    for (let i = 0; i < order.length; i++) {
      const c: number | undefined = counts.get(order[i]);
      options.push(new ExploreGroupOption(order[i], order[i], c === undefined ? 0 : c));
    }
    this.groupOptions = options;
  }


  /* ── 置顶（独立标记，不复用 customOrder） ── */

  /**
   * 置顶源（url，按置顶先后）。
   *
   * 为什么不复用 customOrder：实测 customOrder 混了两种语义 ——
   * 大量是导入时生成的唯一时间戳（-2085959039 起），少量是正序号（1738），
   * 按它排序等于按导入顺序排，会把「按名称展示」打乱。
   * 所以置顶另记在本列表里，排序时 pinned 优先。
   */
  private pinnedUrls: string[] = [];

  /** 从 preferences 读置顶列表（页面 boot 时调用一次） */
  async loadPinned(ctx: common.Context): Promise<void> {
    try {
      const raw: string = await AppPrefs.getString(ctx, EXPLORE_PINNED_KEY, '');
      this.pinnedUrls = raw.length === 0 ? [] : raw.split('\n').filter((u: string): boolean => u.length > 0);
    } catch (e) {
      this.pinnedUrls = [];
    }
  }

  /** 置顶排名：越小越靠前；未置顶返回 MAX */
  private pinnedRank(url: string): number {
    const i: number = this.pinnedUrls.indexOf(url);
    return i < 0 ? Number.MAX_SAFE_INTEGER : i;
  }

  /** 该源当前是否已置顶（菜单据此显示「置顶 / 取消置顶」） */
  isPinned(url: string): boolean {
    return this.pinnedUrls.indexOf(url) >= 0;
  }

  /**
   * 取消置顶：只动 pinned 列表，不碰 DB 的 customOrder。
   * 重排内存顺序即可（不重新查库，取消置顶不改变任何源数据）。
   */
  async unpin(url: string, ctx: common.Context): Promise<void> {
    const next: string[] = this.pinnedUrls.filter((u: string): boolean => u !== url);
    if (next.length === this.pinnedUrls.length) {
      return;
    }
    this.pinnedUrls = next;
    try {
      await AppPrefs.setString(ctx, EXPLORE_PINNED_KEY, next.join('\n'));
    } catch (e) {
      // 存不下来只影响下次启动的顺序，本次展示仍然正确
    }
    this.sortSources();
    this.rebuildVisible();
  }

  /** 排序：置顶优先，其余按名称（loadSources / unpin 共用） */
  private sortSources(): void {
    this.sources.sort((a: ExploreSourcePartRow, b: ExploreSourcePartRow): number => {
      const ra: number = this.pinnedRank(a.bookSourceUrl);
      const rb: number = this.pinnedRank(b.bookSourceUrl);
      if (ra !== rb) {
        return ra - rb;
      }
      return a.bookSourceName.localeCompare(b.bookSourceName);
    });
  }

  /** 置顶一个发现源（上游 ExploreIntent.TopSource） */
  async setTop(url: string, ctx: common.Context): Promise<void> {
    const dao: BookSourceDao = this.requireDao();
    let target: ExploreSourcePartRow | null = null;
    let minOrder: number = 0;
    for (let i = 0; i < this.sources.length; i++) {
      const s: ExploreSourcePartRow = this.sources[i];
      if (s.bookSourceUrl === url) {
        target = s;
      }
      if (i === 0 || s.customOrder < minOrder) {
        minOrder = s.customOrder;
      }
    }
    if (target === null) {
      return;
    }
    await dao.updateOrder(url, minOrder - 1);
    // 展示层置顶：插到队首（去重），持久化；展示排序时 pinned 优先
    this.pinnedUrls = [url].concat(this.pinnedUrls.filter((u: string): boolean => u !== url));
    try {
      await AppPrefs.setString(ctx, EXPLORE_PINNED_KEY, this.pinnedUrls.join('\n'));
    } catch (e) {
      // 存不下来只影响下次启动的置顶顺序，不影响本次展示
    }
    this.dirty = true;
    await this.loadSources(true);
  }

  /** 删除一个发现源（上游 ExploreIntent.DeleteSource） */
  async deleteSource(url: string): Promise<void> {
    await this.requireDao().deleteByUrl(url);
    await this.loadSources();
  }

  /** 展开/收起某个源（一次只展开一个，对齐上游 expandedId） */
  toggleExpand(url: string): void {
    this.expandedUrl = this.expandedUrl === url ? '' : url;
    this.rebuildVisible();
  }

  /** 汇总：有静态分类的源数量 */
  parsedCount(): number {
    let n: number = 0;
    for (let i = 0; i < this.rows.length; i++) {
      if (this.rows[i].status === ExploreKindStatus.PARSED) {
        n++;
      }
    }
    return n;
  }
}
