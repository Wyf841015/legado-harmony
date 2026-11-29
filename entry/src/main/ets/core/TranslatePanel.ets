/**
 * 正文翻译面板的纯逻辑（阅读器「翻译本章」用）。
 *
 * 背景：translate/ 下 TranslateEngine / TranslateBatcher / TranslateCache / DictLookup /
 * RuleDictQuery 五个文件早就写完了（translate_core_test 264 条断言），但**没有任何 UI
 * 消费方** —— 用户点不到翻译，等于没有这个功能。
 *
 * 本文件只放「跟 IO 无关、但容易写错」的部分，让它们能被 Node 断言钉住：
 *   · 段落 → 送翻文本（空段要丢掉：空行会被 TranslateBatcher 当成有效行，白发请求）
 *   · 目标语言：当前语言 = 目标语言时没什么好翻的，要能识别出来（否则点一次白等一圈）
 *   · 结果文案（成功/部分失败/失败各自的措辞）
 */

/** 目标语言（与 translate/TranslateEngine 的 TARGET_LANGUAGES 顺序一致） */
export const TRANSLATE_TARGET_CODES: string[] = ['zh', 'en', 'ja', 'ko', 'ru'];
export const TRANSLATE_TARGET_LABELS: string[] = ['简体中文', 'English', '日本語', '한국어', 'Русский'];
export const TRANSLATE_TARGET_DEFAULT_INDEX: number = 0;

/** 夹取目标语言下标（非法/越界回落到默认） */
export function clampTargetIndex(index: number): number {
  if (!Number.isFinite(index)) {
    return TRANSLATE_TARGET_DEFAULT_INDEX;
  }
  const v: number = Math.round(index);
  if (v < 0 || v >= TRANSLATE_TARGET_CODES.length) {
    return TRANSLATE_TARGET_DEFAULT_INDEX;
  }
  return v;
}

/** 下标 → 语言代码 */
/** 语种代码 → 目标语言下拉下标（找不到回落默认） */
export function targetIndexOfCode(code: string): number {
  for (let i = 0; i < TRANSLATE_TARGET_CODES.length; i++) {
    if (TRANSLATE_TARGET_CODES[i] === code) {
      return i;
    }
  }
  return TRANSLATE_TARGET_DEFAULT_INDEX;
}

export function targetCodeAt(index: number): string {
  return TRANSLATE_TARGET_CODES[clampTargetIndex(index)];
}

/** 下标 → 语言显示名 */
export function targetLabelAt(index: number): string {
  return TRANSLATE_TARGET_LABELS[clampTargetIndex(index)];
}

/** 语言代码 → 下标（不认识返回 -1，调用方据此判断"历史配置已下线"） */
export function targetIndexOf(code: string): number {
  return TRANSLATE_TARGET_CODES.indexOf(code);
}

/**
 * 段落数组 → 送翻文本。
 *
 * 逐段保留顺序、丢掉空段与纯空白段（发送空行只会浪费一次请求配额，
 * 还会让切块的段落计数和原文对不上，结果拼回时错位）。
 */
export function paragraphsToSource(paragraphs: string[]): string {
  const kept: string[] = [];
  for (let i = 0; i < paragraphs.length; i++) {
    const p: string = paragraphs[i];
    if (p.trim().length === 0) {
      continue;
    }
    kept.push(p);
  }
  return kept.join('\n');
}

/** 送翻前的字符数（面板上显示"本章 N 字"） */
export function sourceCharCount(paragraphs: string[]): number {
  let n: number = 0;
  for (let i = 0; i < paragraphs.length; i++) {
    const p: string = paragraphs[i].trim();
    n += p.length;
  }
  return n;
}

/** 这一章值不值得翻（空章/极短章别浪费请求） */
export const TRANSLATE_MIN_CHARS: number = 8;

export function shouldTranslate(paragraphs: string[]): boolean {
  return sourceCharCount(paragraphs) >= TRANSLATE_MIN_CHARS;
}

/**
 * 目标语言与正文语言相同时不必翻。
 *
 * @param detected 正文语言（translate/TranslateEngine.detectLanguage 的结果；unknown 表示判不出）
 */
export function isSameLanguage(detected: string, target: string): boolean {
  if (detected.length === 0 || detected === 'unknown' || target.length === 0) {
    return false;
  }
  return detected === target;
}

/** 结果文案：部分失败也要如实说，不能让用户以为整章都翻好了 */
export function translateResultText(partial: boolean, failedChunks: number,
  cacheHits: number, requestCount: number): string {
  if (failedChunks <= 0) {
    return cacheHits > 0
      ? `完成（${cacheHits} 段命中缓存，${requestCount} 次请求）`
      : `完成（${requestCount} 次请求）`;
  }
  if (partial) {
    return `部分完成：${failedChunks} 段翻译失败，已保留原文`;
  }
  return '翻译失败：所有分段都没能翻出来';
}

/** 译文按行还原成段落（与送翻时的"丢空行"对应，行数一致才能逐段对照） */
export function splitTranslatedLines(translated: string): string[] {
  if (translated.length === 0) {
    return [];
  }
  const lines: string[] = translated.split('\n');
  const out: string[] = [];
  for (let i = 0; i < lines.length; i++) {
    const line: string = lines[i];
    if (line.trim().length === 0) {
      continue;
    }
    out.push(line);
  }
  return out;
}
