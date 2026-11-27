/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/HighlightRule.kt（9648 字节）
 * 表：highlightRules（见 data/db/Schema.ets 的 SQL_CREATE_HIGHLIGHT_RULE，40 列，主键 id）
 *
 * 差异（逐条对照 Kotlin）：
 *   · Kotlin data class + Room @Entity → 普通 class，无参 + 字段全默认值
 *     （relationalStore 反序列化：列顺序先按下表，再 new 出实例逐列覆盖）
 *   · 主键 `id: String = Uuid.random().toString()` → 本文件内 randomUuid()（不 import @kit.ArkTS，
 *     避免给实体层引入 SDK 依赖；id 只用于行标识，不参与任何安全判定）
 *   · Kotlin 的 `Int?` 颜色列（null = 未设置 / 不描边 / 跟随浅色）→ ArkTS **可选字段 `?: number`**，
 *     `undefined` ≡ Kotlin 的 null。这里**不用** -1 之类的哨兵值：ARGB 是 32 位整数，
 *     0xFFFFFFFF 本身就是合法颜色（不透明白），哨兵会与真实颜色撞车。
 *     入库时 undefined → 绑定 null（见 data/db 层），读出 NULL → 赋 undefined。
 *   · `String?` 列（underlineSvgPath / bgImage / configName / fontPath）→ `string`，
 *     '' ≡ Kotlin 的 null / 空白（本项目既有实体（Book.ets / BookChapter.ets）同一口径）
 *   · `Float` → number；`Boolean` → boolean；Kotlin companion 里的 TARGET_* → 导出常量
 *   · `colorsFor()` 返回的 HighlightRuleColors 是**派生视图**（不是新表列），字段同样可选
 *   · `previewHitRange(): Pair<Int,Int>?` → HighlightTextRange | undefined
 *   · 新增 compilePattern()（legado 在 reader 侧内联 new Regex，这里收口，编译失败返回 undefined）
 *   · `copyWithNewId()` 用本地 randomUuid() 重生成主键，等价 Kotlin copy(id = Uuid.random())
 *   · 判等按主键 id（Kotlin data class 是全字段 equals；实体在列表/编辑场景只关心同一条记录，
 *     与 HighlightTagRule / RssSource 的判等口径保持一致）
 *
 * 本文件零 import。
 */

// ─────────────────────────── 作用范围（Kotlin companion TARGET_*） ───────────────────────────

/** 作用于标题 + 正文 */
export const HIGHLIGHT_TARGET_ALL: number = 0;
/** 只作用于标题 */
export const HIGHLIGHT_TARGET_TITLE: number = 1;
/** 只作用于正文 */
export const HIGHLIGHT_TARGET_BODY: number = 2;

// ─────────────────────────── 下划线/装饰线样式（underlineMode 列） ───────────────────────────

export const HIGHLIGHT_UNDERLINE_NONE: number = 0;
export const HIGHLIGHT_UNDERLINE_SOLID: number = 1;
export const HIGHLIGHT_UNDERLINE_DASHED: number = 2;
export const HIGHLIGHT_UNDERLINE_WAVY: number = 3;
export const HIGHLIGHT_UNDERLINE_DOUBLE: number = 4;
/** 自定义 SVG 路径，路径取 underlineSvgPath 列 */
export const HIGHLIGHT_UNDERLINE_SVG: number = 5;
export const HIGHLIGHT_UNDERLINE_STRIKE: number = 6;
export const HIGHLIGHT_UNDERLINE_GLOW: number = 7;

// ─────────────────────────── 背景图铺法（bgImageFit 列） ───────────────────────────

/** 平铺 */
export const HIGHLIGHT_BG_FIT_TILE: number = 0;
/** 拉伸填满 */
export const HIGHLIGHT_BG_FIT_STRETCH: number = 1;
/** 裁剪填满 */
export const HIGHLIGHT_BG_FIT_CROP: number = 2;
/** 九宫格（边距取 npLeft/npRight/npTop/npBottom） */
export const HIGHLIGHT_BG_FIT_NINE_SLICE: number = 3;

// ─────────────────────────── 预览示例句（Kotlin companion） ───────────────────────────

/**
 * 固定的预览示例句（与上游逐字一致）。
 * 引号外留着「张三：」和「他惊了！」，命中字距、命中行行距、背景图四周一圈都有相邻的字可以参照；
 * 折成多行是为了让边框、命中行行距这类跨行才看得全的参数在预览里能看出来。
 */
export const HIGHLIGHT_DEFAULT_SAMPLE_TEXT: string =
  '张三：我是李四。他惊了！他从没想过会在这里碰上老同学，一时竟不知道说什么好，' +
  '旁边的王五看得直乐，这一幕他可等了很久了。';

/** 上面那句里被上样的那一段（规则编辑的每一项改动都保证落在它上面） */
export const HIGHLIGHT_SAMPLE_HIT_TEXT: string = '我是李四。';

// ─────────────────────────── 派生视图类型（非表列） ───────────────────────────

/**
 * colorsFor() 的产物：已按阅读模式解析过的四栏颜色。
 * 独立成类型是为了让「深色跟随浅色」这条回落只存在一处；渲染侧拿到的永远是最终值。
 * `undefined` ≡ Kotlin 的 null（该栏不绘制）。
 */
export interface HighlightRuleColors {
  textColor?: number;
  bgColor?: number;
  borderColor?: number;
  underlineColor?: number;
}

/** 下划线/装饰线视图（mode 见 HIGHLIGHT_UNDERLINE_*） */
export interface HighlightUnderlineStyle {
  mode: number;
  /** undefined = 用正文字色 */
  color?: number;
  /** 粗细（dp） */
  width: number;
  /** 与文字基线/底线之间的偏移（dp） */
  offset: number;
  /** mode = HIGHLIGHT_UNDERLINE_SVG 时的路径；'' = 未设置 */
  svgPath: string;
}

/** 背景图视图 */
export interface HighlightBgImageStyle {
  /** 图片路径/URL；'' = 没有背景图 */
  path: string;
  /** 铺法，见 HIGHLIGHT_BG_FIT_* */
  fit: number;
  /** 缩放系数，1 = 原始尺寸 */
  scale: number;
}

/**
 * 九宫格视图：左/右/上/下四条边距 + 手工九宫格开关 + 中间格左右两端的长度偏移。
 * 拆成左右两项是因为气泡两端要分别对齐，一个对称偏移调不动。
 */
export interface HighlightNineSlice {
  left: number;
  right: number;
  top: number;
  bottom: number;
  /** true = 用户手工给定四边，false = 由 bgImageScale 自动推 */
  manual: boolean;
  /** 中间格往左多拉（负值往回收），dp */
  bgLengthOffsetLeft: number;
  /** 中间格往右多拉（负值往回收），dp */
  bgLengthOffsetRight: number;
}

/** 字形视图 */
export interface HighlightTextStyle {
  /** 自定义字体路径；'' = 用全局字体 */
  fontPath: string;
  /** 字重（100~900，常规 400） */
  fontWeight: number;
  italic: boolean;
  /** 字号偏移，>0 变大，单位 sp */
  fontSizeOffset: number;
}

/** 命中段落间距视图（dp），只落在命中段的段首/段尾与命中行上 */
export interface HighlightHitSpacing {
  letterSpacingBefore: number;
  letterSpacingAfter: number;
  lineSpacingTop: number;
  lineSpacingBottom: number;
}

/** 作用范围 + 正则（对应 pattern / targetScope 两列，成套使用） */
export interface HighlightScope {
  /** 见 HIGHLIGHT_TARGET_* */
  scope: number;
  /** 正则源码；'' 表示「命中全部」（displayPattern() 回退 '.*'） */
  pattern: string;
}

/** 示例句中命中段的下标区间 [start, end) */
export interface HighlightTextRange {
  start: number;
  end: number;
}

// ─────────────────────────── 主实体 ───────────────────────────

/**
 * 高亮划线规则。
 * 一行 = 一条规则：正则 + 作用范围 + 一整套绘制样式（颜色/下划线/背景图/九宫格/字形/间距）。
 * 列都是原生列（不是 JSON），故不需要 Room TypeConverter 那种 xxxJson 往返。
 */
export class HighlightRule {
  /** 主键（TEXT）。Kotlin 默认 Uuid.random() */
  id: string = randomUuid();

  /** 规则名 */
  name: string = '';

  /** 命中正则（源码字符串，编译见 compilePattern()） */
  pattern: string = '';

  /** 预览示例句；'' 时 normalizedSampleText() 回退 HIGHLIGHT_DEFAULT_SAMPLE_TEXT */
  sampleText: string = '';

  /** 作用范围，见 HIGHLIGHT_TARGET_* */
  targetScope: number = HIGHLIGHT_TARGET_ALL;

  /** 是否启用 */
  enabled: boolean = true;

  /** 同一作用范围内的叠加顺序，值小的先画 */
  position: number = 0;

  /** 字色（ARGB）；undefined = 不改字色 */
  textColor?: number;

  /** 背景色（ARGB）；undefined = 不填充 */
  bgColor?: number;

  /** 下划线模式，见 HIGHLIGHT_UNDERLINE_* */
  underlineMode: number = HIGHLIGHT_UNDERLINE_NONE;

  /** 下划线颜色；undefined = 跟随 textColor */
  underlineColor?: number;

  /** 下划线粗细（dp） */
  underlineWidth: number = 1;

  /** 下划线与文字的偏移（dp） */
  underlineOffset: number = 2;

  /** underlineMode = SVG 时的路径数据；'' = 未设置 */
  underlineSvgPath: string = '';

  /** 背景图路径/URL；'' = 无背景图 */
  bgImage: string = '';

  /** 背景图铺法，见 HIGHLIGHT_BG_FIT_* */
  bgImageFit: number = HIGHLIGHT_BG_FIT_TILE;

  /** 背景图缩放，1 = 原始尺寸 */
  bgImageScale: number = 1;

  /** 关联的排版配置名（把高亮固定到某套字号/行距上）；'' = 不限 */
  configName: string = '';

  /** 自定义字体路径；'' = 用全局字体 */
  fontPath: string = '';

  /** 字重，常规 400 */
  fontWeight: number = 400;

  /** 是否斜体 */
  isItalic: boolean = false;

  /** 字号偏移（sp） */
  fontSizeOffset: number = 0;

  /** 九宫格左边距（dp） */
  npLeft: number = 0.1;

  /** 九宫格右边距（dp） */
  npRight: number = 0.1;

  /** 九宫格上边距（dp） */
  npTop: number = 0.1;

  /** 九宫格下边距（dp） */
  npBottom: number = 0.1;

  /** true = 四边手工给定；false = 按 bgImageScale 自动推 */
  manualNineSlice: boolean = true;

  /** 命中字距：命中段与相邻字之间让出的空白（dp），只落在段首那一个字上 */
  letterSpacingBefore: number = 0;

  /** 命中字距：段尾那一个字 */
  letterSpacingAfter: number = 0;

  /** 命中行行距：把含命中的那一行整行往下抬（dp），行盒高度不变 */
  lineSpacingTop: number = 0;

  /** 命中行行距：这一行之后多留的空白（dp），九宫格上下两条边就画在这里 */
  lineSpacingBottom: number = 0;

  /** 九宫格左偏移（dp）：字数不变时把中间那格往左多拉 */
  bgLengthOffsetLeft: number = 0;

  /** 九宫格右偏移（dp）：见 bgLengthOffsetLeft，方向相反 */
  bgLengthOffsetRight: number = 0;

  /** 边框色；undefined = 不描边（粗细与圆角只在非空时参与绘制） */
  borderColor?: number;

  /** 边框粗细（dp） */
  borderWidth: number = 1;

  /** 边框圆角（dp）；0 = 直角。色块填充跟随同一圆角 */
  borderRadius: number = 4;

  /** 夜间字色；undefined = 跟随 textColor */
  textColorNight?: number;

  /** 夜间背景色；undefined = 跟随 bgColor */
  bgColorNight?: number;

  /** 夜间边框色；undefined = 跟随 borderColor */
  borderColorNight?: number;

  /** 夜间下划线/删除线色；undefined = 跟随 underlineColor */
  underlineColorNight?: number;

  // ── 颜色解析 ──

  /**
   * 一条规则在**指定阅读模式**下真正生效的四栏颜色。
   *
   * 深色那一栏为空就跟随浅色：老规则没有夜间色，读回来的颜色与加这个能力之前逐字节一致。
   * 墨水屏是白底，调用方传 isNightTheme = false 走浅色那一套，不要按系统深浅色误判。
   */
  colorsFor(isNightTheme: boolean): HighlightRuleColors {
    if (!isNightTheme) {
      const day: HighlightRuleColors = {
        textColor: this.textColor,
        bgColor: this.bgColor,
        borderColor: this.borderColor,
        underlineColor: this.underlineColor
      };
      return day;
    }
    const night: HighlightRuleColors = {
      textColor: this.textColorNight !== undefined ? this.textColorNight : this.textColor,
      bgColor: this.bgColorNight !== undefined ? this.bgColorNight : this.bgColor,
      borderColor: this.borderColorNight !== undefined ? this.borderColorNight : this.borderColor,
      underlineColor: this.underlineColorNight !== undefined ? this.underlineColorNight : this.underlineColor
    };
    return night;
  }

  // ── 样式分组视图（把 40 列的相邻字段收成有语义的几段，只读，不改库） ──

  underlineStyle(): HighlightUnderlineStyle {
    const s: HighlightUnderlineStyle = {
      mode: this.underlineMode,
      color: this.underlineColor,
      width: this.underlineWidth,
      offset: this.underlineOffset,
      svgPath: this.underlineSvgPath
    };
    return s;
  }

  bgImageStyle(): HighlightBgImageStyle {
    const s: HighlightBgImageStyle = {
      path: this.bgImage,
      fit: this.bgImageFit,
      scale: this.bgImageScale
    };
    return s;
  }

  nineSlice(): HighlightNineSlice {
    const s: HighlightNineSlice = {
      left: this.npLeft,
      right: this.npRight,
      top: this.npTop,
      bottom: this.npBottom,
      manual: this.manualNineSlice,
      bgLengthOffsetLeft: this.bgLengthOffsetLeft,
      bgLengthOffsetRight: this.bgLengthOffsetRight
    };
    return s;
  }

  textStyle(): HighlightTextStyle {
    const s: HighlightTextStyle = {
      fontPath: this.fontPath,
      fontWeight: this.fontWeight,
      italic: this.isItalic,
      fontSizeOffset: this.fontSizeOffset
    };
    return s;
  }

  hitSpacing(): HighlightHitSpacing {
    const s: HighlightHitSpacing = {
      letterSpacingBefore: this.letterSpacingBefore,
      letterSpacingAfter: this.letterSpacingAfter,
      lineSpacingTop: this.lineSpacingTop,
      lineSpacingBottom: this.lineSpacingBottom
    };
    return s;
  }

  /** 作用范围 + 正则成套取出（渲染侧按 scope 分派、按 pattern 命中） */
  scope(): HighlightScope {
    const s: HighlightScope = { scope: this.targetScope, pattern: this.pattern };
    return s;
  }

  // ── 作用范围判定（legado 在 reader 里内联 when(targetScope)，这里收口） ──

  /** 是否作用于标题 */
  appliesToTitle(): boolean {
    return this.targetScope === HIGHLIGHT_TARGET_ALL || this.targetScope === HIGHLIGHT_TARGET_TITLE;
  }

  /** 是否作用于正文 */
  appliesToBody(): boolean {
    return this.targetScope === HIGHLIGHT_TARGET_ALL || this.targetScope === HIGHLIGHT_TARGET_BODY;
  }

  // ── 正则 ──

  /** 实际使用的正则源码：空白时回退 '.*'（对应 Kotlin displayPattern） */
  displayPattern(): string {
    return this.pattern.trim().length > 0 ? this.pattern : '.*';
  }

  /**
   * 把 pattern 编译成 RegExp；非法正则返回 undefined。
   * legado 在 reader 侧直接 new Regex 并让异常冒泡，这里收口成可判空的返回值，
   * 让「用户还在编辑、正则暂时不合法」不至于打断渲染。
   */
  compilePattern(): RegExp | undefined {
    try {
      return new RegExp(this.displayPattern());
    } catch (e) {
      return undefined;
    }
  }

  // ── 展示 ──

  /** 作用范围文案，对应 Kotlin targetScopeLabel */
  targetScopeLabel(): string {
    if (this.targetScope === HIGHLIGHT_TARGET_TITLE) {
      return '作用于标题';
    }
    if (this.targetScope === HIGHLIGHT_TARGET_BODY) {
      return '作用于正文';
    }
    return '作用于全部';
  }

  /** 预览示例句，'' 时回退默认句子，对应 Kotlin normalizedSampleText */
  normalizedSampleText(): string {
    return this.sampleText.trim().length > 0 ? this.sampleText : HIGHLIGHT_DEFAULT_SAMPLE_TEXT;
  }

  /**
   * 示例句里被上样的那一段 [start, endExclusive)。
   * 用户把示例句改成不含 HIGHLIGHT_SAMPLE_HIT_TEXT 的内容时返回 undefined：
   * 这时没有「那一段」可钉，预览退回按正则命中。
   */
  previewHitRange(): HighlightTextRange | undefined {
    const start = this.normalizedSampleText().indexOf(HIGHLIGHT_SAMPLE_HIT_TEXT);
    if (start < 0) {
      return undefined;
    }
    const range: HighlightTextRange = {
      start: start,
      end: start + HIGHLIGHT_SAMPLE_HIT_TEXT.length
    };
    return range;
  }

  /**
   * 一行样式摘要，对应 Kotlin styleSummary()：
   * 作用范围 + 各栏颜色（夜间色与白天不同才补一段「夜 #…」）+ 下划线 + 背景图 + 间距 + 字体。
   */
  styleSummary(): string {
    const parts: string[] = [];
    parts.push(this.targetScopeLabel());
    const textColorPart = this.summaryColor('字色', this.textColor, this.textColorNight);
    if (textColorPart.length > 0) {
      parts.push(textColorPart);
    }
    const bgColorPart = this.summaryColor('背景色', this.bgColor, this.bgColorNight);
    if (bgColorPart.length > 0) {
      parts.push(bgColorPart);
    }
    const borderColorPart = this.summaryColor('边框', this.borderColor, this.borderColorNight);
    if (borderColorPart.length > 0) {
      parts.push(borderColorPart);
    }
    if (this.underlineMode !== HIGHLIGHT_UNDERLINE_NONE) {
      let label = this.underlineModeLabel();
      const underlineColorPart = this.summaryColor('', this.underlineColor, this.underlineColorNight);
      if (underlineColorPart.length > 0) {
        label = `${label} ${underlineColorPart}`;
      }
      parts.push(label);
    }
    if (this.bgImage.trim().length > 0) {
      parts.push(this.bgImageFitLabel());
    }
    if (this.letterSpacingBefore > 0 || this.letterSpacingAfter > 0) {
      parts.push(`命中字距 ${Math.trunc(this.letterSpacingBefore)} / ${Math.trunc(this.letterSpacingAfter)}dp`);
    }
    if (this.lineSpacingTop > 0 || this.lineSpacingBottom > 0) {
      parts.push(`命中行行距 ${Math.trunc(this.lineSpacingTop)} / ${Math.trunc(this.lineSpacingBottom)}dp`);
    }
    if (this.fontPath.trim().length > 0) {
      parts.push('自定义字体');
    }
    if (this.fontSizeOffset !== 0) {
      const sign = this.fontSizeOffset > 0 ? '+' : '';
      parts.push(`字号${sign}${this.fontSizeOffset}`);
    }
    if (parts.length === 0) {
      parts.push('无样式');
    }
    return parts.join(' / ');
  }

  /** 下划线模式文案，对应 Kotlin styleSummary 里的 when(underlineMode) */
  underlineModeLabel(): string {
    if (this.underlineMode === HIGHLIGHT_UNDERLINE_SOLID) {
      return '实线下划线';
    }
    if (this.underlineMode === HIGHLIGHT_UNDERLINE_DASHED) {
      return '虚线下划线';
    }
    if (this.underlineMode === HIGHLIGHT_UNDERLINE_WAVY) {
      return '波浪下划线';
    }
    if (this.underlineMode === HIGHLIGHT_UNDERLINE_DOUBLE) {
      return '双下划线';
    }
    if (this.underlineMode === HIGHLIGHT_UNDERLINE_SVG) {
      return '自定义SVG';
    }
    if (this.underlineMode === HIGHLIGHT_UNDERLINE_STRIKE) {
      return '删除线';
    }
    if (this.underlineMode === HIGHLIGHT_UNDERLINE_GLOW) {
      return '荧光';
    }
    return '下划线';
  }

  /** 背景图铺法文案，对应 Kotlin styleSummary 里的 when(bgImageFit) */
  bgImageFitLabel(): string {
    if (this.bgImageFit === HIGHLIGHT_BG_FIT_STRETCH) {
      return '背景图(拉伸)';
    }
    if (this.bgImageFit === HIGHLIGHT_BG_FIT_CROP) {
      return '背景图(裁剪)';
    }
    if (this.bgImageFit === HIGHLIGHT_BG_FIT_NINE_SLICE) {
      return '背景图(九宫格)';
    }
    return '背景图(平铺)';
  }

  // ── 复制 / 判等 ──

  /** 复制一条规则并换新主键，对应 Kotlin copyWithNewId() */
  copyWithNewId(): HighlightRule {
    const r = new HighlightRule();
    r.id = randomUuid();
    r.name = this.name;
    r.pattern = this.pattern;
    r.sampleText = this.sampleText;
    r.targetScope = this.targetScope;
    r.enabled = this.enabled;
    r.position = this.position;
    r.textColor = this.textColor;
    r.bgColor = this.bgColor;
    r.underlineMode = this.underlineMode;
    r.underlineColor = this.underlineColor;
    r.underlineWidth = this.underlineWidth;
    r.underlineOffset = this.underlineOffset;
    r.underlineSvgPath = this.underlineSvgPath;
    r.bgImage = this.bgImage;
    r.bgImageFit = this.bgImageFit;
    r.bgImageScale = this.bgImageScale;
    r.configName = this.configName;
    r.fontPath = this.fontPath;
    r.fontWeight = this.fontWeight;
    r.isItalic = this.isItalic;
    r.fontSizeOffset = this.fontSizeOffset;
    r.npLeft = this.npLeft;
    r.npRight = this.npRight;
    r.npTop = this.npTop;
    r.npBottom = this.npBottom;
    r.manualNineSlice = this.manualNineSlice;
    r.letterSpacingBefore = this.letterSpacingBefore;
    r.letterSpacingAfter = this.letterSpacingAfter;
    r.lineSpacingTop = this.lineSpacingTop;
    r.lineSpacingBottom = this.lineSpacingBottom;
    r.bgLengthOffsetLeft = this.bgLengthOffsetLeft;
    r.bgLengthOffsetRight = this.bgLengthOffsetRight;
    r.borderColor = this.borderColor;
    r.borderWidth = this.borderWidth;
    r.borderRadius = this.borderRadius;
    r.textColorNight = this.textColorNight;
    r.bgColorNight = this.bgColorNight;
    r.borderColorNight = this.borderColorNight;
    r.underlineColorNight = this.underlineColorNight;
    return r;
  }

  hashCode(): number {
    // 对应 Kotlin id.hashCode()：djb2 变体，仅需同串同值
    let h = 5381;
    for (let i = 0; i < this.id.length; i++) {
      h = ((h << 5) + h + this.id.charCodeAt(i)) | 0;
    }
    return h;
  }

  equals(other: HighlightRule): boolean {
    return other.id === this.id;
  }

  // ── 静态工具 ──

  /**
   * 32 位 ARGB 整数 → '#AARRGGBB'，对应 Kotlin Int.toHexColor()。
   * 走「负数 + 2^32」而不是位运算：ArkTS 的位运算会把操作数转 int32，
   * 这里要的就是把负值按无符号 32 位解释。
   */
  static toHexColor(color: number): string {
    const unsigned = color < 0 ? color + 4294967296 : color;
    let hex = Math.trunc(unsigned).toString(16).toUpperCase();
    while (hex.length < 8) {
      hex = `0${hex}`;
    }
    return `#${hex}`;
  }

  // ── 内部 ──

  /**
   * 摘要里的一栏颜色：白天色永远显示；夜间色与白天不同才补一段「夜 #…」，
   * 两者一致时不重复占位。返回 '' 表示这一栏没有颜色（Kotlin 返回 null）。
   */
  private summaryColor(label: string, day: number | undefined, night: number | undefined): string {
    if (day === undefined) {
      return '';
    }
    let nightPart = '';
    if (night !== undefined && night !== day) {
      nightPart = ` / 夜 ${HighlightRule.toHexColor(night)}`;
    }
    const prefix = label.length === 0 ? '' : `${label} `;
    return `${prefix}${HighlightRule.toHexColor(day)}${nightPart}`;
  }
}

// ─────────────────────────── 主键生成 ───────────────────────────

/**
 * 生成 v4 形状的 UUID 字符串，等价 Kotlin `Uuid.random().toString()`。
 *
 * 用 Math.random 而不是 @kit.ArkTS 的 util.generateRandomUUID：
 * 实体层保持零 SDK 依赖（本批 8 个文件只有 BaseRssArticle 这一条继承关系被 import），
 * 且 id 仅作行标识，不参与任何安全判定。若将来 id 需要抗碰撞/不可预测，
 * 由装配层统一换成 util.generateRandomUUID 并覆写该字段。
 */
export function randomUuid(): string {
  const hex = '0123456789abcdef';
  let out = '';
  for (let i = 0; i < 36; i++) {
    if (i === 8 || i === 13 || i === 18 || i === 23) {
      out += '-';
    } else if (i === 14) {
      // version 4
      out += '4';
    } else if (i === 19) {
      // variant 8/9/a/b
      out += hex.charAt(8 + Math.floor(Math.random() * 4));
    } else {
      out += hex.charAt(Math.floor(Math.random() * 16));
    }
  }
  return out;
}
