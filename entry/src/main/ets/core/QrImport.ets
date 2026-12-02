/**
 * 扫码导入的文本解析（上游 ui/association/OnLineImportActivity.kt + ui/qrcode/*）。
 *
 * 上游的导入二维码主要长这样（`src` 是真正要下载的地址，通常过 uri 编码）：
 *
 *   legado://import/bookSource?src=https%3A%2F%2Fexample.com%2FbookSource.json
 *   legado://import/rssSource?src=...
 *   legado://import/replaceRule?src=...
 *   legado://import/textTocRule?src=...
 *   legado://import/httpTTS?src=...
 *   legado://import/dictRule?src=...
 *   legado://import/theme?src=...
 *   legado://import/readConfig?src=...
 *   legado://import/addToBookshelf?src=...
 *   legado://import/importonline?src=...&host=booksource|rsssource|replace|bubble|bubblepack
 *
 * 旧版 scheme `yuedu://` 与 `legado://` 语义相同（上游 JsExtensions:1171 就是这么认的），
 * 这里一并吃下 —— 网上流传的老二维码大多是 yuedu://。
 *
 * 本文件只做**纯逻辑**：把扫码文本解析成「要导入什么 + 从哪导入 + 本应用支不支持」。
 * 真正拉取与落库在页面/vm 里。
 */
import { Codec } from '../utils/Codec';

/** 导入类型 */
export const KIND_BOOK_SOURCE: string = 'bookSource';
export const KIND_RSS_SOURCE: string = 'rssSource';
export const KIND_REPLACE_RULE: string = 'replaceRule';
export const KIND_TEXT_TOC_RULE: string = 'textTocRule';
export const KIND_HTTP_TTS: string = 'httpTts';
export const KIND_DICT_RULE: string = 'dictRule';
export const KIND_THEME: string = 'theme';
export const KIND_READ_CONFIG: string = 'readConfig';
export const KIND_ADD_TO_SHELF: string = 'addToBookshelf';
/** 上游 OnLineImportActivity 的 else 分支：下载后按 Content-Type / JSON 字段嗅探 */
export const KIND_DETERMINE: string = 'determine';
export const KIND_UNKNOWN: string = 'unknown';

/** 扫码后应采取的动作 */
export const ACTION_IMPORT_URL: string = 'import-url';
export const ACTION_IMPORT_JSON: string = 'import-json';
export const ACTION_UNSUPPORTED_KIND: string = 'unsupported-kind';
export const ACTION_EMPTY: string = 'empty';
export const ACTION_UNRECOGNIZED: string = 'unrecognized';

/** 解析结果 */
export class ImportIntent {
  /** 见 KIND_* */
  kind: string = KIND_UNKNOWN;
  /** 真正要导入的内容/地址（scheme 的 src 参数已解码） */
  srcUrl: string = '';
  /** 原始扫码文本 */
  raw: string = '';
  /** 是否来自 legado:// / yuedu:// 深链 */
  fromScheme: boolean = false;
  /** 类型名（人类可读，用于提示） */
  kindLabel: string = '';
}

/** 扫码决策 */
export class ScanDecision {
  /** 见 ACTION_* */
  action: string = ACTION_UNRECOGNIZED;
  intent: ImportIntent = new ImportIntent();
  /** 给用户看的一句话说明 */
  hint: string = '';
  /** 本应用能不能直接导入这个类型 */
  supported: boolean = false;
}

/** 类型 → 中文名 */
export function kindLabelOf(kind: string): string {
  switch (kind) {
    case KIND_BOOK_SOURCE:
      return '书源';
    case KIND_RSS_SOURCE:
      return '订阅源';
    case KIND_REPLACE_RULE:
      return '替换规则';
    case KIND_TEXT_TOC_RULE:
      return '目录规则';
    case KIND_HTTP_TTS:
      return '在线朗读引擎';
    case KIND_DICT_RULE:
      return '字典规则';
    case KIND_THEME:
      return '主题';
    case KIND_READ_CONFIG:
      return '阅读排版配置';
    case KIND_ADD_TO_SHELF:
      return '书籍';
    case KIND_DETERMINE:
      return '待识别导入';
    default:
      return '未知类型';
  }
}

/**
 * 本应用能不能直接导入这个类型。
 *
 * 书源 / 订阅源走各自面板；addToBookshelf 走书源匹配 + 书籍详情；
 * 其余已知类型统一走 OnlineImportPage（规则预览勾选、主题、排版、嗅探）。
 * 只有气泡包和真正无法识别的类型才返回 false。
 */
export function isKindSupported(kind: string): boolean {
  switch (kind) {
    case KIND_BOOK_SOURCE:
    case KIND_RSS_SOURCE:
    case KIND_ADD_TO_SHELF:
    case KIND_REPLACE_RULE:
    case KIND_TEXT_TOC_RULE:
    case KIND_HTTP_TTS:
    case KIND_DICT_RULE:
    case KIND_THEME:
    case KIND_READ_CONFIG:
    case KIND_DETERMINE:
      return true;
    default:
      return false;
  }
}

/** 该类型应该去哪个页面导入（用于提示文案） */
export function pageHintOf(kind: string): string {
  switch (kind) {
    case KIND_BOOK_SOURCE:
      return '书源管理';
    case KIND_RSS_SOURCE:
      return '订阅';
    case KIND_REPLACE_RULE:
      return '替换净化';
    case KIND_TEXT_TOC_RULE:
      return 'TXT 目录规则';
    case KIND_HTTP_TTS:
      return '朗读引擎';
    case KIND_DICT_RULE:
      return '字典规则';
    case KIND_THEME:
      return '自定义主题';
    case KIND_READ_CONFIG:
      return '备份';
    case KIND_ADD_TO_SHELF:
      return '书架';
    default:
      return '';
  }
}

/** path（不含前导 /）→ kind */
function kindOfPath(path: string): string {
  const p: string = path.toLowerCase();
  switch (p) {
    case 'booksource':
      return KIND_BOOK_SOURCE;
    case 'rsssource':
      return KIND_RSS_SOURCE;
    case 'replacerule':
      return KIND_REPLACE_RULE;
    case 'texttocrule':
      return KIND_TEXT_TOC_RULE;
    case 'httptts':
      return KIND_HTTP_TTS;
    case 'dictrule':
      return KIND_DICT_RULE;
    case 'theme':
      return KIND_THEME;
    case 'readconfig':
      return KIND_READ_CONFIG;
    case 'addtobookshelf':
      return KIND_ADD_TO_SHELF;
    default:
      // 上游 else → determineType()：下载后再嗅探，不在这里判死
      return KIND_DETERMINE;
  }
}

/** `bubble` / `bubblepack` 之类的段评气泡包（本应用没有该功能，识别出来只为如实告知） */
function isBubblePath(path: string): boolean {
  const p: string = path.toLowerCase();
  return p === 'bubble' || p === 'bubblepack' || p === 'bubblepackage';
}

/** 从 `a=1&b=2` 里取某个参数（已解码）；找不到返回空串 */
export function queryParam(query: string, key: string): string {
  if (query === null || query === undefined || query.length === 0) {
    return '';
  }
  const parts: string[] = query.split('&');
  for (let i = 0; i < parts.length; i++) {
    const seg: string = parts[i];
    const eq: number = seg.indexOf('=');
    if (eq <= 0) {
      continue;
    }
    if (seg.substring(0, eq) === key) {
      return safeDecode(seg.substring(eq + 1));
    }
  }
  return '';
}

function safeDecode(text: string): string {
  if (text === null || text === undefined) {
    return '';
  }
  try {
    return Codec.decodeUriComponent(text);
  } catch (raw) {
    return text;
  }
}

/** 去掉首尾空白与零宽字符（扫码结果常带） */
export function cleanScanText(text: string): string {
  if (text === null || text === undefined) {
    return '';
  }
  return text.replace(/[\u200b-\u200d\ufeff]/g, '').trim();
}

/**
 * 解析 legado:// / yuedu:// 深链。
 *
 * 刻意手写而不是用 `url.URL`：鸿蒙上 `@ohos.url` 对自定义 scheme 的解析行为
 * 随版本有差异，而这里的格式非常固定（scheme://import/{path}?src=...），
 * 手写反而更可控，也能在单测里直接断言。
 */
export function parseImportUri(text: string): ImportIntent {
  const raw: string = cleanScanText(text);
  const intent: ImportIntent = new ImportIntent();
  intent.raw = raw;
  const lower: string = raw.toLowerCase();
  const isLegado: boolean = lower.startsWith('legado://');
  const isYuedu: boolean = lower.startsWith('yuedu://');
  if (!isLegado && !isYuedu) {
    // 裸 http(s) 地址：书源分享站（shuyuan-api.yiove.com 这类）的「一键导入」就是
    // 直接甩一个 JSON 地址，没有 legado:// 外壳。旧实现这里直接返回空 intent，
    // 于是调用方只能报「缺少 src 参数」或「无法识别导入类型」。
    // 类型未知 → determine，由导入页下载后按 Content-Type / JSON 字段嗅探。
    const head: string = lower.substring(0, 8);
    if (head.startsWith('http://') || head.startsWith('https://')) {
      intent.srcUrl = raw;
      intent.kind = KIND_DETERMINE;
      intent.kindLabel = kindLabelOf(KIND_DETERMINE);
    }
    return intent;
  }
  intent.fromScheme = true;
  const schemeLen: number = isLegado ? 'legado://'.length : 'yuedu://'.length;
  let rest: string = raw.substring(schemeLen);
  // 兼容 `legado:///bubble`（三斜杠）
  while (rest.startsWith('/')) {
    rest = rest.substring(1);
  }
  let query: string = '';
  const qIdx: number = rest.indexOf('?');
  if (qIdx >= 0) {
    query = rest.substring(qIdx + 1);
    rest = rest.substring(0, qIdx);
  }
  // rest 形如 `import/bookSource` 或（importonline 时）`import/importonline`
  let path: string = rest;
  const slash: number = path.indexOf('/');
  const firstSeg: string = slash >= 0 ? path.substring(0, slash) : path;
  if (slash >= 0) {
    path = path.substring(slash + 1);
  } else {
    path = '';
  }
  intent.srcUrl = queryParam(query, 'src');

  if (firstSeg.toLowerCase() !== 'import') {
    // 不是导入深链（可能是别的 legado:// 路由），交给调用方按普通文本处理
    intent.kind = KIND_UNKNOWN;
    return intent;
  }
  if (isBubblePath(path)) {
    intent.kind = KIND_UNKNOWN;
    intent.kindLabel = '段评气泡包';
    return intent;
  }
  if (path.toLowerCase() === 'importonline') {
    // host 参数（上游用 uri.host，但写成 query 的也有）
    let host: string = queryParam(query, 'host').toLowerCase();
    if (host.length === 0) {
      // 少数实现把类型放在 src 的 host 上（legado://import/importonline?src=... 无法判断）
      host = '';
    }
    switch (host) {
      case 'booksource':
        intent.kind = KIND_BOOK_SOURCE;
        break;
      case 'rsssource':
        intent.kind = KIND_RSS_SOURCE;
        break;
      case 'replace':
        intent.kind = KIND_REPLACE_RULE;
        break;
      case 'bubble':
      case 'bubblepack':
        intent.kind = KIND_UNKNOWN;
        intent.kindLabel = '段评气泡包';
        break;
      default:
        // 上游 importonline 的 else → determineType()：下载后嗅探
        intent.kind = KIND_DETERMINE;
        break;
    }
  } else {
    intent.kind = kindOfPath(path);
  }
  intent.kindLabel = intent.kindLabel.length > 0 ? intent.kindLabel : kindLabelOf(intent.kind);
  return intent;
}

// ─────────────── determineType：无 path 时的类型嗅探 ───────────────

/**
 * 上游 OnLineImportViewModel.determineType()：响应 Content-Type 为
 * application/zip 或 application/octet-stream → 阅读排版配置（zip），
 * 其它 → 按 JSON 内容猜类型后走对应导入器。
 * 这里返回 KIND_*；'' 表示非 zip（继续走 JSON 嗅探）。
 */
export function kindOfContentType(contentType: string): string {
  const lower: string = contentType.toLowerCase();
  const semi: number = lower.indexOf(';');
  const mime: string = (semi >= 0 ? lower.substring(0, semi) : lower).trim();
  if (mime === 'application/zip' || mime === 'application/octet-stream') {
    return KIND_READ_CONFIG;
  }
  return '';
}

/**
 * 上游 BaseAssociationViewModel.importJson 的字段判定顺序（严格照抄，不要改成"近名字段"）：
 *   bookSourceUrl → sourceUrl → pattern → themeName → showRule → name+rule → name+url
 * 数组只取 `$[0]`（与上游 jsonPath 一致）；都不匹配就是"格式不对"。
 */
export function kindOfJsonContent(text: string): string {
  const trimmed: string = cleanScanText(text);
  if (trimmed.length < 2) {
    return KIND_UNKNOWN;
  }
  try {
    const parsed: ESObject = JSON.parse(trimmed) as ESObject;
    const value: ESObject = Array.isArray(parsed)
      ? (parsed as ESObject[])[0] : parsed;
    if (value === null || value === undefined || typeof value !== 'object') {
      return KIND_UNKNOWN;
    }
    const obj: Record<string, ESObject> = value as Record<string, ESObject>;
    if (obj['bookSourceUrl'] !== undefined) {
      return KIND_BOOK_SOURCE;
    }
    if (obj['sourceUrl'] !== undefined) {
      return KIND_RSS_SOURCE;
    }
    if (obj['pattern'] !== undefined) {
      return KIND_REPLACE_RULE;
    }
    if (obj['themeName'] !== undefined) {
      return KIND_THEME;
    }
    if (obj['showRule'] !== undefined) {
      return KIND_DICT_RULE;
    }
    if (obj['name'] !== undefined && obj['rule'] !== undefined) {
      return KIND_TEXT_TOC_RULE;
    }
    if (obj['name'] !== undefined && obj['url'] !== undefined) {
      return KIND_HTTP_TTS;
    }
  } catch (e) {
    return KIND_UNKNOWN;
  }
  return KIND_UNKNOWN;
}

/** determineType 的纯逻辑入口：先看 Content-Type，非 zip 再看 JSON 内容 */
export function determineImportKind(contentType: string, body: string): string {
  const byType: string = kindOfContentType(contentType);
  return byType.length > 0 ? byType : kindOfJsonContent(body);
}

/** 看着像不像 JSON（书源/规则导出的粘贴内容） */
export function looksLikeJson(text: string): boolean {
  const t: string = cleanScanText(text);
  if (t.length < 2) {
    return false;
  }
  const head: string = t.substring(0, 1);
  const tail: string = t.substring(t.length - 1);
  // 首尾必须**配对**：`[` 配 `]`、`{` 配 `}`。
  // 只判"首是括号、尾是括号"会把半截 JSON（`[{"a":1}`）也当成完整内容，
  // 结果拿残码去导入，报一堆解析错。
  return (head === '[' && tail === ']') || (head === '{' && tail === '}');
}

/** 是不是 http(s) 地址 */
export function looksLikeHttpUrl(text: string): boolean {
  const t: string = cleanScanText(text).toLowerCase();
  return t.startsWith('http://') || t.startsWith('https://');
}

/**
 * 扫码文本 → 决策。
 *
 * 判断顺序（先特异后一般）：
 *   ① 空 → empty
 *   ② legado:// / yuedu:// 深链 → 按 path 定类型
 *   ③ JSON → 按 JSON 导入
 *   ④ http(s) 地址 → 在线导入（类型未知，按当前页面语境处理）
 *   ⑤ 其它 → 无法识别
 */
export function classifyScanText(text: string): ScanDecision {
  const decision: ScanDecision = new ScanDecision();
  const raw: string = cleanScanText(text);
  if (raw.length === 0) {
    decision.action = ACTION_EMPTY;
    decision.hint = '没有扫描到内容';
    return decision;
  }

  const intent: ImportIntent = parseImportUri(raw);
  decision.intent = intent;

  if (intent.fromScheme) {
    if (intent.srcUrl.length === 0) {
      decision.action = ACTION_UNRECOGNIZED;
      decision.hint = '二维码里没有导入地址（缺少 src 参数）';
      return decision;
    }
    if (intent.kind === KIND_BOOK_SOURCE || intent.kind === KIND_RSS_SOURCE) {
      decision.action = ACTION_IMPORT_URL;
      decision.supported = true;
      decision.hint = `识别到${intent.kindLabel}地址，将在线导入`;
      return decision;
    }
    if (intent.kind === KIND_ADD_TO_SHELF) {
      decision.action = ACTION_IMPORT_URL;
      decision.supported = true;
      decision.hint = '识别到书籍链接，将查找书源并加入书架';
      return decision;
    }
    if (intent.kind === KIND_UNKNOWN) {
      decision.action = ACTION_UNSUPPORTED_KIND;
      decision.supported = false;
      decision.hint = intent.kindLabel.length > 0 && intent.kindLabel !== '未知类型'
        ? `这是${intent.kindLabel}，本应用不支持导入该类型`
        : '无法识别这个二维码的导入类型';
      return decision;
    }
    if (isKindSupported(intent.kind)) {
      decision.action = ACTION_IMPORT_URL;
      decision.supported = true;
      decision.hint = intent.kind === KIND_DETERMINE
        ? '识别到在线导入地址，将下载后自动识别类型'
        : `识别到${intent.kindLabel}地址，将在线导入`;
      return decision;
    }
    decision.action = ACTION_UNSUPPORTED_KIND;
    decision.supported = false;
    decision.hint = `这是${intent.kindLabel}二维码，本应用暂不支持直接导入；`
      + `可在「${pageHintOf(intent.kind)}」里手动导入`;
    return decision;
  }

  if (looksLikeJson(raw)) {
    const kind: string = kindOfJsonContent(raw);
    if (!isKindSupported(kind)) {
      decision.action = ACTION_UNRECOGNIZED;
      decision.hint = 'JSON 格式不对：没有识别出书源 / 订阅 / 规则 / 主题';
      return decision;
    }
    decision.action = ACTION_IMPORT_JSON;
    decision.supported = true;
    decision.intent.kind = kind;
    decision.intent.kindLabel = kindLabelOf(kind);
    decision.hint = `识别到 JSON 内容，将按${decision.intent.kindLabel}导入`;
    return decision;
  }

  if (looksLikeHttpUrl(raw)) {
    decision.action = ACTION_IMPORT_URL;
    decision.supported = true;
    decision.intent.srcUrl = raw;
    decision.intent.kind = KIND_BOOK_SOURCE;
    decision.intent.kindLabel = kindLabelOf(KIND_BOOK_SOURCE);
    decision.hint = '识别到在线地址，将按书源地址导入';
    return decision;
  }

  decision.action = ACTION_UNRECOGNIZED;
  decision.hint = '这不是导入二维码（既不是 legado:// 地址，也不是 JSON 或网址）';
  return decision;
}
