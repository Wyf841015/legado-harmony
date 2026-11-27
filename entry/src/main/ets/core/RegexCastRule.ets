/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/RegexCastRule.kt（4684 字节）
 * 表：regex_cast_rules（DDL 见 data/db/Schema.ets → SQL_CREATE_REGEX_CAST_RULE，自增主键 id）
 *
 * 正则角色：命中正文里的一段文字，就换这一段的读法。
 *
 * 与 cast_characters 的区别是**归属方式**：角色表按「哪一句台词」认人（引号锚点 + 分配表），
 * 这张表按**文字本身**认 —— 正文里出现「爆炸」这两个字，不管它在谁的台词里、在哪一段，
 * 都按这条规则处理。所以它不进分配表、不注入标记，朗读时在已有的朗读单元上再切一刀。
 *
 * 两种去向由 poolKind 决定：
 *   · REGEX_CAST_POOL_ROLE('role')：命中的文字用 itemId 那个**音色**念（角色声音池里的一条音色）
 *   · REGEX_CAST_POOL_BGM('bgm') ：命中的文字**不念**，改放 itemId 那段**音频**
 *     （背景音乐池里的一条配乐），走第三条音轨
 * scope / excludeScope 与官方替换规则同一口径：填书名或书源 URL 的**子串**，空 = 不限。
 *
 * 差异：
 *   · Kotlin data class + Room @Entity → 普通 class，无参构造 + 字段全默认值
 *   · 主键 id 是**自增 number**（Room autoGenerate），0 = 尚未入库
 *   · `scope: String?` / `excludeScope: String?` → string（'' = null，不限；对应 Schema 的 TEXT 可空列）
 *   · Boolean → boolean；Int → number；Long → number
 *   · 上游 companion object 的 POOL_ROLE / POOL_BGM → 导出常量 REGEX_CAST_POOL_ROLE / _BGM
 *   · 上游把「编译 pattern」放在 RegexCastRuleStore 里（依赖 JSONPath 与 JS 引擎）；
 *     这里只提供不依赖引擎的纯逻辑：字面量转义、正则编译、范围判定 —— 语句切分仍在 cast 层
 *
 * 本文件零 import。
 */

/* ══════════════════════════ 常量 ══════════════════════════ */

/** poolKind：命中处换成音色（角色声音池） */
export const REGEX_CAST_POOL_ROLE: string = 'role';

/** poolKind：命中处不念，改放配乐（背景音乐池） */
export const REGEX_CAST_POOL_BGM: string = 'bgm';

/* ══════════════════════════ JSON 读写工具 ══════════════════════════ */

/** 取字符串字段；缺失/类型不符 → def */
function readStr(o: Record<string, ESObject>, key: string, def: string): string {
  const v: ESObject = o[key];
  return typeof v === 'string' ? v as string : def;
}

/** 取数值字段（Int / Long）；缺失/类型不符 → def */
function readNum(o: Record<string, ESObject>, key: string, def: number): number {
  const v: ESObject = o[key];
  return typeof v === 'number' ? Math.round(v as number) : def;
}

/** 取布尔字段；兼容 SQLite 的 0/1 与 "1"/"true" */
function readBool(o: Record<string, ESObject>, key: string, def: boolean): boolean {
  const v: ESObject = o[key];
  if (typeof v === 'boolean') {
    return v as boolean;
  }
  if (typeof v === 'number') {
    return (v as number) !== 0;
  }
  if (typeof v === 'string') {
    const s: string = (v as string).trim().toLowerCase();
    return s === 'true' || s === '1';
  }
  return def;
}

/* ══════════════════════════ 实体 ══════════════════════════ */

/** 一条正则角色规则 */
export class RegexCastRule {
  /** 自增主键（0 = 尚未入库） */
  id: number = 0;

  /** 角色名称：只在列表里认得出这条规则是干什么的，**不参与匹配** */
  name: string = '';

  /** 匹配的地方；怎么解释这一串由 useRegex 决定 */
  pattern: string = '';

  /**
   * 是否按正则匹配。
   * true = pattern 当正则编译；false = 整串按字面量匹配，里面的 `(`、`[`、`*` 都只是普通字符
   * （实现见 buildRegExp：字面量先用 escapeLiteral 转义）。
   * 只在编译这一步分叉：命中之后换音色还是放音频、怎么切朗读单元都不看这个开关。
   */
  useRegex: boolean = true;

  /** 去向，取值见 REGEX_CAST_POOL_*（'role' = 换音色 / 'bgm' = 放音频） */
  poolKind: string = REGEX_CAST_POOL_ROLE;

  /** 声音池 id（角色池或配乐池，看 poolKind 指向哪张表） */
  poolId: string = '';

  /** 音色 id / 配乐 id；'' = 只选了池，朗读时按池内启用的随机取一条 */
  itemId: string = '';

  /**
   * 变声器预设名（VoiceEffectPreset.name），'' = 不变声。
   * 只对 REGEX_CAST_POOL_ROLE 有意义（BGM 命中处根本不念，没有声音可变）。
   * 预设被停用或删除就听不到效果（不改声），不会让朗读失败。
   */
  voiceEffect: string = '';

  /** 所属分组 id（RegexCastGroup.id）；'' = 未分组（无外键，级联删除口径在 cast 层） */
  groupId: string = '';

  /** 是否启用（停用 = 整条规则不参与，正文按原样念） */
  enabled: boolean = true;

  /** 同级内的手动顺序（列表拖动排序回写这里） */
  order: number = 0;

  /** 特定范围：书名或书源 URL 的子串，'' = 不限（上游 null） */
  scope: string = '';

  /** 排除范围：命中这些子串的书不应用本条，'' = 不排除（上游 null） */
  excludeScope: string = '';

  /** 创建时间（毫秒） */
  createdAt: number = 0;

  /** 更新时间（毫秒） */
  updatedAt: number = 0;

  /* ── 判定 ── */

  /** 去向是「放配乐」还是「换音色」 */
  isBgm(): boolean {
    return this.poolKind === REGEX_CAST_POOL_BGM;
  }

  /** 是否配了具体音色/配乐（'' = 运行时按池内随机取） */
  hasItem(): boolean {
    return this.itemId.trim().length > 0;
  }

  /**
   * 这条规则是否适用于这本书。
   * 语义与官方替换规则一致：excludeScope 先排除（命中任一子串即整条不用），
   * 再用 scope 限定（空 = 全书通用）。
   */
  inScope(bookName: string, bookSourceUrl: string): boolean {
    if (!this.enabled) {
      return false;
    }
    const exclude: string = this.excludeScope.trim();
    if (exclude.length > 0
      && (bookName.includes(exclude) || bookSourceUrl.includes(exclude))) {
      return false;
    }
    const scope: string = this.scope.trim();
    if (scope.length === 0) {
      return true;
    }
    return bookName.includes(scope) || bookSourceUrl.includes(scope);
  }

  /**
   * 编译成正则；pattern 为空或正则非法 → null。
   * 返回 null 而不是抛错：一条写坏的正则只该让这一条规则不生效，
   * 不该让整章朗读失败（上游 RegexCastRuleStore.compile 的容错口径）。
   */
  buildRegExp(): RegExp | null {
    const raw: string = this.pattern;
    if (raw.length === 0) {
      return null;
    }
    const source: string = this.useRegex ? raw : RegexCastRule.escapeLiteral(raw);
    try {
      return new RegExp(source);
    } catch (e) {
      return null;
    }
  }

  /** 这段文本是否被本条命中（pattern 非法 → false） */
  matches(text: string): boolean {
    const re: RegExp | null = this.buildRegExp();
    if (re === null) {
      return false;
    }
    return re.test(text);
  }

  /** 正则元字符转义（useRegex = false 时按字面量匹配） */
  static escapeLiteral(text: string): string {
    const meta: string = '\\^$.*+?()[]{}|/';
    let out: string = '';
    for (let i: number = 0; i < text.length; i++) {
      const ch: string = text.charAt(i);
      if (meta.indexOf(ch) >= 0) {
        out += '\\' + ch;
      } else {
        out += ch;
      }
    }
    return out;
  }

  /** 从 JSON 还原；脏 JSON 返回默认实例（默认 useRegex = true，与 schema 的 default 一致） */
  static fromJson(text: string): RegexCastRule {
    const r: RegexCastRule = new RegexCastRule();
    if (text.trim().length === 0) {
      return r;
    }
    try {
      const o = JSON.parse(text) as Record<string, ESObject>;
      if (o === null || o === undefined) {
        return r;
      }
      r.id = readNum(o, 'id', r.id);
      r.name = readStr(o, 'name', r.name);
      r.pattern = readStr(o, 'pattern', r.pattern);
      r.useRegex = readBool(o, 'useRegex', r.useRegex);
      r.poolKind = readStr(o, 'poolKind', r.poolKind);
      r.poolId = readStr(o, 'poolId', r.poolId);
      r.itemId = readStr(o, 'itemId', r.itemId);
      r.voiceEffect = readStr(o, 'voiceEffect', r.voiceEffect);
      r.groupId = readStr(o, 'groupId', r.groupId);
      r.enabled = readBool(o, 'enabled', r.enabled);
      r.order = readNum(o, 'order', r.order);
      r.scope = readStr(o, 'scope', r.scope);
      r.excludeScope = readStr(o, 'excludeScope', r.excludeScope);
      r.createdAt = readNum(o, 'createdAt', r.createdAt);
      r.updatedAt = readNum(o, 'updatedAt', r.updatedAt);
    } catch (e) {
      return new RegexCastRule();
    }
    return r;
  }

  /** 序列化（键顺序 = 字段声明顺序，全部原始值） */
  toJson(): string {
    return JSON.stringify(this);
  }
}
