/**
 * 订阅（RSS）页 ViewModel。
 *
 * 迁移来源：legado app/src/main/java/io/legado/app/ui/main/rss/
 *   · RssViewModel.kt     → 本类（列表 / 分组 / 搜索 / 置顶 / 禁用 / 删除）
 *   · RssUiState.kt       → 下面的扁平行类与各字段
 *   · RssIntent.OpenSource/ToggleSearch/OpenRuleSub/OpenFavorites → 页面按需调用
 *
 * ArkUI 的 @Observed 只观察顶层字段的新值，嵌套对象改内层字段不触发重绘，
 * 因此 UI 绑定的行是**扁平**的 RssSourceRow（一次整体替换 = 一次刷新），
 * 完整实体留在 sources 里供删除/编辑使用。此取舍与 BookSourceViewModel 一致。
 */
import { relationalStore } from '@kit.ArkData';
import { DbProvider } from '../data/db/DbProvider';
import { RssSourceDao } from '../data/dao/RssSourceDao';
import { RssStarDao } from '../data/dao/RssExtraDaos';
import { RssReadRecordDao } from '../data/dao/RssReadRecordDao';
import { RssSource } from '../core/RssSource';
import { parseRssSources, exportRssSources, RssSourceParseResult, RssSourceParseIssue } from '../backup/RssSourceIO';
import { HttpClient } from '../net/HttpClient';

/** 分组筛选：全部 */
export const RSS_GROUP_FILTER_ALL: string = '';
/** 空列表文案（对齐上游 EmptyMessageView 语境） */
export const RSS_EMPTY_TEXT: string = '还没有订阅源\n在「订阅源管理」里添加或导入';

/**
 * 网格里一行的扁平视图数据。
 * 只放 UI 真正要用的字段，避免每次重绘深比较整个 RssSource（45 字段）。
 */
export class RssSourceRow {
  /** 主键（点击/长按回调携带） */
  url: string = '';
  /** 显示名 */
  name: string = '';
  /** 图标 url（空串时页面画占位字形） */
  icon: string = '';
  /** 分组原串（逗号/分号分隔） */
  group: string = '';
  /** 是否启用（订阅页只显示启用项；管理页展示全部并用透明度区分） */
  enabled: boolean = true;
  /** 置顶顺序（越大越前） */
  customOrder: number = 0;
  /** 是否需要登录（loginUrl 非空） */
  hasLogin: boolean = false;
  /** 单网址源（对齐上游 RssSource.singleUrl）：点击时像网页一样打开而非进文章列表 */
  singleUrl: boolean = false;
  /** 单网址源的网址规则（形如「首页::https://...」，取 :: 后半段） */
  sortUrl: string = '';
  /** 起始页 HTML（非空时以 WebView 起始页方式打开） */
  startHtml: string = '';

  constructor(url: string, name: string, icon: string, group: string,
    enabled: boolean, customOrder: number, hasLogin: boolean,
    singleUrl: boolean = false, sortUrl: string = '', startHtml: string = '') {
    this.url = url;
    this.name = name;
    this.icon = icon;
    this.group = group;
    this.enabled = enabled;
    this.customOrder = customOrder;
    this.hasLogin = hasLogin;
    this.singleUrl = singleUrl;
    this.sortUrl = sortUrl;
    this.startHtml = startHtml;
  }
}

/** 分组下拉项 */
export class RssGroupOption {
  /** 分组名；'' 是「全部」 */
  group: string = '';
  /** 展示名 */
  label: string = '';
  /** 该分组下订阅源数量 */
  count: number = 0;

  constructor(group: string, label: string, count: number) {
    this.group = group;
    this.label = label;
    this.count = count;
  }
}

@Observed
export class RssViewModel {
  /** 数据访问；为 null 时（预览/测试）DB 动作抛明确错误，不静默 */
  private dao: RssSourceDao | null = null;

  /* ── 数据 ── */

  /** 全量订阅源（删除/编辑要用完整实体） */
  sources: RssSource[] = [];
  /** 过滤后可见行（UI 绑这个） */
  rows: RssSourceRow[] = [];
  /** 分组下拉项 */
  groupOptions: RssGroupOption[] = [];

  /* ── 查询态 ── */

  /** 搜索关键字（内存过滤，不查库） */
  keyword: string = '';
  /** 当前分组筛选；'' = 全部 */
  groupFilter: string = RSS_GROUP_FILTER_ALL;
  /** 搜索框是否展开（上游 ToggleSearch） */
  isSearch: boolean = false;

  /* ── 加载态 ── */

  isLoading: boolean = false;
  loadError: string = '';
  loadedOnce: boolean = false;
  /** 最近一次操作提示（页面 toast 用；空串 = 无） */
  lastMessage: string = '';

  /* ── 汇总（派生） ── */

  totalCount: number = 0;
  visibleCount: number = 0;
  enabledCount: number = 0;
  disabledCount: number = 0;
  isEmpty: boolean = false;
  emptyText: string = RSS_EMPTY_TEXT;

  constructor(dao: RssSourceDao | null) {
    this.dao = dao;
  }

  /** 用 DbProvider 的 store 建一个可用实例 */
  static async create(): Promise<RssViewModel> {
    const store: relationalStore.RdbStore = await DbProvider.awaitStore();
    return new RssViewModel(new RssSourceDao(store));
  }

  private requireDao(): RssSourceDao {
    if (this.dao === null) {
      throw new Error('RSS_NO_DAO: 未注入 RssSourceDao');
    }
    return this.dao;
  }

  /** 把任意异常转成可展示文案（不吞栈） */
  static reasonOf(raw: Object): string {
    if (raw instanceof Error) {
      return raw.message;
    }
    return String(raw);
  }

  /* ═══════════ 加载 ═══════════ */

  async loadSources(): Promise<void> {
    this.isLoading = true;
    this.loadError = '';
    try {
      const dao: RssSourceDao = this.requireDao();
      const all: RssSource[] = await dao.allSources();
      this.sources = all;
      this.loadedOnce = true;
      this.lastMessage = '';
      this.rebuildVisible();
      this.rebuildGroupOptions();
    } catch (raw) {
      this.loadError = RssViewModel.reasonOf(raw);
      this.sources = [];
      this.totalCount = 0;
      this.rebuildVisible();
      this.rebuildGroupOptions();
    } finally {
      this.isLoading = false;
    }
  }

  /** 重新加载（进页面 / 操作后） */
  async refresh(): Promise<void> {
    await this.loadSources();
  }

  /** 落库结果 → 内存（纯函数式一步，测试可直接喂数据） */
  applyLoaded(sources: RssSource[]): void {
    this.sources = sources;
    this.loadError = '';
    this.rebuildVisible();
    this.rebuildGroupOptions();
  }

  /* ═══════════ 过滤 + 重建 ═══════════ */

  /** 设置关键字并重建（页面 oninput 调） */
  setKeyword(kw: string): void {
    this.keyword = kw;
    this.rebuildVisible();
  }

  /** 切换搜索框展开态；收起时清空关键字（对齐上游 ToggleSearch 行为） */
  toggleSearch(): void {
    this.isSearch = !this.isSearch;
    if (!this.isSearch) {
      this.keyword = '';
      this.rebuildVisible();
    }
  }

  /** 设置分组筛选 */
  setGroup(group: string): void {
    this.groupFilter = group;
    this.rebuildVisible();
  }

  /** 从一个订阅源的分组串里取成员数组 */
  static groupMembers(group: string): string[] {
    const out: string[] = [];
    const parts: string[] = group.split(/[,;，；]/);
    for (let i = 0; i < parts.length; i++) {
      const t: string = parts[i].trim();
      if (t.length > 0) {
        out.push(t);
      }
    }
    return out;
  }

  /** 是否命中分组筛选 */
  private matchGroup(src: RssSource): boolean {
    if (this.groupFilter.length === 0) {
      return true;
    }
    const members: string[] = RssViewModel.groupMembers(src.sourceGroup);
    for (let i = 0; i < members.length; i++) {
      if (members[i] === this.groupFilter) {
        return true;
      }
    }
    return false;
  }

  /** 是否命中关键字（名称 / url 任一包含） */
  private matchKeyword(src: RssSource): boolean {
    const kw: string = this.keyword.trim().toLowerCase();
    if (kw.length === 0) {
      return true;
    }
    return src.sourceName.toLowerCase().includes(kw) || src.sourceUrl.toLowerCase().includes(kw);
  }

  /** 重建可见行 + 全部派生汇总 */
  rebuildVisible(): void {
    const kept: RssSource[] = [];
    let enabled: number = 0;
    for (let i = 0; i < this.sources.length; i++) {
      const s: RssSource = this.sources[i];
      if (s.enabled) {
        enabled++;
      }
      if (this.matchGroup(s) && this.matchKeyword(s)) {
        kept.push(s);
      }
    }
    // 排序：置顶（customOrder 降序）→ 名称升序（对齐 DAO 的 order by）
    kept.sort((a: RssSource, b: RssSource): number => {
      if (a.customOrder !== b.customOrder) {
        return b.customOrder - a.customOrder;
      }
      return a.sourceName.localeCompare(b.sourceName);
    });
    const rows: RssSourceRow[] = [];
    for (let i = 0; i < kept.length; i++) {
      const s: RssSource = kept[i];
      rows.push(new RssSourceRow(
        s.sourceUrl, s.sourceName, s.sourceIcon, s.sourceGroup,
        s.enabled, s.customOrder, s.loginUrl.length > 0,
        s.singleUrl, s.sortUrl, s.startHtml));
    }
    this.rows = rows;
    this.totalCount = this.sources.length;
    this.visibleCount = rows.length;
    this.enabledCount = enabled;
    this.disabledCount = this.sources.length - enabled;
    this.isEmpty = rows.length === 0;
  }

  /** 订阅页可见行：只保留启用源（管理页仍用 rows 展示含禁用项的完整列表） */
  enabledRows(): RssSourceRow[] {
    return this.rows.filter((row: RssSourceRow): boolean => row.enabled);
  }

  /** 重建分组下拉项（「全部」+ 各分组 + 计数；管理页用，含禁用源） */
  rebuildGroupOptions(): void {
    this.groupOptions = RssViewModel.groupOptionsOf(this.sources);
  }

  /** 订阅页分组下拉项：计数只含启用源，与网格可见项一致 */
  enabledGroupOptions(): RssGroupOption[] {
    const enabled: RssSource[] = this.sources.filter((s: RssSource): boolean => s.enabled);
    return RssViewModel.groupOptionsOf(enabled);
  }

  private static groupOptionsOf(sources: RssSource[]): RssGroupOption[] {
    const order: string[] = [];
    const counts: Map<string, number> = new Map<string, number>();
    for (let i = 0; i < sources.length; i++) {
      const members: string[] = RssViewModel.groupMembers(sources[i].sourceGroup);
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
    const options: RssGroupOption[] = [];
    options.push(new RssGroupOption(RSS_GROUP_FILTER_ALL, '全部', sources.length));
    for (let i = 0; i < order.length; i++) {
      const c: number | undefined = counts.get(order[i]);
      options.push(new RssGroupOption(order[i], order[i], c === undefined ? 0 : c));
    }
    return options;
  }

  /** 当前分组展示名（标题副标题用；'' → 「全部」） */
  groupLabel(): string {
    return this.groupFilter.length === 0 ? '全部' : this.groupFilter;
  }

  /* ═══════════ 操作 ═══════════ */

  /** 置顶（customOrder 取当前最大值 + 1） */
  async setTop(url: string): Promise<boolean> {
    try {
      const dao: RssSourceDao = this.requireDao();
      let maxOrder: number = 0;
      for (let i = 0; i < this.sources.length; i++) {
        if (this.sources[i].customOrder > maxOrder) {
          maxOrder = this.sources[i].customOrder;
        }
      }
      await dao.setCustomOrder(url, maxOrder + 1);
      await this.loadSources();
      this.lastMessage = '已置顶';
      return true;
    } catch (raw) {
      this.lastMessage = `置顶失败：${RssViewModel.reasonOf(raw)}`;
      return false;
    }
  }

  /** 取消置顶 */
  async clearTop(url: string): Promise<boolean> {
    try {
      const dao: RssSourceDao = this.requireDao();
      await dao.setCustomOrder(url, 0);
      await this.loadSources();
      this.lastMessage = '已取消置顶';
      return true;
    } catch (raw) {
      this.lastMessage = `取消失败：${RssViewModel.reasonOf(raw)}`;
      return false;
    }
  }

  /** 切换启用/禁用 */
  async toggleEnabled(url: string): Promise<boolean> {
    try {
      const dao: RssSourceDao = this.requireDao();
      let target: RssSource | null = null;
      for (let i = 0; i < this.sources.length; i++) {
        if (this.sources[i].sourceUrl === url) {
          target = this.sources[i];
          break;
        }
      }
      if (target === null) {
        this.lastMessage = '订阅源不存在';
        return false;
      }
      const next: boolean = !target.enabled;
      await dao.setEnabled(url, next);
      await this.loadSources();
      this.lastMessage = next ? '已启用' : '已禁用';
      return true;
    } catch (raw) {
      this.lastMessage = `操作失败：${RssViewModel.reasonOf(raw)}`;
      return false;
    }
  }

  /** 删除订阅源（调用方负责二次确认） */
  async deleteSource(url: string): Promise<boolean> {
    try {
      const dao: RssSourceDao = this.requireDao();
      await dao.deleteByUrl(url);
      // 与确认弹窗的文案一致：源的收藏与已读记录一并移除
      const store: relationalStore.RdbStore = await DbProvider.awaitStore();
      await new RssStarDao(store).deleteByOrigin(url);
      await new RssReadRecordDao(store).deleteByOrigin(url);
      await this.loadSources();
      this.lastMessage = '已删除';
      return true;
    } catch (raw) {
      this.lastMessage = `删除失败：${RssViewModel.reasonOf(raw)}`;
      return false;
    }
  }

  /* ═══════════ 批量操作（对照上游 RssSourceViewModel 的 *Selection 系列） ═══════════ */

  /** 批量启用/禁用 */
  async setEnabledBatch(urls: string[], enabled: boolean): Promise<number> {
    try {
      const dao: RssSourceDao = this.requireDao();
      let n: number = 0;
      for (let i = 0; i < urls.length; i++) {
        await dao.setEnabled(urls[i], enabled);
        n += 1;
      }
      await this.loadSources();
      this.lastMessage = enabled ? `已启用 ${n} 个` : `已禁用 ${n} 个`;
      return n;
    } catch (raw) {
      this.lastMessage = `操作失败：${RssViewModel.reasonOf(raw)}`;
      return 0;
    }
  }

  /** 批量删除 */
  async deleteBatch(urls: string[]): Promise<number> {
    try {
      const dao: RssSourceDao = this.requireDao();
      const store: relationalStore.RdbStore = await DbProvider.awaitStore();
      const starDao: RssStarDao = new RssStarDao(store);
      const recordDao: RssReadRecordDao = new RssReadRecordDao(store);
      let n: number = 0;
      for (let i = 0; i < urls.length; i++) {
        await dao.deleteByUrl(urls[i]);
        await starDao.deleteByOrigin(urls[i]);
        await recordDao.deleteByOrigin(urls[i]);
        n += 1;
      }
      await this.loadSources();
      this.lastMessage = `已删除 ${n} 个`;
      return n;
    } catch (raw) {
      this.lastMessage = `删除失败：${RssViewModel.reasonOf(raw)}`;
      return 0;
    }
  }

  /** 批量加入分组（已在该组的不重复写） */
  async addGroupBatch(urls: string[], group: string): Promise<number> {
    const name: string = group.trim();
    if (name.length === 0) {
      this.lastMessage = '分组名不能为空';
      return 0;
    }
    try {
      const dao: RssSourceDao = this.requireDao();
      let n: number = 0;
      for (let i = 0; i < urls.length; i++) {
        const src: RssSource | null = await dao.getByUrl(urls[i]);
        if (src === null) {
          continue;
        }
        const members: string[] = RssViewModel.groupMembers(src.sourceGroup);
        if (members.indexOf(name) >= 0) {
          continue;
        }
        src.sourceGroup = members.length === 0 ? name : `${src.sourceGroup},${name}`;
        await dao.update(src);
        n += 1;
      }
      await this.loadSources();
      this.lastMessage = `已把 ${n} 个加入「${name}」`;
      return n;
    } catch (raw) {
      this.lastMessage = `操作失败：${RssViewModel.reasonOf(raw)}`;
      return 0;
    }
  }

  /** 批量移出分组 */
  async removeGroupBatch(urls: string[], group: string): Promise<number> {
    const name: string = group.trim();
    try {
      const dao: RssSourceDao = this.requireDao();
      let n: number = 0;
      for (let i = 0; i < urls.length; i++) {
        const src: RssSource | null = await dao.getByUrl(urls[i]);
        if (src === null) {
          continue;
        }
        const members: string[] = RssViewModel.groupMembers(src.sourceGroup);
        if (members.indexOf(name) < 0) {
          continue;
        }
        const kept: string[] = members.filter((g: string): boolean => g !== name);
        src.sourceGroup = kept.join(',');
        await dao.update(src);
        n += 1;
      }
      await this.loadSources();
      this.lastMessage = `已把 ${n} 个移出「${name}」`;
      return n;
    } catch (raw) {
      this.lastMessage = `操作失败：${RssViewModel.reasonOf(raw)}`;
      return 0;
    }
  }

  /** 重命名分组（逐条改写 sourceGroup 里的成员名） */
  async renameGroup(oldName: string, newName: string): Promise<number> {
    const from: string = oldName.trim();
    const to: string = newName.trim();
    if (from.length === 0 || to.length === 0 || from === to) {
      return 0;
    }
    try {
      const dao: RssSourceDao = this.requireDao();
      const all: RssSource[] = await dao.allSources();
      let n: number = 0;
      for (let i = 0; i < all.length; i++) {
        const src: RssSource = all[i];
        const members: string[] = RssViewModel.groupMembers(src.sourceGroup);
        if (members.indexOf(from) < 0) {
          continue;
        }
        const next: string[] = members.map((g: string): string => g === from ? to : g);
        src.sourceGroup = next.join(',');
        await dao.update(src);
        n += 1;
      }
      await this.loadSources();
      this.lastMessage = `已重命名为「${to}」`;
      return n;
    } catch (raw) {
      this.lastMessage = `重命名失败：${RssViewModel.reasonOf(raw)}`;
      return 0;
    }
  }

  /** 删除分组（把该组从所有源的 sourceGroup 里摘掉） */
  async deleteGroup(name: string): Promise<number> {
    const target: string = name.trim();
    if (target.length === 0) {
      return 0;
    }
    try {
      const dao: RssSourceDao = this.requireDao();
      const all: RssSource[] = await dao.allSources();
      let n: number = 0;
      for (let i = 0; i < all.length; i++) {
        const src: RssSource = all[i];
        const members: string[] = RssViewModel.groupMembers(src.sourceGroup);
        if (members.indexOf(target) < 0) {
          continue;
        }
        const kept: string[] = members.filter((g: string): boolean => g !== target);
        src.sourceGroup = kept.join(',');
        await dao.update(src);
        n += 1;
      }
      await this.loadSources();
      this.lastMessage = `已删除分组「${target}」`;
      return n;
    } catch (raw) {
      this.lastMessage = `删除失败：${RssViewModel.reasonOf(raw)}`;
      return 0;
    }
  }

  /* ═══════════ 导入 / 导出 / 保存 ═══════════ */

  /**
   * 导入 JSON 文本。
   * overwrite=true 时同 url 覆盖；false 时跳过已存在的（对齐书源导入的两种去重策略）。
   */
  /** 内容看起来像 JSON 吗（去空白后以 [ 或 { 开头） */
  static looksLikeJson(text: string): boolean {
    const t: string = text === null || text === undefined ? '' : text.trim();
    return t.startsWith('[') || t.startsWith('{');
  }

  /** 从网址里取主机名，作为网页源的默认名称 */
  static hostOf(url: string): string {
    let s: string = url.trim();
    const schemeAt: number = s.indexOf('://');
    if (schemeAt >= 0) {
      s = s.substring(schemeAt + 3);
    }
    const slashAt: number = s.indexOf('/');
    if (slashAt >= 0) {
      s = s.substring(0, slashAt);
    }
    const qAt: number = s.indexOf('?');
    if (qAt >= 0) {
      s = s.substring(0, qAt);
    }
    return s.length > 0 ? s : url.trim();
  }

  /** 同一网址的常见写法（尾斜杠差异），用于去重匹配 */
  static urlVariants(url: string): string[] {
    const trimmed: string = url.trim();
    const bare: string = trimmed.replace(/\/+$/, '');
    const slashes: number = trimmed.length - bare.length;
    const maxSlashes: number = Math.max(slashes, 1);
    const out: string[] = [];
    for (let i = 0; i <= maxSlashes; i++) {
      out.push(bare + '/'.repeat(i));
    }
    return out;
  }

  /** 去掉尾斜杠后比较网址是否相同（兼容 https://a.com 与 https://a.com/ 的写法差异） */
  static sameWebUrl(a: string, b: string): boolean {
    return a.trim().replace(/\/+$/, '') === b.trim().replace(/\/+$/, '');
  }

  /** 该实体是否已经是目标网址的单网址源 */
  static isWebSourceFor(src: RssSource, url: string): boolean {
    return src.singleUrl && RssViewModel.sameWebUrl(RssViewModel.resolveSingleUrl(src), url);
  }

  /**
   * 该订阅源是否应按网页打开。
   *   · singleUrl=true：显式单网址源；
   *   · 或者既没有文章列表规则（ruleArticles）、也没有起始页 HTML（startHtml），
   *     且地址是 http(s)：这种源进文章列表必然是空的，直接按网页打开
   *     （兼容历史遗留的普通源与手工新建的纯网址源）。
   */
  static shouldOpenAsWeb(src: RssSource): boolean {
    if (src.singleUrl) {
      return true;
    }
    const url: string = src.sourceUrl.trim().toLowerCase();
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      return false;
    }
    return src.ruleArticles.trim().length === 0 && src.startHtml.trim().length === 0;
  }

  /**
   * 把已有订阅源就地升级为单网址源。
   * 沿用 src.sourceUrl 作为 sortUrl 的目标，避免尾斜杠写法不同导致库里出现两条同源记录，
   * 同时保留用户已设置的名称、分组、置顶、启用态等字段。
   */
  static upgradeToWebSource(src: RssSource, url: string): RssSource {
    src.singleUrl = true;
    src.sortUrl = '首页::' + src.sourceUrl;
    if (src.sourceName.trim().length === 0) {
      src.sourceName = RssViewModel.hostOf(url);
    }
    return src;
  }

  /**
   * 把一个「不是订阅源 JSON 的网址」存成单网址源。
   *
   * 对齐上游 singleUrl 语义：`singleUrl = true` + `sortUrl = '首页::<网址>'`，
   * 这样 `resolveSingleUrl()` 取 `::` 后半段就是这个网址，
   * `RssPage.openSource()` 判定为 http 开头的单网址源 → 进 RssReadPage 网页模式，
   * 点开就是网页本身。
   *
   * 返回 null 表示没有兜底成功（调用方继续走原来的报错路径）。
   *
   * 重复导入同一个网页地址时：
   *   · 若已是该网址的网页源 → 跳过，不重复插入；
   *   · 若此前按普通订阅源存过（singleUrl=false）→ **就地升级**为网页源，
   *     不再因为「已存在」而跳过，这样旧数据无需手动删除/重建也能恢复网页打开。
   * 尾斜杠差异（https://a.com 与 https://a.com/）按同一网址处理。
   */
  private async importAsWebSource(url: string,
    overwrite: boolean): Promise<RssSourceParseResult | null> {
    try {
      const dao: RssSourceDao = this.requireDao();
      const variants: string[] = RssViewModel.urlVariants(url);
      let existing: RssSource | null = null;
      for (let i = 0; i < variants.length; i++) {
        const candidate: RssSource | null = await dao.getByUrl(variants[i]);
        if (candidate !== null) {
          existing = candidate;
          break;
        }
      }
      if (existing !== null && !overwrite && RssViewModel.isWebSourceFor(existing, url)) {
        this.lastMessage = '该网址已存为网页源，已跳过';
        return null;
      }
      let upgraded: boolean = false;
      let src: RssSource;
      if (existing !== null) {
        src = existing;
        upgraded = !RssViewModel.isWebSourceFor(src, url);
      } else {
        src = new RssSource();
        src.sourceUrl = url;
        src.sourceName = RssViewModel.hostOf(url);
        src.enabled = true;
        src.articleStyle = 0;
      }
      // 单网址源：点开直接当网页看，不做规则解析；沿用已有主键避免尾斜杠重复条目
      RssViewModel.upgradeToWebSource(src, url);
      await dao.insert(src);
      await this.loadSources();
      const result: RssSourceParseResult = new RssSourceParseResult();
      result.sources.push(src);
      this.lastMessage = upgraded
        ? `已把「${src.sourceName}」升级为网页源，点开会按网页打开`
        : `内容不是订阅源 JSON，已存为单网址源「${src.sourceName}」，点开会按网页打开`;
      return result;
    } catch (raw) {
      console.error('[RSS] 网页源回退失败: ' + `${raw}`);
      return null;
    }
  }

  async importJson(text: string, overwrite: boolean): Promise<RssSourceParseResult> {
    // 支持粘贴订阅源 URL：https://legado.aoaostar.com/sources/xxx.json
    // 订阅源分享场景给的就是 URL，只支持裸 JSON 会让用户还得先自己下载。
    let payload: string = text.trim();
    // 记下「用户填的是网址」这件事：抓回来的内容不是订阅源 JSON 时要走网页源回退
    let sourceUrl: string = '';
    if (payload.startsWith('http://') || payload.startsWith('https://')) {
      sourceUrl = payload;
      try {
        payload = await HttpClient.getText(payload);
      } catch (e) {
        const failed: RssSourceParseResult = new RssSourceParseResult();
        const msg: string = e instanceof Error ? e.message : String(e);
        failed.issues.push(new RssSourceParseIssue(0, `URL 读取失败：${msg}`));
        this.lastMessage = `导入失败：${msg}`;
        return failed;
      }
    }
    const parsed: RssSourceParseResult = parseRssSources(payload);

    // ── 网址不是订阅源 JSON 时，存成「单网址源」而不是报错 ──
    // 用户的诉求很直接：填一个网页地址，也应该能保存下来，点开时像网页一样打开。
    // 判据用「内容是否以 [ 或 { 开头」而不是「解析是否失败」——
    // 后者会把真正的 JSON 语法错误也吞掉（那种情况仍应如实报错）。
    if (sourceUrl.length > 0 && parsed.isEmpty() && !RssViewModel.looksLikeJson(payload)) {
      const fallback: RssSourceParseResult | null =
        await this.importAsWebSource(sourceUrl, overwrite);
      if (fallback !== null) {
        return fallback;
      }
    }

    if (parsed.isEmpty()) {
      this.lastMessage = parsed.failCount() > 0
        ? `导入失败：${parsed.issues[0].reason}`
        : '没有可导入的订阅源';
      return parsed;
    }
    try {
      const dao: RssSourceDao = this.requireDao();
      let added: number = 0;
      let updated: number = 0;
      let skipped: number = 0;
      for (let i = 0; i < parsed.sources.length; i++) {
        const src: RssSource = parsed.sources[i];
        const exists: boolean = await dao.has(src.sourceUrl);
        if (exists && !overwrite) {
          skipped++;
          continue;
        }
        await dao.insert(src);
        if (exists) {
          updated++;
        } else {
          added++;
        }
      }
      await this.loadSources();
      this.lastMessage = `导入完成：新增 ${added}，覆盖 ${updated}，跳过 ${skipped}`;
    } catch (raw) {
      this.lastMessage = `导入失败：${RssViewModel.reasonOf(raw)}`;
    }
    return parsed;
  }

  /** 新建或更新单条订阅源（id/主键是 sourceUrl） */
  async saveSource(src: RssSource): Promise<boolean> {
    if (src.sourceUrl.trim().length === 0) {
      this.lastMessage = '订阅源地址不能为空';
      return false;
    }
    if (src.sourceName.trim().length === 0) {
      this.lastMessage = '订阅源名称不能为空';
      return false;
    }
    try {
      const dao: RssSourceDao = this.requireDao();
      const exists: boolean = await dao.has(src.sourceUrl);
      await dao.insert(src);
      await this.loadSources();
      this.lastMessage = exists ? '已保存修改' : '已新建订阅源';
      return true;
    } catch (raw) {
      this.lastMessage = `保存失败：${RssViewModel.reasonOf(raw)}`;
      return false;
    }
  }

  /** 导出全部订阅源为 JSON */
  exportJson(pretty: boolean): string {
    return exportRssSources(this.sources, pretty);
  }

  /** 新建空白订阅源 */
  blankSource(): RssSource {
    const s = new RssSource();
    s.enabled = true;
    return s;
  }

  /** 按 url 取完整实体（编辑页用） */
  findByUrl(url: string): RssSource | null {
    for (let i = 0; i < this.sources.length; i++) {
      if (this.sources[i].sourceUrl === url) {
        return this.sources[i];
      }
    }
    return null;
  }

  /**
   * 解析单网址源（singleUrl）真正要打开的网址 —— 对齐上游
   * RssViewModel.resolveSingleUrl（RssViewModel.kt:194-219）：
   *   · sortUrl 形如「首页::https://...」，取 :: 后半段；
   *   · @js: / <js> 规则本工程暂无 JS 引擎（RssSource 层明确只承载不解析），
   *     降级返回原 sourceUrl，不静默假装解析成功；
   *   · sortUrl 为空则用 sourceUrl。
   */
  static resolveSingleUrl(source: RssSource): string {
    const sortUrl: string = source.sortUrl.trim();
    if (sortUrl.length === 0) {
      return source.sourceUrl;
    }
    if (sortUrl.startsWith('@js:') || sortUrl.startsWith('<js>')) {
      return source.sourceUrl;
    }
    const sep: number = sortUrl.indexOf('::');
    return sep >= 0 ? sortUrl.substring(sep + 2).trim() : sortUrl;
  }
}
