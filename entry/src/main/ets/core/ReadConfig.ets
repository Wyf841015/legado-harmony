/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/ReadConfig.kt
 * 差异：
 *   · Room @Embedded 嵌入 Book 的 readConfig 列（JSON 序列化）→ ArkTS 独立类 + JSON 存取
 *   · Kotlin 可空 Int? → ArkTS 用 number 且加「未设置」哨兵值 UNSET
 *   · 只保留阅读/朗读相关字段，界面纯样式字段（字号/行距等）由 ReaderTheme 承担
 */

/** 「未设置」哨兵：Kotlin 侧用 null 表示继承全局默认 */
export const READ_CONFIG_UNSET: number = -1;

/**
 * 单本书的阅读/朗读覆盖设置。
 * 存在 books 表的 readConfig 列里（JSON 字符串），字段全为可选语义：
 * 值为 READ_CONFIG_UNSET 时表示「沿用全局默认」。
 */
export class ReadConfig {
  /** 音频片头（秒），0 表示不跳过 */
  openCredits: number = 0;

  /** 音频片尾（秒），0 表示不跳过 */
  closeCredits: number = 0;

  /** 播放模式，见 PlayMode 常量 */
  playMode: number = READ_CONFIG_UNSET;

  /** 音频增益（毫贝） */
  audioGain: number = READ_CONFIG_UNSET;

  /** 目录倒序 */
  reverseToc: boolean = false;

  /** 是否使用替换净化规则；false=强制关闭 true=强制开启 */
  useReplaceRule: boolean = true;

  /** 正文重新分段 */
  reSegment: boolean = false;

  /** 翻页动画，见 PageAnim 常量 */
  pageAnim: number = READ_CONFIG_UNSET;

  /** 图片样式（漫画/图文混排） */
  imageStyle: string = '';

  /** 朗读引擎标识 */
  ttsEngine: string = '';

  /** 超长章节按段落拆分显示 */
  splitLongChapter: boolean = true;

  /**
   * 从 JSON 字符串还原；解析失败返回默认实例（不抛异常，
   * 因为 books 表里可能存着旧版本/损坏的 JSON）。
   */
  static fromJson(text: string): ReadConfig {
    const cfg = new ReadConfig();
    if (text.length === 0) {
      return cfg;
    }
    try {
      const obj = JSON.parse(text) as Record<string, ESObject>;
      if (obj === null || obj === undefined) {
        return cfg;
      }
      if (typeof obj.openCredits === 'number') {
        cfg.openCredits = obj.openCredits as number;
      }
      if (typeof obj.closeCredits === 'number') {
        cfg.closeCredits = obj.closeCredits as number;
      }
      if (typeof obj.playMode === 'number') {
        cfg.playMode = obj.playMode as number;
      }
      if (typeof obj.audioGain === 'number') {
        cfg.audioGain = obj.audioGain as number;
      }
      if (typeof obj.reverseToc === 'boolean') {
        cfg.reverseToc = obj.reverseToc as boolean;
      }
      if (typeof obj.useReplaceRule === 'boolean') {
        cfg.useReplaceRule = obj.useReplaceRule as boolean;
      }
      if (typeof obj.reSegment === 'boolean') {
        cfg.reSegment = obj.reSegment as boolean;
      }
      if (typeof obj.pageAnim === 'number') {
        cfg.pageAnim = obj.pageAnim as number;
      }
      if (typeof obj.imageStyle === 'string') {
        cfg.imageStyle = obj.imageStyle as string;
      }
      if (typeof obj.ttsEngine === 'string') {
        cfg.ttsEngine = obj.ttsEngine as string;
      }
      if (typeof obj.splitLongChapter === 'boolean') {
        cfg.splitLongChapter = obj.splitLongChapter as boolean;
      }
    } catch (e) {
      // 旧备份里的脏 JSON 不应让整本书打不开
      return new ReadConfig();
    }
    return cfg;
  }

  toJson(): string {
    return JSON.stringify(this);
  }

  /** 显式拷贝：ArkTS 禁用 Object.assign，UI 刷新靠整体替换 @State 引用 */
  clone(): ReadConfig {
    const next: ReadConfig = new ReadConfig();
    next.openCredits = this.openCredits;
    next.closeCredits = this.closeCredits;
    next.playMode = this.playMode;
    next.audioGain = this.audioGain;
    next.reverseToc = this.reverseToc;
    next.useReplaceRule = this.useReplaceRule;
    next.reSegment = this.reSegment;
    next.pageAnim = this.pageAnim;
    next.imageStyle = this.imageStyle;
    next.ttsEngine = this.ttsEngine;
    next.splitLongChapter = this.splitLongChapter;
    return next;
  }
}

/** 播放模式（对应 legado constant/PlayMode） */
export const PLAY_MODE_ORDER: number = 0;
export const PLAY_MODE_RANDOM: number = 1;
export const PLAY_MODE_SINGLE: number = 2;

/**
 * 翻页动画（对应 legado constant/PageAnim.kt，**数值必须与上游逐字一致**）。
 *
 * ⚠ 这里踩过一次：原先自己排了一套 0..7 且 PARALLAX 与 IOS_CURL 都写成 6 ——
 *   · 存「iOS 卷曲」读回来变成「视差」（反查先命中 PARALLAX 那个 case）
 *   · 和 legado 备份里的 pageAnim 值对不上，导入别人的备份会全档错位
 * 上游真值（PageAnim.kt）：cover=0 slide=1 simulation=2 scroll=3 fade=4
 *                            noAnim=5 iosCurl=6 googleCurl=7 parallax=8
 */
export const PAGE_ANIM_COVER: number = 0;
export const PAGE_ANIM_SLIDE: number = 1;
export const PAGE_ANIM_SIMULATION: number = 2;
export const PAGE_ANIM_SCROLL: number = 3;
export const PAGE_ANIM_FADE: number = 4;
export const PAGE_ANIM_NONE: number = 5;
export const PAGE_ANIM_IOS_CURL: number = 6;
export const PAGE_ANIM_GOOGLE_CURL: number = 7;
export const PAGE_ANIM_PARALLAX: number = 8;
/** 本地扩展档：仿真2（参考项目 cornerY 分区），上游 PageAnim.kt 无此值 */
export const PAGE_ANIM_SIMULATION2: number = 9;

/** 全部合法值（校验 / 单测用；新增档位要同时加进来） */
export const ALL_PAGE_ANIMS: number[] = [
  PAGE_ANIM_COVER, PAGE_ANIM_SLIDE, PAGE_ANIM_SIMULATION, PAGE_ANIM_SCROLL,
  PAGE_ANIM_FADE, PAGE_ANIM_NONE, PAGE_ANIM_IOS_CURL, PAGE_ANIM_GOOGLE_CURL,
  PAGE_ANIM_PARALLAX
];
