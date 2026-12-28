/**
 * 阅读器动作注册表（GAP-P0-02）
 *
 * 对照上游：
 *   · `ReadMenuActionDefs.kt`          —— 顶栏动作定义
 *   · `sheet/ReaderMoreActionsSheet.kt` —— 更多菜单
 *   · 长按二级菜单 / 文本选择菜单
 *
 * ── 为什么要有这张表 ──
 * 改造前 ReaderPage 里是四条平行的 if 链（toolLabel / toolIcon / toolAccent / onReaderTool），
 * 加一个动作要改四处，且「顶栏有哪些」「更多菜单有哪些」散落在 build() 里，
 * 排序靠写死顺序、无法持久化。后续 AI 阅读能力（UI-069）与进度同步（UI-092）
 * 都要往菜单里加动作，没有注册表会继续膨胀。
 *
 * ── 设计约束 ──
 * 1. **单一真相源**：顶栏 / 更多菜单 / 长按二级菜单都从本表取，页面只做渲染与分发。
 * 2. **诚实能力边界**：`implemented === false` 的项 UI 必须灰显，
 *    绝不伪装成可用（本工程既有约定，见 HANDOFF-GAP.md §9「设计取舍」）。
 * 3. **不重复入口**：`inTopBar === true` 的动作一律 `inMoreMenu: false` ——
 *    底栏已经能点到的东西，不该在「更多」里再出现一次（2026-12-08 用户明确要求）。
 *    反过来说，某个动作从底栏撤下时必须留在更多菜单里，否则功能就没有入口了。
 * 4. **纯逻辑、零 UI 依赖**：不 import 任何 ArkUI/@ohos 模块，
 *    因此可以在 Node 里用 test/ai_test_util.js 的 loadEts 直接单测。
 * 5. **可排序可持久化**：用户拖动排序后 serialize() 成字符串存 prefs，启动时 restore()。
 */

/* ══════════════════════════════════════════════════════════════
   分组
   ══════════════════════════════════════════════════════════════ */

/** 导航类：返回、目录 */
export const ACTION_GROUP_NAV: string = 'nav';
/** 文本类：搜索、翻译、繁简、字体 */
export const ACTION_GROUP_TEXT: string = 'text';
/** 显示类：主题、背景、护眼、翻页、沉浸 */
export const ACTION_GROUP_VIEW: string = 'view';
/** 工具类：书签、缓存、替换、换源、词典 */
export const ACTION_GROUP_TOOL: string = 'tool';
/** AI 类：对话、书源调试、知识库 */
export const ACTION_GROUP_AI: string = 'ai';
/** 数据类：阅读概览、进度同步、导出 */
export const ACTION_GROUP_DATA: string = 'data';

/** 分组显示顺序与中文名（更多菜单按此分组渲染） */
export const ACTION_GROUP_ORDER: string[] = [
  ACTION_GROUP_NAV,
  ACTION_GROUP_TEXT,
  ACTION_GROUP_VIEW,
  ACTION_GROUP_TOOL,
  ACTION_GROUP_AI,
  ACTION_GROUP_DATA,
];

export const ACTION_GROUP_LABELS: Map<string, string> = new Map<string, string>([
  [ACTION_GROUP_NAV, '导航'],
  [ACTION_GROUP_TEXT, '文本'],
  [ACTION_GROUP_VIEW, '显示'],
  [ACTION_GROUP_TOOL, '工具'],
  [ACTION_GROUP_AI, 'AI'],
  [ACTION_GROUP_DATA, '数据'],
]);

/* ══════════════════════════════════════════════════════════════
   动作定义
   ══════════════════════════════════════════════════════════════ */

export interface ReaderAction {
  /** 稳定标识，持久化排序时用它（不要用中文 label） */
  id: string;
  /** 按钮文案 */
  label: string;
  /** HIcon 图标名（必须在 HarmonyIcon 的 SYMBOL_MAP / ICON_PATHS 里有） */
  icon: string;
  /** 所属分组，见 ACTION_GROUP_* */
  group: string;
  /** 默认排序权重，小的在前 */
  order: number;
  /** 是否出现在阅读器顶栏 */
  inTopBar: boolean;
  /** 是否出现在「更多」菜单 */
  inMoreMenu: boolean;
  /** 是否出现在长按二级菜单 */
  inLongPress: boolean;
  /** 是否已接实现。false = UI 灰显，点了给「尚未实现」提示 */
  implemented: boolean;
  /**
   * 未实现时角标上显示的字（默认「未实现」）。
   *
   * 有些项不是「没做」而是「底层做了、某个环节没接上」，笼统写「未实现」会误导
   * 接手人以为整套能力都空着。这时可以自定义角标（例如「未接入」），
   * actionDisabledReason() 的 toast 也会用同一个词。当前表里没有用到它的项。
   */
  pendingText?: string;
  /** 是否需要当前章节正文（无章节时灰显） */
  needsChapter: boolean;
  /** 长按/悬浮时的一句话说明 */
  desc: string;
}

/**
 * 全量动作表。
 *
 * `implemented` 的判定标准：ReaderPage 里**确实存在对应私有方法**且被调通。
 * 判定依据写在各条注释里，接手人改动前先 grep 确认。
 */
export const READER_ACTIONS: ReaderAction[] = [
  /* ── 导航 ── */
  {
    id: 'back', label: '返回', icon: 'back', group: ACTION_GROUP_NAV, order: 0,
    inTopBar: true, inMoreMenu: false, inLongPress: false,
    implemented: true, needsChapter: false,
    desc: '退出阅读页并保存当前进度',
  },
  {
    id: 'toc', label: '目录', icon: 'list', group: ACTION_GROUP_NAV, order: 1,
    // 底栏常驻，更多里不再重复（2026-12-08 去重规则：inTopBar 的一律不进更多）
    inTopBar: true, inMoreMenu: false, inLongPress: false,
    implemented: true, needsChapter: false,
    desc: '打开章节目录，可跳章、可标记已读',
  },

  /* ── 文本 ── */
  {
    id: 'search', label: '搜正文', icon: 'search', group: ACTION_GROUP_TEXT, order: 10,
    inTopBar: true, inMoreMenu: false, inLongPress: false,
    implemented: true, needsChapter: true,
    desc: '在当前书全文里搜索关键词',
  },
  {
    id: 'translate', label: '翻译', icon: 'dictionary', group: ACTION_GROUP_TEXT, order: 11,
    // 2026-12-08：底栏第三格由「翻译」换成「分享」，翻译退到更多菜单作为唯一入口。
    // 注意不能把它同时删掉 —— 正文翻译是已实现能力（openTranslate），删了就没地方进。
    inTopBar: false, inMoreMenu: true, inLongPress: false,
    implemented: true, needsChapter: true,
    desc: '翻译本章，可切换翻译引擎',
  },
  {
    id: 'dictionary', label: '词典', icon: 'info', group: ACTION_GROUP_TEXT, order: 12,
    inTopBar: false, inMoreMenu: true, inLongPress: true,
    implemented: true, needsChapter: true,
    desc: '查选中词或自定义词',
  },
  {
    id: 'chinese_convert', label: '繁简转换', icon: 'refresh', group: ACTION_GROUP_TEXT, order: 13,
    inTopBar: false, inMoreMenu: true, inLongPress: false,
    implemented: true, needsChapter: true,
    desc: '简繁互换，切换后重读本章',
  },
  {
    id: 'font_family', label: '字体', icon: 'edit', group: ACTION_GROUP_TEXT, order: 14,
    inTopBar: false, inMoreMenu: true, inLongPress: false,
    implemented: true, needsChapter: false,
    desc: '切换正文字体（http 字体静默跳过）',
  },

  /* ── 显示 ── */
  {
    id: 'settings', label: '设置', icon: 'settings', group: ACTION_GROUP_VIEW, order: 20,
    inTopBar: true, inMoreMenu: false, inLongPress: false,
    implemented: true, needsChapter: false,
    desc: '字号、行距、缩进、背景、边距等阅读设置',
  },
  {
    id: 'page_flip', label: '翻页动画', icon: 'refresh', group: ACTION_GROUP_VIEW, order: 21,
    inTopBar: false, inMoreMenu: true, inLongPress: false,
    implemented: true, needsChapter: false,
    desc: '下拉选择翻页动画（覆盖 / 滑动 / 视差 / 淡入淡出 / 滚动 / 仿真 / 卷曲）',
  },
  {
    id: 'theme', label: '主题', icon: 'star', group: ACTION_GROUP_VIEW, order: 22,
    inTopBar: false, inMoreMenu: true, inLongPress: false,
    implemented: true, needsChapter: false,
    desc: '切换阅读主题配色',
  },
  {
    id: 'eye_care', label: '护眼', icon: 'info', group: ACTION_GROUP_VIEW, order: 23,
    inTopBar: false, inMoreMenu: true, inLongPress: false,
    implemented: true, needsChapter: false,
    desc: '降低蓝光/调暗正文',
  },
  {
    id: 'auto_turn', label: '自动翻页', icon: 'play', group: ACTION_GROUP_VIEW, order: 24,
    inTopBar: false, inMoreMenu: true, inLongPress: false,
    implemented: true, needsChapter: true,
    desc: '按设定间隔自动翻页，可调 5~300 秒',
  },
  {
    id: 'full_screen', label: '沉浸模式', icon: 'image', group: ACTION_GROUP_VIEW, order: 25,
    inTopBar: false, inMoreMenu: true, inLongPress: false,
    implemented: true, needsChapter: false,
    desc: '进入阅读默认开启，隐藏状态栏与导航栏；关闭后恢复，退出阅读页自动复位',
  },
  {
    id: 'keep_screen_on', label: '屏幕常亮', icon: 'play', group: ACTION_GROUP_VIEW, order: 26,
    inTopBar: false, inMoreMenu: true, inLongPress: false,
    implemented: true, needsChapter: false,
    desc: '阅读时禁止熄屏，设置里同步保存',
  },

  /* ── 工具 ── */
  {
    id: 'readaloud', label: '朗读', icon: 'audio', group: ACTION_GROUP_TOOL, order: 29,
    inTopBar: true, inMoreMenu: false, inLongPress: false,
    implemented: true, needsChapter: true,
    desc: '用系统 TTS 或云引擎朗读本章',
  },
  {
    id: 'bookmark', label: '书签', icon: 'bookmark', group: ACTION_GROUP_TOOL, order: 30,
    inTopBar: true, inMoreMenu: false, inLongPress: false,
    implemented: true, needsChapter: true,
    desc: '在当前位置加书签',
  },
  {
    id: 'bookmark_list', label: '书签列表', icon: 'bookmark', group: ACTION_GROUP_TOOL, order: 31,
    inTopBar: false, inMoreMenu: true, inLongPress: false,
    implemented: true, needsChapter: false,
    desc: '查看并跳转到本书所有书签',
  },
  {
    id: 'cache_chapter', label: '缓存本章', icon: 'download', group: ACTION_GROUP_TOOL, order: 32,
    inTopBar: false, inMoreMenu: true, inLongPress: false,
    implemented: true, needsChapter: true,
    desc: '把本章正文缓存到本地，进度在下载页看',
  },
  {
    id: 'cache_all', label: '缓存全本', icon: 'storage', group: ACTION_GROUP_TOOL, order: 33,
    inTopBar: false, inMoreMenu: true, inLongPress: false,
    implemented: true, needsChapter: false,
    desc: '后台缓存整本书，已缓存的章节自动跳过',
  },
  {
    id: 'replace_rule', label: '替换净化', icon: 'filter', group: ACTION_GROUP_TOOL, order: 34,
    inTopBar: false, inMoreMenu: true, inLongPress: false,
    // 2026-12-08 复核：正文净化其实**已经接入** —— ReadBookViewModel 的
    // loadReplaceRules() → 正文处理流水线会跑规则，effectiveReplaceNames 还能列出
    // 本章命中了哪几条；点这一项会提示命中情况并打开 ReplaceRulePage 编辑。
    // 旧说明「DAO 已就绪，阅读器未接入」是历史残留，用户看到「未接入」会以为功能白点了，
    // 因此改成与实现一致的说明。别再把它标 implemented:false 或加「未接入」角标。
    implemented: true, needsChapter: true,
    desc: '替换规则已在正文生效；查看本章命中的规则并编辑',
  },
  {
    id: 'change_source', label: '换源', icon: 'source', group: ACTION_GROUP_TOOL, order: 35,
    inTopBar: false, inMoreMenu: true, inLongPress: false,
    implemented: true, needsChapter: false,
    desc: '换一个书源继续读（入口在书籍详情页）',
  },
  {
    id: 'chapter_in_browser', label: '浏览器打开', icon: 'discover', group: ACTION_GROUP_TOOL, order: 36,
    inTopBar: false, inMoreMenu: true, inLongPress: false,
    implemented: true, needsChapter: true,
    desc: '用系统浏览器打开当前章原始链接',
  },
  {
    id: 'share', label: '分享', icon: 'share', group: ACTION_GROUP_TOOL, order: 37,
    // 2026-12-08：进了底栏动作行（第 7 格，位置编排见 ReaderPage 的 readerTool 调用顺序），
    // 因此从更多菜单移除，避免同一入口出现两次。
    inTopBar: true, inMoreMenu: false, inLongPress: false,
    implemented: true, needsChapter: true,
    desc: '调起系统分享面板（微信/QQ/邮件/中转站等）；没有可用目标时退化为复制链接',
  },
  {
    id: 'sourceCustom', label: '源自定义', icon: 'source', group: ACTION_GROUP_TOOL, order: 38,
    // 只有当前书源声明了 customButton 时才有意义：页面会在书源确定后
    // 调 setHidden('sourceCustom', !customButton)，其他书源下整项不出现。
    inTopBar: false, inMoreMenu: true, inLongPress: false,
    implemented: true, needsChapter: true,
    desc: '触发书源自定义按钮（书源声明 customButton 时由 callBackJs 的 clickCustomButton 事件处理）',
  },

  /* ── AI ── */
  {
    id: 'ai_chat', label: 'AI 对话', icon: 'ai', group: ACTION_GROUP_AI, order: 40,
    inTopBar: false, inMoreMenu: true, inLongPress: true,
    implemented: true, needsChapter: false,
    desc: '带当前书/章节上下文开新对话',
  },
  {
    id: 'source_debug', label: '书源调试', icon: 'source', group: ACTION_GROUP_AI, order: 41,
    inTopBar: false, inMoreMenu: true, inLongPress: false,
    implemented: true, needsChapter: false,
    desc: '打开规则调试页，可试跑当前书的书源',
  },

  /* ── 数据 ── */
  {
    id: 'read_stats', label: '阅读概览', icon: 'history', group: ACTION_GROUP_DATA, order: 50,
    inTopBar: false, inMoreMenu: true, inLongPress: false,
    implemented: true, needsChapter: false,
    desc: '查看本书与全局阅读统计',
  },
  {
    id: 'list_marks', label: '查看划线', icon: 'bookmark', group: ACTION_GROUP_DATA, order: 50.5,
    inTopBar: false, inMoreMenu: true, inLongPress: false,
    implemented: true, needsChapter: false,
    desc: '列表查看本书全部划线与笔记，点击跳到对应章节',
  },
  {
    id: 'export_marks', label: '导出划线', icon: 'download', group: ACTION_GROUP_DATA, order: 51,
    inTopBar: false, inMoreMenu: true, inLongPress: false,
    implemented: true, needsChapter: false,
    desc: '打开划线列表，可选导出 Markdown / JSON',
  },
  /* 「进度同步」原本是本表唯一一个 implemented:false 的数据项，已删除：
     它和「整库备份 / WebDAV 恢复」能力重叠 —— 备份 JSON 里本就带 durChapterIndex，
     单独一个「同步这一本书进度」的入口既没有后端封装，也会让用户以为两套机制并存。
     真正需要单书同步时，应在备份能力上做成「推送/拉取」而不是常驻一个灰项。 */
];

/* ══════════════════════════════════════════════════════════════
   文本选择菜单（GAP-P0-02 交付物之一，GAP-P0-03 的入口）
   ══════════════════════════════════════════════════════════════ */

export interface TextSelectAction {
  id: string;
  label: string;
  /** 是否需要已经选中文本 */
  needsSelection: boolean;
  /** 是否已接实现 */
  implemented: boolean;
  desc: string;
}

/**
 * 长按正文选中文本后的菜单项。
 *
 * 注意：`highlight` / `note` 两项是 GAP-P0-03（标注链）的入口，
 * 本表先把入口定义出来并标 implemented=false，等 P0-03 接上 DAO 后翻转即可，
 * 不要在 P0-03 里另建一张表。
 */
export const TEXT_SELECT_ACTIONS: TextSelectAction[] = [
  {
    id: 'copy', label: '复制', needsSelection: true, implemented: true,
    desc: '复制选中文本到剪贴板',
  },
  {
    id: 'search_in_book', label: '书内搜索', needsSelection: true, implemented: true,
    desc: '在本书全文搜索选中文本',
  },
  {
    id: 'dictionary', label: '词典', needsSelection: true, implemented: true,
    desc: '查选中词的释义',
  },
  {
    id: 'translate', label: '翻译', needsSelection: true, implemented: true,
    desc: '翻译选中文本',
  },
  {
    id: 'ai_ask', label: '问 AI', needsSelection: true, implemented: true,
    desc: '把选中文本作为问题上下文发给 AI',
  },
  {
    id: 'highlight', label: '划线', needsSelection: true, implemented: true,
    desc: '给选中文本加划线/高亮，可跨次打开仍保留',
  },
  {
    id: 'note', label: '写笔记', needsSelection: true, implemented: true,
    desc: '为选中文本添加备注，列表页可回看',
  },
];

/* ══════════════════════════════════════════════════════════════
   注册表
   ══════════════════════════════════════════════════════════════ */

/** 排序持久化分隔符（存 prefs 字符串：`back,toc,search,...`） */
export const ACTION_ORDER_SPLIT: string = ',';

export class ReaderActionRegistry {
  private defs: ReaderAction[];
  /** id → 当前排序权重（用户拖动后覆盖默认 order） */
  private orderMap: Map<string, number> = new Map<string, number>();
  /** id → 动作，查表用 */
  private byId: Map<string, ReaderAction> = new Map<string, ReaderAction>();
  /** 运行时隐藏的动作 id（见 setHidden） */
  private hiddenIds: Set<string> = new Set<string>();

  /**
   * @param defs 默认动作表。一般传 READER_ACTIONS，单测可传自制小表。
   */
  constructor(defs?: ReaderAction[]) {
    this.defs = defs === undefined ? READER_ACTIONS : defs;
    for (let i = 0; i < this.defs.length; i++) {
      const a: ReaderAction = this.defs[i];
      this.byId.set(a.id, a);
      this.orderMap.set(a.id, a.order);
    }
  }

  /** 全量动作（按当前排序） */
  all(): ReaderAction[] {
    return this.sorted(this.defs.slice(0));
  }

  /** 按 id 取动作；不存在返回 undefined */
  get(id: string): ReaderAction | undefined {
    return this.byId.get(id);
  }

  /** 是否存在该 id */
  has(id: string): boolean {
    return this.byId.has(id);
  }

  /** 顶栏动作（按当前排序） */
  topBar(): ReaderAction[] {
    return this.sorted(this.defs.filter((a: ReaderAction): boolean => a.inTopBar));
  }

  /** 更多菜单动作（按当前排序） */
  moreMenu(): ReaderAction[] {
    return this.sorted(this.defs.filter((a: ReaderAction): boolean => a.inMoreMenu));
  }

  /** 长按二级菜单动作（按当前排序） */
  longPress(): ReaderAction[] {
    return this.sorted(this.defs.filter((a: ReaderAction): boolean => a.inLongPress));
  }

  /**
   * 更多菜单按分组聚合，组内按排序，组间按 ACTION_GROUP_ORDER。
   * 返回数组而非 Map：ArkUI 的 ForEach 处理数组更直接。
   */
  moreMenuGrouped(): ReaderActionGroup[] {
    const out: ReaderActionGroup[] = [];
    for (let g = 0; g < ACTION_GROUP_ORDER.length; g++) {
      const gid: string = ACTION_GROUP_ORDER[g];
      const items: ReaderAction[] =
        this.sorted(this.defs.filter((a: ReaderAction): boolean =>
          a.inMoreMenu && a.group === gid && !this.isHidden(a.id)));
      if (items.length > 0) {
        const label: string = ACTION_GROUP_LABELS.get(gid) ?? gid;
        out.push({ group: gid, label: label, items: items });
      }
    }
    return out;
  }

  /**
   * 运行时隐藏某个动作（不是删除：settings 保存的排序/可见性仍要能恢复）。
   *
   * 用途：`sourceCustom`（书源自定义按钮）只有在当前书源声明了 `customButton`
   * 时才有意义，其他书源下应该整项不出现，而不是灰显一个永远点不动的按钮。
   */
  setHidden(id: string, hidden: boolean): void {
    if (hidden) {
      this.hiddenIds.add(id);
    } else {
      this.hiddenIds.delete(id);
    }
  }

  /** 该动作当前是否被运行时隐藏 */
  isHidden(id: string): boolean {
    return this.hiddenIds.has(id);
  }

  /** 某分组下的动作 */
  byGroup(group: string): ReaderAction[] {
    return this.sorted(this.defs.filter((a: ReaderAction): boolean => a.group === group));
  }

  /** 已实现的动作数（用于诚实统计，别把未实现的算进去） */
  implementedCount(): number {
    return this.defs.filter((a: ReaderAction): boolean => a.implemented).length;
  }

  /** 未实现的动作数 */
  pendingCount(): number {
    return this.defs.filter((a: ReaderAction): boolean => !a.implemented).length;
  }

  /* ── 排序 ── */

  /** 把 id 在其「可排序范围」内上移一位。返回是否真的移动了 */
  moveUp(id: string): boolean {
    const scope: ReaderAction[] = this.scopeOf(id);
    const idx: number = this.indexOf(scope, id);
    if (idx <= 0) {
      return false;
    }
    return this.swapByList(scope, idx, idx - 1);
  }

  /** 下移一位 */
  moveDown(id: string): boolean {
    const scope: ReaderAction[] = this.scopeOf(id);
    const idx: number = this.indexOf(scope, id);
    if (idx < 0 || idx >= scope.length - 1) {
      return false;
    }
    return this.swapByList(scope, idx, idx + 1);
  }

  /**
   * 按给定 id 顺序重排（拖动排序落地用）。
   * 只影响传入的 id，未传入的保持原相对位置。
   * 返回 false 表示入参里有未知 id（此时不做任何改动，避免部分生效）。
   */
  setOrder(orderedIds: string[]): boolean {
    for (let i = 0; i < orderedIds.length; i++) {
      if (!this.byId.has(orderedIds[i])) {
        return false;
      }
    }
    // 以 10 为步长重新分配，留出插入空间
    for (let i = 0; i < orderedIds.length; i++) {
      this.orderMap.set(orderedIds[i], i * 10);
    }
    return true;
  }

  /** 恢复默认排序 */
  resetOrder(): void {
    for (let i = 0; i < this.defs.length; i++) {
      this.orderMap.set(this.defs[i].id, this.defs[i].order);
    }
  }

  /** 当前排序是否与默认一致 */
  isDefaultOrder(): boolean {
    for (let i = 0; i < this.defs.length; i++) {
      const a: ReaderAction = this.defs[i];
      if (this.orderMap.get(a.id) !== a.order) {
        return false;
      }
    }
    return true;
  }

  /* ── 持久化 ── */

  /** 序列化成 `id1,id2,...`（按顶栏顺序；只存用户可能排序的那部分） */
  serialize(): string {
    const ids: string[] = this.topBar().map((a: ReaderAction): string => a.id);
    return ids.join(ACTION_ORDER_SPLIT);
  }

  /**
   * 从字符串恢复排序。
   * 容错：空串 / 未知 id / 重复 id 都忽略，不抛异常（prefs 可能被手改）。
   * @returns 是否成功应用了至少一个有效 id
   */
  restore(raw: string): boolean {
    if (raw === undefined || raw === null || raw.length === 0) {
      return false;
    }
    const parts: string[] = raw.split(ACTION_ORDER_SPLIT);
    const seen: Set<string> = new Set<string>();
    const ids: string[] = [];
    for (let i = 0; i < parts.length; i++) {
      const id: string = parts[i].trim();
      if (id.length === 0 || !this.byId.has(id) || seen.has(id)) {
        continue;
      }
      seen.add(id);
      ids.push(id);
    }
    if (ids.length === 0) {
      return false;
    }
    this.setOrder(ids);
    return true;
  }

  /* ── 内部 ── */

  private sorted(list: ReaderAction[]): ReaderAction[] {
    return list.sort((a: ReaderAction, b: ReaderAction): number => {
      const oa: number = this.orderMap.get(a.id) ?? a.order;
      const ob: number = this.orderMap.get(b.id) ?? b.order;
      if (oa !== ob) {
        return oa - ob;
      }
      // 同权重时用 id 稳定排序，保证多次调用结果一致（便于断言与 diff）
      return a.id < b.id ? -1 : (a.id > b.id ? 1 : 0);
    });
  }

  /** 该 id 参与哪个可视列表的排序：顶栏优先，其次更多菜单 */
  private scopeOf(id: string): ReaderAction[] {
    const a: ReaderAction | undefined = this.byId.get(id);
    if (a === undefined) {
      return [];
    }
    if (a.inTopBar) {
      return this.topBar();
    }
    if (a.inMoreMenu) {
      return this.moreMenu();
    }
    return this.all();
  }

  private indexOf(list: ReaderAction[], id: string): number {
    for (let i = 0; i < list.length; i++) {
      if (list[i].id === id) {
        return i;
      }
    }
    return -1;
  }

  /** 交换 list 里两个位置，并把新顺序写进 orderMap */
  private swapByList(list: ReaderAction[], i: number, j: number): boolean {
    if (i < 0 || j < 0 || i >= list.length || j >= list.length) {
      return false;
    }
    const ids: string[] = list.map((a: ReaderAction): string => a.id);
    const tmp: string = ids[i];
    ids[i] = ids[j];
    ids[j] = tmp;
    this.setOrder(ids);
    return true;
  }
}

/** moreMenuGrouped() 的返回元素 */
export interface ReaderActionGroup {
  group: string;
  label: string;
  items: ReaderAction[];
}

/* ══════════════════════════════════════════════════════════════
   便捷判定（页面渲染用）
   ══════════════════════════════════════════════════════════════ */

/**
 * 动作当前是否可点。
 * @param a 动作定义
 * @param hasChapter 当前是否已有章节正文
 */
export function actionEnabled(a: ReaderAction, hasChapter: boolean): boolean {
  if (!a.implemented) {
    return false;
  }
  if (a.needsChapter && !hasChapter) {
    return false;
  }
  return true;
}

/**
 * 不可点时的原因文案（给 toast 用，避免用户点了没反应又不知道为什么）。
 * 可点返回空串。
 */
export function actionDisabledReason(a: ReaderAction, hasChapter: boolean): string {
  if (!a.implemented) {
    // 有 pendingText 就用它（如「未接入」），否则用默认措辞
    return a.pendingText === undefined
      ? `「${a.label}」尚未实现`
      : `「${a.label}」${a.pendingText}`;
  }
  if (a.needsChapter && !hasChapter) {
    return `「${a.label}」需要先加载章节`;
  }
  return '';
}
