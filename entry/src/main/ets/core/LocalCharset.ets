/**
 * 本地书编码切换（上游 read menu 的 `charset` 动作）。
 *
 * 上游 ReadMenuActionDefs 里 `charset` 的适用条件是 `state.isLocalBook` ——
 * 网络书有 HTTP 响应头/meta 可以判编码，本地 TXT **没有任何元信息**，
 * 导入时猜错（或用户在别处生成的 GBK 文件）就会整本乱码，只能在阅读中手动切。
 *
 * 本工程 Book.charset 已有、LocalBookLoader 也真的按它解码，
 * 但**阅读器里没有切换入口**，导入时猜错就只能删了重导。
 *
 * 纯逻辑放这里（Node 可断言）：候选顺序、别名归一、循环切换。
 * 真正的解码在 utils/Codec.decodeBytes（利用 TextDecoder 的 gbk/big5 支持）。
 */

import { Codec } from '../utils/Codec';

/**
 * 候选编码（顺序即「换编码」按钮的循环顺序，UTF-8 在最前当默认）。
 *
 * **不放 GB18030**：Codec.normalizeCharsetName 把 gb18030/gb2312/cp936 全部归一成 GBK
 * （GB18030 是 GBK 超集，用 GBK 解码足够覆盖）。若把它列进来，canonicalCharset 会把它
 * 归一成 GBK，循环时这一档永远进不去 —— 按钮看着有 6 档实际只有 5 档。
 */
export const CHARSET_CANDIDATES: string[] = ['UTF-8', 'GBK', 'BIG5', 'UTF-16LE', 'UTF-16BE'];

/** 给用户看的中文名（与 CHARSET_CANDIDATES 一一对应） */
export const CHARSET_LABELS: string[] = ['UTF-8', 'GBK（国标/GB18030）', 'Big5（繁体）',
  'UTF-16 LE', 'UTF-16 BE'];

/** 列表长度必须一致（加编码时两处都要加） */
export function charsetOptionCount(): number {
  return CHARSET_CANDIDATES.length;
}

/**
 * 归一编码名到候选表里的规范写法。
 *
 * 复用 Codec.normalizeCharsetName（它已经把 utf8 / GB2312 / gb_2312-80 这类别名
 * 统一过了），再把结果对齐到候选表；不在候选表里的返回 UTF-8，
 * 避免 UI 上出现一个界面上选不到的当前值。
 */
export function canonicalCharset(name: string): string {
  const normalized: string = Codec.normalizeCharsetName(name === undefined ? '' : name);
  const upper: string = normalized.toUpperCase().replace(/_/g, '-');
  for (let i = 0; i < CHARSET_CANDIDATES.length; i++) {
    if (CHARSET_CANDIDATES[i] === upper) {
      return CHARSET_CANDIDATES[i];
    }
  }
  // TextDecoder 认 utf-16（小端）与 utf-16le 等价
  if (upper === 'UTF-16' || upper === 'UTF16LE') {
    return 'UTF-16LE';
  }
  return 'UTF-8';
}

/** 当前编码 → 候选表下标 */
export function charsetIndex(name: string): number {
  const canonical: string = canonicalCharset(name);
  const at: number = CHARSET_CANDIDATES.indexOf(canonical);
  return at >= 0 ? at : 0;
}

/** 当前编码的显示名 */
export function charsetLabel(name: string): string {
  return CHARSET_LABELS[charsetIndex(name)];
}

/** 循环到下一个编码（"换编码"按钮用） */
export function nextCharset(name: string): string {
  const at: number = charsetIndex(name);
  return CHARSET_CANDIDATES[(at + 1) % CHARSET_CANDIDATES.length];
}

/** 是否应该在阅读器里显示"编码"入口：只有本地书需要（网络书看响应头） */
export function shouldOfferCharset(isLocalBook: boolean): boolean {
  return isLocalBook;
}

/**
 * 乱码粗判：用来在切换后提示"这次看起来正常了"。
 *
 * 不做完整编码检测（那是 utils/Codec.detectCharset 的事），只看两个强信号：
 * U+FFFD 替换字符、以及控制字符比例异常 —— 真乱码时这两者几乎必然出现。
 */
export function looksGarbled(text: string): boolean {
  if (text.length === 0) {
    return false;
  }
  let bad: number = 0;
  const sample: number = Math.min(text.length, 4000);
  for (let i = 0; i < sample; i++) {
    const code: number = text.charCodeAt(i);
    if (code === 0xFFFD) {
      bad += 2; // 替换字符是很强的信号
      continue;
    }
    if (code < 0x20 && code !== 0x0A && code !== 0x0D && code !== 0x09) {
      bad += 1; // 换行/回车/制表以外的控制字符
      continue;
    }
    if (code >= 0xE000 && code <= 0xF8FF) {
      bad += 1; // 私用区：GBK 被当 UTF-8 解时的典型产物
    }
  }
  return bad * 20 > sample;
}

/** 切换结果文案（成功/仍可能乱码，两种都说清） */
export function charsetSwitchTip(charset: string, garbled: boolean): string {
  const label: string = charsetLabel(charset);
  if (garbled) {
    return `已切到 ${label}，但仍可能有乱码，继续换下一个编码试试`;
  }
  return `已切到 ${label}`;
}
