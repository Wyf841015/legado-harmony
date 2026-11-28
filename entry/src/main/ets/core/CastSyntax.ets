/**
 * 多角色识别符号配置（对照参考项目 help/readaloud/cast/CastSyntaxStore.kt +
 * ui/book/readaloud/cast/MultiRoleRecognitionViewModel.kt）。
 *
 * 上游的 `MainRouteMultiRoleRecognition` **不是** AI 识别流水线，而是「正文角色标记用哪几个
 * 符号包起来」的配置页：
 *   · MARK_START / MARK_END —— 角色名包裹符，默认 `<<` `>>`
 *   · POOL_START / POOL_END —— 声音池分隔符，默认 `（` `）`
 * 例如正文写成 `<<张三（男青年）>>说道：…`，朗读时就能按「张三 → 男青年音色池」取音色。
 *
 * 本文件只做纯逻辑（校验 / 预览 / 标记生成 / 解析），prefs 读写放在页面里，
 * 这样规则可以在本机单测覆盖。
 */

/** 单个符号最长字符数（再长只会把正文吃掉） */
export const CAST_SYMBOL_MAX_CHARS: number = 4;
/** 角色名最长字符数 */
export const CAST_NAME_MAX_CHARS: number = 24;
/** 声音池标签最长字符数 */
export const CAST_POOL_MAX_CHARS: number = 12;

/** 默认符号（与上游 CastSyntax companion object 一致） */
export const DEFAULT_MARK_START: string = '<<';
export const DEFAULT_MARK_END: string = '>>';
export const DEFAULT_POOL_START: string = '（';
export const DEFAULT_POOL_END: string = '）';

/** 校验失败原因 */
export enum CastSyntaxError {
  NONE = 0,
  /** 有符号是空的 */
  EMPTY = 1,
  /** 有符号超长 */
  TOO_LONG = 2,
  /** 符号互相重复（池分隔与包裹符撞车会让解析先吃掉收尾符） */
  DUPLICATED = 3
}

/** 一套符号配置 */
export class CastSyntaxConfig {
  markStart: string = DEFAULT_MARK_START;
  markEnd: string = DEFAULT_MARK_END;
  poolStart: string = DEFAULT_POOL_START;
  poolEnd: string = DEFAULT_POOL_END;

  constructor(markStart: string = DEFAULT_MARK_START, markEnd: string = DEFAULT_MARK_END,
    poolStart: string = DEFAULT_POOL_START, poolEnd: string = DEFAULT_POOL_END) {
    this.markStart = markStart;
    this.markEnd = markEnd;
    this.poolStart = poolStart;
    this.poolEnd = poolEnd;
  }

  /** 复制一份（改字段不污染原配置） */
  clone(): CastSyntaxConfig {
    return new CastSyntaxConfig(this.markStart, this.markEnd, this.poolStart, this.poolEnd);
  }

  /** 四个符号按顺序取（校验用） */
  values(): string[] {
    return [this.markStart, this.markEnd, this.poolStart, this.poolEnd];
  }
}

/** 是否等于默认配置 */
export function isDefaultCastSyntax(config: CastSyntaxConfig): boolean {
  return config.markStart === DEFAULT_MARK_START && config.markEnd === DEFAULT_MARK_END
    && config.poolStart === DEFAULT_POOL_START && config.poolEnd === DEFAULT_POOL_END;
}

/**
 * 整组校验。
 * 顺序与上游一致：空 → 超长 → 重复（先报更基础的问题，用户一次只改一处）。
 */
export function validateCastSyntax(config: CastSyntaxConfig): CastSyntaxError {
  const values: string[] = config.values();
  for (let i = 0; i < values.length; i++) {
    if (values[i].trim().length === 0) {
      return CastSyntaxError.EMPTY;
    }
  }
  for (let i = 0; i < values.length; i++) {
    if (values[i].length > CAST_SYMBOL_MAX_CHARS) {
      return CastSyntaxError.TOO_LONG;
    }
  }
  // 池符号与包裹符撞车
  if (config.poolStart === config.markStart || config.poolStart === config.markEnd
    || config.poolEnd === config.markStart || config.poolEnd === config.markEnd) {
    return CastSyntaxError.DUPLICATED;
  }
  // 自身重复
  const seen: string[] = [];
  for (let i = 0; i < values.length; i++) {
    if (seen.indexOf(values[i]) >= 0) {
      return CastSyntaxError.DUPLICATED;
    }
    seen.push(values[i]);
  }
  return CastSyntaxError.NONE;
}

/** 校验失败原因 → 中文提示 */
export function castSyntaxErrorText(error: CastSyntaxError): string {
  if (error === CastSyntaxError.EMPTY) {
    return '四个符号都不能为空';
  }
  if (error === CastSyntaxError.TOO_LONG) {
    return `单个符号最多 ${CAST_SYMBOL_MAX_CHARS} 个字符`;
  }
  if (error === CastSyntaxError.DUPLICATED) {
    return '符号不能互相重复（池分隔与包裹符撞车会解析错）';
  }
  return '';
}

/**
 * 名字里不能出现的字符：包裹符 + 池符号 + 常见分隔符 + 引号。
 * 一旦混进去，生成的标记自己就破坏语法，所以宁可拒绝。
 */
export function forbiddenCharsOf(config: CastSyntaxConfig): string[] {
  const out: string[] = [];
  const push = (text: string): void => {
    for (let i = 0; i < text.length; i++) {
      const ch: string = text.charAt(i);
      if (ch !== ' ' && out.indexOf(ch) < 0) {
        out.push(ch);
      }
    }
  };
  push(config.markStart);
  push(config.markEnd);
  push(config.poolStart);
  push(config.poolEnd);
  push('|,，、;"\'');
  return out;
}

/** 名字是否合法（非空、不超长、不含禁用字符） */
export function isValidCastName(config: CastSyntaxConfig, name: string): boolean {
  const trimmed: string = name.trim();
  if (trimmed.length === 0 || trimmed.length > CAST_NAME_MAX_CHARS) {
    return false;
  }
  const forbidden: string[] = forbiddenCharsOf(config);
  for (let i = 0; i < trimmed.length; i++) {
    if (forbidden.indexOf(trimmed.charAt(i)) >= 0) {
      return false;
    }
  }
  return true;
}

/**
 * 生成一段标记文本（写进正文给朗读用）。
 * 名字非法时返回空串（调用方据此提示，而不是写一条解析不了的标记）。
 * 声音池标签为空时只生成角色标记。
 */
export function markerTextOf(config: CastSyntaxConfig, characterName: string,
  voicePoolLabel: string): string {
  const name: string = characterName.trim().substring(0, CAST_NAME_MAX_CHARS);
  if (!isValidCastName(config, name)) {
    return '';
  }
  const pool: string = voicePoolLabel.trim().substring(0, CAST_POOL_MAX_CHARS);
  if (pool.length === 0) {
    return `${config.markStart}${name}${config.markEnd}`;
  }
  return `${config.markStart}${name}${config.poolStart}${pool}${config.poolEnd}${config.markEnd}`;
}

/** 解析结果 */
export class CastMarker {
  /** 角色名 */
  name: string = '';
  /** 声音池标签（可为空） */
  pool: string = '';
}

/**
 * 从一段标记文本里解析出「角色 + 声音池」。
 * 只认本配置的符号；不是合法标记则返回 null。
 */
export function parseMarkerOf(config: CastSyntaxConfig, text: string): CastMarker | null {
  const trimmed: string = text.trim();
  if (trimmed.length < config.markStart.length + config.markEnd.length + 1) {
    return null;
  }
  if (!trimmed.startsWith(config.markStart) || !trimmed.endsWith(config.markEnd)) {
    return null;
  }
  const inner: string = trimmed.substring(config.markStart.length,
    trimmed.length - config.markEnd.length).trim();
  if (inner.length === 0) {
    return null;
  }
  const ps: number = inner.indexOf(config.poolStart);
  const result: CastMarker = new CastMarker();
  if (ps < 0) {
    result.name = inner;
    return isValidCastName(config, result.name) ? result : null;
  }
  const pe: number = inner.lastIndexOf(config.poolEnd);
  if (pe < 0 || pe < ps) {
    return null;
  }
  result.name = inner.substring(0, ps).trim();
  result.pool = inner.substring(ps + config.poolStart.length, pe).trim();
  return isValidCastName(config, result.name) ? result : null;
}

/** 预览文案：给设置页展示「现在的符号长什么样」 */
export function previewTextOf(config: CastSyntaxConfig): string {
  const marker: string = markerTextOf(config, '张三', '男青年');
  if (marker.length === 0) {
    return `符号配置无法生成标记：${castSyntaxErrorText(validateCastSyntax(config))}`;
  }
  return `正文：${marker}说道：「来了。」`;
}

/** 序列化（JSON） */
export function encodeCastSyntax(config: CastSyntaxConfig): string {
  const obj: Record<string, string> = {
    'markStart': config.markStart,
    'markEnd': config.markEnd,
    'poolStart': config.poolStart,
    'poolEnd': config.poolEnd
  };
  return JSON.stringify(obj);
}

/** 反序列化；坏数据/缺字段回落默认 */
export function decodeCastSyntax(text: string): CastSyntaxConfig {
  const out: CastSyntaxConfig = new CastSyntaxConfig();
  if (text.length === 0) {
    return out;
  }
  let obj: Record<string, ESObject>;
  try {
    obj = JSON.parse(text) as Record<string, ESObject>;
  } catch (e) {
    return out;
  }
  if (obj === null || obj === undefined) {
    return out;
  }
  const pick = (key: string, fallback: string): string => {
    const raw: ESObject = obj[key];
    if (typeof raw !== 'string') {
      return fallback;
    }
    const value: string = raw as string;
    return value.length > 0 && value.length <= CAST_SYMBOL_MAX_CHARS ? value : fallback;
  };
  out.markStart = pick('markStart', DEFAULT_MARK_START);
  out.markEnd = pick('markEnd', DEFAULT_MARK_END);
  out.poolStart = pick('poolStart', DEFAULT_POOL_START);
  out.poolEnd = pick('poolEnd', DEFAULT_POOL_END);
  // 解出来的若互相冲突，整体回落默认，避免把坏配置灌进朗读链路
  if (validateCastSyntax(out) !== CastSyntaxError.NONE) {
    return new CastSyntaxConfig();
  }
  return out;
}

/* ══════════════════════════ 朗读侧：去标记 ══════════════════════════ */

/** 一段正文的朗读计划 */
export class CastSpeakPlan {
  /** 真正念出来的文字（标记已剥离） */
  text: string = '';
  /** 说话角色（无标记为空串） */
  role: string = '';
  /** 声音池标签（无标记为空串） */
  pool: string = '';
}

/**
 * 把正文里的角色标记剥掉，并取出**第一个**角色与声音池。
 *
 * 为什么必须剥：标记是给朗读引擎看的，不剥就会把「<<张三（男青年）>>」当正文念出来。
 * 为什么取第一个：一段切句里通常只有一个说话人；多个时以首个为准（后续按需扩展成多角色段）。
 */
export function speakPlanOf(config: CastSyntaxConfig, raw: string): CastSpeakPlan {
  const plan: CastSpeakPlan = new CastSpeakPlan();
  if (raw.length === 0) {
    return plan;
  }
  const start: string = config.markStart;
  const end: string = config.markEnd;
  if (start.length === 0 || end.length === 0) {
    plan.text = raw;
    return plan;
  }
  let out: string = '';
  let cursor: number = 0;
  while (cursor < raw.length) {
    const from: number = raw.indexOf(start, cursor);
    if (from < 0) {
      out += raw.substring(cursor);
      break;
    }
    out += raw.substring(cursor, from);
    const to: number = raw.indexOf(end, from + start.length);
    if (to < 0) {
      // 没有收尾符：剩下全是正文，原样保留（半截标记不该吞正文）
      out += raw.substring(from);
      break;
    }
    const marker: string = raw.substring(from, to + end.length);
    const parsed: CastMarker | null = parseMarkerOf(config, marker);
    if (parsed !== null) {
      if (plan.role.length === 0) {
        plan.role = parsed.name;
        plan.pool = parsed.pool;
      }
      // 标记本身不念
    } else {
      // 解析不出角色：保留原文，避免误删正文
      out += marker;
    }
    cursor = to + end.length;
  }
  plan.text = out;
  return plan;
}

/** 只取念出来的文字（缓存 key 与合成都用它） */
export function speakTextOf(config: CastSyntaxConfig, raw: string): string {
  return speakPlanOf(config, raw).text;
}
