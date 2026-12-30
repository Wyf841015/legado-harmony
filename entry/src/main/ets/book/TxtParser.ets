/**
 * 迁移自 legado（app/src/main/java/io/legado/app/model/localBook/）：
 *   · TextFile.kt                  → getChapterList() / analyze(pattern) 的章节切分主流程
 *   · TxtTocRuleSelector.kt        → selectRule() / countChapterLikeMatches()（含 MIN_TXT_TOC_CHAPTER_MATCHES 语义）
 *   · data/entities/TxtTocRule.kt  → TxtTocRule 接口（字段一一对应）
 *   · assets/defaultData/txtTocRule.json → BUILTIN_TOC_RULES（内置目录规则，原文照搬）
 *
 * 与 Kotlin 侧的差异（都是「平台能力换实现」或「按本项目要求收紧」，不是功能省略）：
 *   · **按行切分**：任务要求「按行匹配切分」，一条命中行 = 一章的起点，章节边界永远落在行边界上。
 *     Kotlin 是对整个 buffer 跑 findAll、能在行中间切开章节。副作用：跨行断言（「双标题」规则那种
 *     `…$ (?=第X章)`）在行模式下永不命中 —— 那两条内置规则默认也是 disabled，不影响默认行为。
 *   · 内置规则原文照搬，但做了两处正则语法适配（不是语义改写）：
 *       1) Kotlin 的行内全局标志 `(?m)`/`(?im)` 剥掉，改由 RegExp 的 flags 表达；
 *       2) 定宽后顾 `(?<=X)` → 前缀组 `(?:^|X)`（老大难的引擎兼容问题，顺带让「行首」也能命中）。
 *   · 位置坐标：start/end 是**文件字节偏移**（与 Kotlin 一致，阅读器按字节区间回读正文），不是字符下标。
 *     totalLength = 文件字节数；charCount = 解码后的字符数。
 *   · 编码探测：Kotlin 用 icu4j 的 CharsetDetector 统计模型；这里用已有的 utils 能力
 *     （FileUtils.metaCharset + Codec.detectCharset：BOM / UTF-16 null 模式 / UTF-8 严格校验 / GBK·BIG5 双字节合法率），
 *     一个字节都不重写。探测样本会先裁到最后一个换行（否则按字节硬截会把 UTF-8 书误判成 GBK）。
 *   · 大文件：Kotlin 用 512KB buffer + 回退到最后一个 \n；这里同一套思路，但块大小可配（默认 1MB），
 *     全程只在内存里保留「一块 + 上一块的残行」，50MB 的书不会一次性入内存。
 *   · Kotlin 的 getSplitLongChapter() 会真的把超长章拆成子章；本任务只要求「提示」，故只写 warnings，
 *     不改章节数（把整本书压成一章时也能从 warnings 里看出原因）。
 *   · 无规则命中时 Kotlin 按 maxLengthWithNoToc 强制分章；本任务要求退化成「全文一章」，故按任务实现。
 *   · 纯函数式：不碰 DB、不读设置（Kotlin 走 appDb 与 ReadSettingsGateway）。自定义目录规则由调用方
 *     （Repository）从 txtTocRules 表读出来后经 userRules 传入；也不 import rule/ 下任何东西，避免循环依赖。
 *   · 新增（上游没有，本项目要求）：同名章节去重、空白章节跳过、超长章节告警、
 *     章节标题的 `$1`/`$2` 捕获组命名、readChapterContent 按字节区间回读正文。
 */
import { fileIo as fs, ReadOptions } from '@kit.CoreFileKit';
import { BookChapter, md5Encode16 } from '../core/BookChapter';
import { Codec } from '../utils/Codec';
import { FileUtils } from '../utils/FileUtils';
import { StringUtils } from '../utils/StringUtils';
import { safeCompile } from '../rule/SafeRegex';

/* ═══════════ 常量 ═══════════ */

/** 无规则命中、全书压成一章时的章节标题 */
export const WHOLE_BOOK_TITLE: string = '全文';

/** 首个章节标题之前的内容自成「前言」一章（legado 里也是硬编码这两个字） */
export const PREFACE_TITLE: string = '前言';

/** 超长章节告警阈值（字数），任务约定 50 万 */
export const DEFAULT_LONG_CHAPTER_THRESHOLD: number = 500000;

/**
 * P0 修复：超长章节按字节偏移拆成子章的目标大小（512KB）。
 * 参考 legado 的 getSplitLongChapter()：10MB 单章一次读进内存会卡死/闪退，
 * 拆成 512KB 的子章后每章只读一小段。
 */
export const SPLIT_CHAPTER_TARGET_BYTES: number = 512 * 1024;
/** 只有超过这个字节数的章才拆（小于阈值不拆，避免正常长章被切碎） */
export const SPLIT_CHAPTER_MIN_BYTES: number = 1024 * 1024;
/** 拆章时读多少字节来找换行边界（够覆盖一个最长段落即可） */
export const SPLIT_BOUNDARY_WINDOW: number = 4096;

/** 分块读取的默认块大小：1MB（Kotlin 的 bufferSize 是 512000，这里略放大以减少 IO 次数） */
export const DEFAULT_CHUNK_SIZE: number = 1 << 20;

/** 选规则时读的样本文本字节数（Kotlin bufferSize = 512000，一致） */
export const DEFAULT_SAMPLE_BYTES: number = 512000;

/** 认定一条规则「命中」所需的最少章节样匹配数（TxtTocRuleSelector.MIN_TXT_TOC_CHAPTER_MATCHES） */
export const MIN_TOC_MATCHES: number = 2;

/** 统计章节样匹配时的最小间隔（字符）：匹配每一行/每一段的烂规则会被这个条件压到很低 */
export const MIN_MATCH_GAP: number = 1000;

/** 章节标题最大长度（超出截断，防止 `^.{1,30}$` 这类规则吃到整段） */
export const MAX_CHAPTER_TITLE_LENGTH: number = 100;

/** 前言截取给 intro 的最大字符数（Kotlin 也是 500） */
export const MAX_INTRO_LENGTH: number = 500;

/** 一次解析最多产出的告警条数（其余折叠成一条汇总） */
export const MAX_WARNINGS: number = 20;

/** 规则来源：用户自定义 */
export const RULE_SOURCE_USER: string = 'user';
/** 规则来源：内置规则集 */
export const RULE_SOURCE_BUILTIN: string = 'builtin';
/** 规则来源：没有规则命中（全文一章） */
export const RULE_SOURCE_NONE: string = 'none';

/** 行尾的 CR（CRLF 残留），不是正则元字符以外的特殊写法，单独提出来免得每次都编译 */
const CR: number = 13;
/** 换行符 */
const LF: number = 0x0A;

/**
 * TXT 目录规则。字段与 legado entities/TxtTocRule.kt 一一对应：
 * 谁持有数据（Repository 从 txtTocRules 表读）由数据层决定，本文件只消费。
 */
export interface TxtTocRule {
  /** 规则名（会原样回填进 TxtParseResult.usedRule） */
  name: string;
  /** 章节标题正则，Kotlin/Java 语法（支持 `(?m)` 前缀与捕获组） */
  chapterRule: string;
  /** 分卷标题正则，空串表示不区分分卷 */
  volumeRule: string;
  /** 规则示例（仅展示用） */
  example: string;
  /** 排序号，越小越优先 */
  serialNumber: number;
  /** 是否启用 */
  enable: boolean;
}

/** 解析参数。全部字段必填，用 defaultOptions() 取默认值再改需要的那几项。 */
export interface TxtParseOptions {
  /** 用户自定义目录规则（优先级最高），按 serialNumber 升序尝试 */
  userRules: TxtTocRule[];
  /** 指定编码；空串 = 自动探测 */
  charset: string;
  /** 写入 BookChapter.bookUrl */
  bookUrl: string;
  /** 书名，参与虚拟 url 生成（对应 legado 的 book.originName） */
  bookName: string;
  /** 超长章节告警阈值（字数） */
  longChapterThreshold: number;
  /** 分块读取的块大小（字节） */
  chunkSize: number;
  /** 选规则时读的样本文本字节数 */
  sampleBytes: number;
  /** 是否对同名章节去重 */
  dedupeSameTitle: boolean;
  /** 认定规则命中的最少匹配数（1 = 命中即用） */
  minTocMatches: number;
  /** 是否把超长章节按字节偏移拆成子章（默认 true，防大文件卡死） */
  splitLongChapter: boolean;
}

/** 解析结果。章节列表可直接交给 Repository 入库。 */
export class TxtParseResult {
  /** 章节列表（已去重、已编号、已生成虚拟 url），按阅读顺序 */
  chapters: BookChapter[] = [];
  /** 实际使用的编码名，如 'UTF-8' / 'GBK' / 'BIG5' / 'UTF-16LE' */
  charset: string = 'UTF-8';
  /** 文件字节长度（与章节 start/end 同一坐标系） */
  totalLength: number = 0;
  /** 命中的规则名；空串表示没有规则命中（全文一章） */
  usedRule: string = '';
  /** 规则来源：RULE_SOURCE_USER / RULE_SOURCE_BUILTIN / RULE_SOURCE_NONE */
  usedRuleSource: string = RULE_SOURCE_NONE;
  /** 选中规则的分卷正则原文（空串表示不区分分卷） */
  volumeRule: string = '';
  /** 解码后的全文字符数 */
  charCount: number = 0;
  /** 前言正文（首个标题之前的内容，截前 500 字），可用于回填 book.intro */
  intro: string = '';
  /** 告警：编码置信度低、超长章节、空文件等 */
  warnings: string[] = [];
}

/** 规则选择结果（内部用，也 export 出来便于单测） */
export class TxtRuleSelection {
  /** 选中的规则，null = 没选中 */
  rule: TxtTocRule | null = null;
  /** 来源，见 RULE_SOURCE_* */
  source: string = RULE_SOURCE_NONE;
  /** 已编译的章节正则 */
  chapterPattern: RegExp | null = null;
  /** 已编译的分卷正则 */
  volumePattern: RegExp | null = null;
}

/* ═══════════ 内置目录规则（assets/defaultData/txtTocRule.json 原文） ═══════════ */

/**
 * legado 内置的 TXT 目录规则，按 serialNumber 升序。
 * `enable` 沿用上游默认值：默认启用的那批就是上游 `txtTocRuleDao.enabled` 的内容，
 * disabled 的那批留给用户在设置里手工开启（本文件不读设置，只看 enable）。
 */
export const BUILTIN_TOC_RULES: TxtTocRule[] = [
  {
    name: '目录(去空白)',
    chapterRule: '(?:^|[　\\s])(?:序章|楔子|正文(?!完|结)|终章|后记|尾声|番外|第\\s{0,4}[\\d〇零一二两三四五六七八九十百千万壹贰叁肆伍陆柒捌玖拾佰仟]+?\\s{0,4}(?:章|节(?!课)|卷|集(?![合和]))).{0,30}$',
    volumeRule: '第\\s{0,4}[\\d〇零一二两三四五六七八九十百千万壹贰叁肆伍陆柒捌玖拾佰仟]+?\\s{0,4}(?:卷|集(?![合和]))',
    example: '第一章 假装第一章前面有空白但我不要',
    serialNumber: 0,
    enable: true
  },
  {
    name: '目录',
    chapterRule: '^[ 　\\t]{0,4}(?:序章|楔子|正文(?!完|结)|终章|后记|尾声|番外|第\\s{0,4}[\\d〇零一二两三四五六七八九十百千万壹贰叁肆伍陆柒捌玖拾佰仟]+?\\s{0,4}(?:章|节(?!课)|卷|集(?![合和])|部(?![分赛游])|篇(?!张))).{0,30}$',
    volumeRule: '第\\s{0,4}[\\d〇零一二两三四五六七八九十百千万壹贰叁肆伍陆柒捌玖拾佰仟]+?\\s{0,4}(?:卷|集(?![合和]))',
    example: '第一章 标准的粤语就是这样',
    serialNumber: 1,
    enable: true
  },
  {
    name: '目录(匹配简介)',
    chapterRule: '(?:^|[　\\s])(?:(?:内容|文章)?简介|文案|前言|序章|楔子|正文(?!完|结)|终章|后记|尾声|番外|第\\s{0,4}[\\d〇零一二两三四五六七八九十百千万壹贰叁肆伍陆柒捌玖拾佰仟]+?\\s{0,4}(?:章|节(?!课)|卷|集(?![合和])|部(?![分赛游])|回(?![合来事去])|场(?![和合比电是])|篇(?!张))).{0,30}$',
    volumeRule: '第\\s{0,4}[\\d〇零一二两三四五六七八九十百千万壹贰叁肆伍陆柒捌玖拾佰仟]+?\\s{0,4}(?:卷|集(?![合和]))',
    example: '简介 老夫诸葛村夫',
    serialNumber: 2,
    enable: false
  },
  {
    name: '目录(古典、轻小说备用)',
    chapterRule: '^[ 　\\t]{0,4}(?:序章|楔子|正文(?!完|结)|终章|后记|尾声|番外|第\\s{0,4}[\\d〇零一二两三四五六七八九十百千万壹贰叁肆伍陆柒捌玖拾佰仟]+?\\s{0,4}(?:章|节(?!课)|卷|集(?![合和])|部(?![分赛游])|回(?![合来事去])|场(?![和合比电是])|话|篇(?!张))).{0,30}$',
    volumeRule: '第\\s{0,4}[\\d〇零一二两三四五六七八九十百千万壹贰叁肆伍陆柒捌玖拾佰仟]+?\\s{0,4}(?:卷|集(?![合和]))',
    example: '第一章 比上面只多了回和话',
    serialNumber: 3,
    enable: false
  },
  {
    name: '数字(纯数字标题)',
    chapterRule: '(?:^|[　\\s])\\d+\\.?[ 　\\t]{0,4}$',
    volumeRule: '',
    example: '12',
    serialNumber: 4,
    enable: false
  },
  {
    name: '大写数字(纯数字标题)',
    chapterRule: '(?:^|[　\\s])[零一二两三四五六七八九十百千万壹贰叁肆伍陆柒捌玖拾佰仟]{1,12}[ 　\\t]{0,4}$',
    volumeRule: '',
    example: '一百七十',
    serialNumber: 5,
    enable: false
  },
  {
    name: '数字混合(纯数字标题)',
    chapterRule: '(?:^|[　\\s])[零一二两三四五六七八九十百千万壹贰叁肆伍陆柒捌玖拾佰仟\\d]{1,12}[ 　\\t]{0,4}$',
    volumeRule: '',
    example: '12\n一百七十',
    serialNumber: 6,
    enable: false
  },
  {
    name: '数字 可选分隔符 标题名称',
    chapterRule: '^[ 　\\t]{0,4}\\d{1,5}[:：,.， 、_—\\-]?.{1,30}$',
    volumeRule: '',
    example: '1、这个就是标题\n02美好的明天',
    serialNumber: 7,
    enable: true
  },
  {
    name: '大写数字 分隔符 标题名称',
    chapterRule: '^[ 　\\t]{0,4}(?:序章|楔子|正文(?!完|结)|终章|后记|尾声|番外|[零一二两三四五六七八九十百千万壹贰叁肆伍陆柒捌玖拾佰仟]{1,8}章?)[ 、_—\\-].{1,30}$',
    volumeRule: '',
    example: '一、只有前面的数字有差别\n二十四章 我瞎编的标题',
    serialNumber: 8,
    enable: true
  },
  {
    name: '数字混合 分隔符 标题名称',
    chapterRule: '^[ 　\\t]{0,4}(?:序章|楔子|正文(?!完|结)|终章|后记|尾声|番外|[零一二两三四五六七八九十百千万壹贰叁肆伍陆柒捌玖拾佰仟]{1,8}章?[ 、_—\\-]|\\d{1,5}章?[:：,.， 、_—\\-]).{0,30}$',
    volumeRule: '',
    example: '1、人参公鸡\n二百二十章 boy next door',
    serialNumber: 9,
    enable: false
  },
  {
    name: '正文 标题/序号',
    chapterRule: '^[ 　\\t]{0,4}正文[ 　]{1,4}.{0,20}$',
    volumeRule: '',
    example: '正文 我奶常山赵子龙',
    serialNumber: 10,
    enable: true
  },
  {
    name: 'Chapter/Section/Part/Episode 序号 标题',
    chapterRule: '^[ 　\\t]{0,4}(?:[Cc]hapter|[Ss]ection|[Pp]art|ＰＡＲＴ|[Nn][oO][.、]|[Ee]pisode|(?:内容|文章)?简介|文案|前言|序章|楔子|正文(?!完|结)|终章|后记|尾声|番外)\\s{0,4}\\d{1,4}.{0,30}$',
    volumeRule: '',
    example: 'Chapter 1 MyGrandmaIsNB',
    serialNumber: 11,
    enable: true
  },
  {
    name: 'Chapter(去简介)',
    chapterRule: '^[ 　\\t]{0,4}(?:[Cc]hapter|[Ss]ection|[Pp]art|ＰＡＲＴ|[Nn][Oo]\\.|[Ee]pisode)\\s{0,4}\\d{1,4}.{0,30}$',
    volumeRule: '',
    example: 'Chapter 1 MyGrandmaIsNB',
    serialNumber: 12,
    enable: false
  },
  {
    name: '特殊符号 序号 标题',
    chapterRule: '(?:^|[\\s　])[【〔〖「『〈［\\[](?:第|[Cc]hapter)[\\d零一二两三四五六七八九十百千万壹贰叁肆伍陆柒捌玖拾佰仟]{1,10}[章节].{0,20}$',
    volumeRule: '',
    example: '【第一章 后面的符号可以没有',
    serialNumber: 13,
    enable: true
  },
  {
    name: '特殊符号 标题(成对)',
    chapterRule: '(?:^|[\\s　]{0,4})(?:[\\[〈「『〖〔《（【\\(].{1,30}[\\)】）》〕〗』」〉\\]]?|(?:内容|文章)?简介|文案|前言|序章|楔子|正文(?!完|结)|终章|后记|尾声|番外)[ 　]{0,4}$',
    volumeRule: '',
    example: '『加个直角引号更专业』\n(11)我奶常山赵子聋',
    serialNumber: 14,
    enable: false
  },
  {
    name: '特殊符号 标题(单个)',
    chapterRule: '(?:^|[\\s　]{0,4})(?:[☆★✦✧].{1,30}|(?:内容|文章)?简介|文案|前言|序章|楔子|正文(?!完|结)|终章|后记|尾声|番外)[ 　]{0,4}$',
    volumeRule: '',
    example: '☆、晋江作者最喜欢的格式',
    serialNumber: 15,
    enable: true
  },
  {
    name: '章/卷 序号 标题',
    chapterRule: '^[ \\t　]{0,4}(?:(?:内容|文章)?简介|文案|前言|序章|楔子|正文(?!完|结)|终章|后记|尾声|番外|[卷章][\\d零一二两三四五六七八九十百千万壹贰叁肆伍陆柒捌玖拾佰仟]{1,8})[ 　]{0,4}.{0,30}$',
    volumeRule: '',
    example: '卷五 开源盛世',
    serialNumber: 16,
    enable: true
  },
  {
    name: '顶格标题',
    chapterRule: '^\\S.{1,20}$',
    volumeRule: '',
    example: '20字以内顶格写的都是标题',
    serialNumber: 17,
    enable: false
  },
  {
    name: '中文顶格标题',
    chapterRule: '^[一-龟]{1,20}$',
    volumeRule: '',
    example: '20字以内顶格写的中文视为标题',
    serialNumber: 18,
    enable: false
  },
  {
    name: '双标题(前向)',
    chapterRule: '(?:^|[ \\t　]{0,4})第[\\d〇零一二两三四五六七八九十百千万壹贰叁肆伍陆柒捌玖拾佰仟]{1,8}章.{0,30}$(?=[\\s　]{0,8}第[\\d零一二两三四五六七八九十百千万壹贰叁肆伍陆柒捌玖拾佰仟]{1,8}章)',
    volumeRule: '',
    example: '第一章 真正的标题\n第一章 这个不要',
    serialNumber: 19,
    enable: false
  },
  {
    name: '双标题(后向)',
    chapterRule: '(?:^|[ \\t　]{0,4}第[\\d〇零一二两三四五六七八九十百千万壹贰叁肆伍陆柒捌玖拾佰仟]{1,8}章.{0,30}$[\\s　]{0,8})第[\\d零一二两三四五六七八九十百千万壹贰叁肆伍陆柒捌玖拾佰仟]{1,8}章.{0,30}$',
    volumeRule: '',
    example: '第一章 这个标题不要\n第一章真正的标题',
    serialNumber: 20,
    enable: false
  },
  {
    name: '书名 括号 序号',
    chapterRule: '^[一-龥]{1,20}[ 　\\t]{0,4}[(（][\\d〇零一二两三四五六七八九十百千万壹贰叁肆伍陆柒捌玖拾佰仟]{1,8}[)）][ 　\\t]{0,4}$',
    volumeRule: '',
    example: '标题后面数字有括号(12)',
    serialNumber: 21,
    enable: true
  },
  {
    name: '书名 序号',
    chapterRule: '^[一-龥]{1,20}[ 　\\t]{0,4}[\\d〇零一二两三四五六七八九十百千万壹贰叁肆伍陆柒捌玖拾佰仟]{1,8}[ 　\\t]{0,4}$',
    volumeRule: '',
    example: '标题后面数字没有括号124',
    serialNumber: 22,
    enable: true
  },
  {
    name: '特定字符 标题 特定符号',
    chapterRule: '(?:^|\\={3,6}).{1,40}?(?=\\=)',
    volumeRule: '',
    example: '===起这种标题干什么===',
    serialNumber: 23,
    enable: false
  },
  {
    name: '字数分割 分节阅读',
    chapterRule: '(?:^|[ 　\\t]{0,4})(?:.{0,15}分[页节章段]阅读[-_ ]|第\\s{0,4}[\\d零一二两三四五六七八九十百千万]{1,6}\\s{0,4}[页节]).{0,30}$',
    volumeRule: '',
    example: '分节|分页|分段阅读\n第一页',
    serialNumber: 24,
    enable: true
  },
  {
    name: '通用规则',
    chapterRule: '^.{0,6}(?:[引楔]子|正文(?!完|结)|[引序前]言|[序终]章|扉页|[上中下][部篇卷]|卷首语|后记|尾声|番外|={2,4}|第\\s{0,4}[\\d〇零一二两三四五六七八九十百千万壹贰叁肆伍陆柒捌玖拾佰仟]+?\\s{0,4}(?:章|节(?!课)|卷|页[、 　]|集(?![合和])|部(?![分是门落])|篇(?!张))).{0,40}$|^.{0,6}[\\d〇零一二两三四五六七八九十百千万壹贰叁肆伍陆柒捌玖拾佰仟a-z]{1,8}[、. 　].{0,20}$',
    volumeRule: '',
    example: '激进规则,适配更多非常用格式',
    serialNumber: 25,
    enable: false
  }
];

/* ═══════════ 解析状态（行扫描过程中唯一的可变载体） ═══════════ */

class TxtParseState {
  chapterPattern: RegExp | null = null;
  volumePattern: RegExp | null = null;
  chapters: BookChapter[] = [];
  /** 与 chapters 一一对应的「正文字符数」（告警与 wordCount 用） */
  chapterChars: number[] = [];
  /** 当前正在写的章节 */
  cur: BookChapter | null = null;
  curChars: number = 0;
  /** 首个标题之前的内容 */
  prefaceChars: number = 0;
  prefaceText: string = '';
  /** 全文解码字符数 */
  totalChars: number = 0;
  /** 正文起始字节偏移（有 BOM 时不是 0） */
  contentStart: number = 0;
  /** 是否已经见过第一个章节标题 */
  firstTitleSeen: boolean = false;
}

/* ═══════════ TxtParser ═══════════ */

/**
 * TXT 本地书解析器。全部静态方法、无状态：
 *   输入 = 文件路径（或内存文本）+ 选项  →  输出 = 章节列表（不碰 DB）。
 */
export class TxtParser {
  private static readonly INLINE_FLAG_RE: RegExp = /^\(\?([imsux]+)\)/;

  // ────────────────────────── 参数 ──────────────────────────

  /** 默认参数（callers 拿它改需要的那几项即可） */
  static defaultOptions(): TxtParseOptions {
    const options: TxtParseOptions = {
      userRules: [],
      charset: '',
      bookUrl: '',
      bookName: '',
      longChapterThreshold: DEFAULT_LONG_CHAPTER_THRESHOLD,
      chunkSize: DEFAULT_CHUNK_SIZE,
      sampleBytes: DEFAULT_SAMPLE_BYTES,
      dedupeSameTitle: true,
      minTocMatches: MIN_TOC_MATCHES,
      splitLongChapter: true
    };
    return options;
  }

  /** 内置规则（返回副本，避免调用方改到共享常量） */
  static builtinRules(): TxtTocRule[] {
    const out: TxtTocRule[] = [];
    for (let i = 0; i < BUILTIN_TOC_RULES.length; i++) {
      const rule: TxtTocRule = BUILTIN_TOC_RULES[i];
      const copy: TxtTocRule = {
        name: rule.name,
        chapterRule: rule.chapterRule,
        volumeRule: rule.volumeRule,
        example: rule.example,
        serialNumber: rule.serialNumber,
        enable: rule.enable
      };
      out.push(copy);
    }
    return out;
  }

  // ────────────────────────── 对外入口 ──────────────────────────

  /**
   * 解析 TXT 文件（推荐入口；>50MB 的书写入内存的只有一块）。
   * 失败不抛：文件不存在/空文件 → 返回空 chapters + warnings，编码探测失败 → 退 UTF-8。
   */
  static async parseFile(filePath: string, options: TxtParseOptions): Promise<TxtParseResult> {
    const opts: TxtParseOptions = TxtParser.normalizeOptions(options);
    const result: TxtParseResult = new TxtParseResult();
    const size: number = await FileUtils.getLength(filePath);
    result.totalLength = size;
    if (size <= 0) {
      result.warnings.push('文件为空或不存在：' + filePath);
      return result;
    }
    // 1) 编码探测：只看头部（legado 也是读一小段就判）
    const headBytes: number = opts.sampleBytes > 0 ? opts.sampleBytes : DEFAULT_SAMPLE_BYTES;
    const head: Uint8Array = await FileUtils.readHead(filePath, headBytes);
    if (head.length === 0) {
      result.warnings.push('文件头读取失败：' + filePath);
      return result;
    }
    result.charset = TxtParser.detectCharset(head, opts, result.warnings);
    const charset: string = result.charset;
    // 2) BOM 占位：UTF-8 三字节、UTF-16 两字节，正文从 BOM 之后开始
    const contentStart: number = TxtParser.bomLength(head);
    // 3) 选规则：用户规则 > 内置第一命中 > 全文一章
    const sample: string = TxtParser.sampleText(head, contentStart, charset);
    const selection: TxtRuleSelection = TxtParser.selectRule(sample, opts);
    result.usedRule = selection.rule === null ? '' : selection.rule.name;
    result.usedRuleSource = selection.source;
    result.volumeRule = selection.rule === null ? '' : selection.rule.volumeRule;
    if (selection.rule === null) {
      result.warnings.push('没有目录规则命中，全书按一章处理（可给该书指定自定义目录规则）');
    }
    // 4) 逐块扫描切章
    const state: TxtParseState = new TxtParseState();
    state.chapterPattern = selection.chapterPattern;
    state.volumePattern = selection.volumePattern;
    state.contentStart = contentStart;
    try {
      await TxtParser.scanFile(filePath, charset, contentStart, size, opts.chunkSize, state);
    } catch (e) {
      const err = e as Error;
      result.warnings.push('扫描文件失败：' + err.message);
    }
    TxtParser.finishState(state, size);
    TxtParser.fillResult(result, state, opts);
    // 5) 超长章拆成子章（P0：10MB 单章会卡死/闪退，参考 legado getSplitLongChapter）
    if (opts.splitLongChapter) {
      result.chapters = await TxtParser.splitLongChapters(
        filePath, result.chapters, charset, opts.bookUrl, opts.bookName, result.warnings);
    }
    return result;
  }

  /**
   * 解析内存里的文本（无需落盘；主要给导入预览/单测用）。
   * 偏移量按 `Codec.encodeBytes(content, charset)` 得到的字节流计算，
   * UTF-8 下与真实文件字节偏移一致；GBK/BIG5 因 TextEncoder 不支持这些编码会退化成 UTF-8，
   * 此时偏移只在本次调用内自洽（需要回读文件内容请走 parseFile）。
   */
  static parseText(content: string, options: TxtParseOptions): TxtParseResult {
    const opts: TxtParseOptions = TxtParser.normalizeOptions(options);
    const result: TxtParseResult = new TxtParseResult();
    let text: string = content === null || content === undefined ? '' : content;
    if (text.length > 0 && text.charCodeAt(0) === 0xFEFF) {
      text = text.substring(1);
    }
    const charset: string = opts.charset.length > 0 ? Codec.normalizeCharsetName(opts.charset) : 'UTF-8';
    result.charset = charset;
    const bytes: Uint8Array = Codec.encodeBytes(text, charset);
    result.totalLength = bytes.length;
    if (bytes.length === 0) {
      result.warnings.push('文本内容为空');
      return result;
    }
    const sampleLimit: number = opts.sampleBytes > 0 ? opts.sampleBytes : DEFAULT_SAMPLE_BYTES;
    const sampleSlice: Uint8Array = bytes.length > sampleLimit ? bytes.subarray(0, sampleLimit) : bytes;
    const sample: string = TxtParser.sampleText(sampleSlice, 0, charset);
    const selection: TxtRuleSelection = TxtParser.selectRule(sample, opts);
    result.usedRule = selection.rule === null ? '' : selection.rule.name;
    result.usedRuleSource = selection.source;
    result.volumeRule = selection.rule === null ? '' : selection.rule.volumeRule;
    if (selection.rule === null) {
      result.warnings.push('没有目录规则命中，全书按一章处理（可给该书指定自定义目录规则）');
    }
    const state: TxtParseState = new TxtParseState();
    state.chapterPattern = selection.chapterPattern;
    state.volumePattern = selection.volumePattern;
    state.contentStart = 0;
    TxtParser.consumeBlock(bytes, 0, charset, state);
    TxtParser.finishState(state, bytes.length);
    TxtParser.fillResult(result, state, opts);
    return result;
  }

  /**
   * 读单章正文（阅读页用）。按章节的字节区间回读，再按 legado 的口径裁掉标题行。
   * 不做缓存：调用方要缓存请自己拿 start/end 做 key。
   */
  static async readChapterContent(filePath: string, charset: string, chapter: BookChapter): Promise<string> {
    const start: number = chapter.start;
    const end: number = chapter.end;
    if (end <= start) {
      return '';
    }
    const bytes: Uint8Array = await TxtParser.readByteRange(filePath, start, end);
    if (bytes.length === 0) {
      return '';
    }
    let text: string = Codec.decodeBytes(bytes, charset);
    if (text.length > 0 && text.charCodeAt(0) === 0xFEFF) {
      text = text.substring(1);
    }
    // legado: String(buffer, charset).substringAfter(chapter.title).replace(padRegex, "　　")
    const title: string = StringUtils.trim(chapter.title);
    if (title.length > 0) {
      const pos: number = text.indexOf(title);
      if (pos >= 0) {
        text = text.substring(pos + title.length);
      }
    }
    if (text.length > 0 && text.charCodeAt(0) === CR) {
      text = text.substring(1);
    }
    // 开头的连续空行 → 中文段落缩进（legado 的 padRegex = ^[\n\s]+）
    return text.replace(/^[\n\s]+/, '　　');
  }

  // ────────────────────────── 目录规则选择 ──────────────────────────

  /**
   * 选目录规则。优先级（任务约定）：
   *   1. 用户自定义规则（这一档里按上游打法打分，见下）
   *   2. 内置规则集
   *   3. 都没有 → 返回 rule = null（调用方按「全文一章」处理）
   *
   * 同一档内怎么选（照搬 TxtTocRuleSelector.selectTxtTocRule）：
   *   · 先要求「章节样匹配数」>= minTocMatches（默认 2），否则不算命中；
   *   · 命中者取**匹配数最多**的那条，同分取 serialNumber **最小**的那条（即「第一命中」）。
   * 不用「序号最小且命中即用」的原因：内置的 0 号「目录(去空白)」与 1 号「目录」字面几乎一样，
   * 但 1 号多认「第X部/第X篇」；若只按序号取第一条，遇到带「部/篇」的书就会漏掉这些章节
   * （上游正是靠「匹配数最多」把 1 号挑出来的）。同分时仍然退回序号小的，等价于第一命中。
   */
  static selectRule(sample: string, options: TxtParseOptions): TxtRuleSelection {
    const opts: TxtParseOptions = TxtParser.normalizeOptions(options);
    const min: number = opts.minTocMatches > 0 ? opts.minTocMatches : MIN_TOC_MATCHES;
    const selection: TxtRuleSelection = new TxtRuleSelection();
    const users: TxtTocRule[] = TxtParser.sortRules(opts.userRules);
    const userHit: TxtTocRule | null = TxtParser.bestHit(users, sample, min);
    if (userHit !== null) {
      selection.rule = userHit;
      selection.source = RULE_SOURCE_USER;
    } else {
      const builtinHit: TxtTocRule | null = TxtParser.bestHit(TxtParser.sortRules(BUILTIN_TOC_RULES), sample, min);
      if (builtinHit !== null) {
        selection.rule = builtinHit;
        selection.source = RULE_SOURCE_BUILTIN;
      }
    }
    if (selection.rule !== null) {
      const rule: TxtTocRule = selection.rule;
      const chapterPattern: RegExp | null = TxtParser.compilePattern(rule.chapterRule);
      if (chapterPattern === null) {
        // 正则编译不过就不该用它（bestHit 里已经试编过一次，这里是双保险）
        selection.rule = null;
        selection.source = RULE_SOURCE_NONE;
        return selection;
      }
      selection.chapterPattern = chapterPattern;
      const volumePattern: RegExp | null = TxtParser.compilePattern(rule.volumeRule);
      selection.volumePattern = volumePattern;
    }
    return selection;
  }

  /**
   * 统计「章节样」匹配数（TxtTocRuleSelector.countChapterLikeMatches 的等价实现）：
   * 只有与上一处计数匹配间隔超过 minGap 字符的匹配才计数——章节之间总是隔着正文，
   * 而「匹配每一行/每一段」的错误规则会被间隔条件压到很低。空匹配不构成章节，跳过。
   */
  static countChapterLikeMatches(pattern: RegExp, sample: string, minGap: number): number {
    if (sample === null || sample === undefined || sample.length === 0) {
      return 0;
    }
    // 统一 CRLF → LF：部分 JS 引擎的 multiline `$` 只认 \n 不认 \r，
    // 会让以 `.{0,30}$` 结尾的内置目录规则在 CRLF 文本上漏选。
    sample = sample.replace(/\r\n/g, '\n');
    const re: RegExp = TxtParser.withGlobal(pattern);
    let num: number = 0;
    let start: number = 0;
    let guard: number = 0;
    let matched: RegExpExecArray | null = re.exec(sample);
    while (matched !== null) {
      guard++;
      if (guard > 1000000) {
        break;
      }
      const value: string = matched[0];
      if (value.length > 0) {
        if (start === 0 || matched.index - start > minGap) {
          num++;
          start = matched.index + value.length;
        }
      } else {
        // 空匹配（`(?=…)`、空正则）：手动推进，否则 exec 原地打转
        re.lastIndex = matched.index + 1;
      }
      matched = re.exec(sample);
    }
    return num;
  }

  // ────────────────────────── 正则适配 ──────────────────────────

  /**
   * 把 Kotlin/Java 风格的正则串编成 RegExp：
   *   · 剥掉行内全局标志 `(?m)` / `(?im)`，转成 RegExp 的 flags（`x` 无等价物 → 放弃该规则）
   *   · 统一补上 'm'：本引擎按行喂文本，'m' 让 `^`/`$` 的语义与上游一致
   * 编译失败（语法错）返回 null，调用方跳过该规则。
   */
  static compilePattern(pattern: string): RegExp | null {
    if (pattern === null || pattern === undefined) {
      return null;
    }
    let src: string = StringUtils.trim(pattern);
    if (src.length === 0) {
      return null;
    }
    let flags: string = 'm';
    while (src.length > 0) {
      const m: RegExpExecArray | null = TxtParser.INLINE_FLAG_RE.exec(src);
      if (m === null) {
        break;
      }
      const raw: string = m[1];
      if (raw.indexOf('x') >= 0) {
        // Java 的 COMMENTS 模式（忽略空白与 # 注释）在 JS 里没有等价物，硬套只会让正则变味
        return null;
      }
      for (let i = 0; i < raw.length; i++) {
        const ch: string = raw.charAt(i);
        if ('imsu'.indexOf(ch) >= 0 && flags.indexOf(ch) < 0) {
          flags += ch;
        }
      }
      src = src.substring(m[0].length);
    }
    if (src.length === 0) {
      return null;
    }
    try {
      return safeCompile(src, flags);
    } catch (e) {
      return null;
    }
  }

  /**
   * 从匹配结果里取章节标题：
   *   · 有捕获组 → 各非空组按顺序用单空格拼起来（`第(\d+)章\s*(.+)` → "12 开端"；
   *     `(第\d+章)\s*(.+)` → "第12章 开端"，想要前缀就自己括进去）
   *   · 没有捕获组 / 组全空 → 整个匹配串（`$0`）
   * 最后统一 trim、去换行、限长。
   */
  static extractTitle(matched: RegExpExecArray): string {
    let title: string = '';
    if (matched.length > 1) {
      const parts: string[] = [];
      for (let i = 1; i < matched.length; i++) {
        const raw: string | undefined = i < matched.length ? matched[i] : undefined;
        if (raw === undefined || raw === null) {
          continue;
        }
        const piece: string = StringUtils.trim(raw);
        if (piece.length > 0) {
          parts.push(piece);
        }
      }
      title = parts.join(' ');
    }
    if (title.length === 0) {
      title = StringUtils.trim(matched[0]);
    }
    title = title.replace(/\s*[\r\n]+\s*/g, ' ');
    title = StringUtils.trim(title);
    if (title.length > MAX_CHAPTER_TITLE_LENGTH) {
      title = title.substring(0, MAX_CHAPTER_TITLE_LENGTH);
    }
    return title;
  }

  // ────────────────────────── 块扫描 → 行 → 章节 ──────────────────────────

  /** 打开文件按块读，块边界回退到最后一个换行，保证不把多字节字符/行从中间劈开 */
  private static async scanFile(
    filePath: string, charset: string, from: number, to: number, chunkSize: number, state: TxtParseState
  ): Promise<void> {
    const chunk: number = chunkSize > 0 ? chunkSize : DEFAULT_CHUNK_SIZE;
    const file: fs.File = await fs.open(filePath, fs.OpenMode.READ_ONLY);
    try {
      let pos: number = from;
      // 上一块末尾没读完的残行（字节），以及它在文件中的起始偏移
      let carry: Uint8Array = new Uint8Array(0);
      let carryStart: number = from;
      while (pos < to) {
        const want: number = Math.min(chunk, to - pos);
        if (want <= 0) {
          break;
        }
        const buffer: ArrayBuffer = new ArrayBuffer(want);
        const readOptions: ReadOptions = { offset: pos, length: want };
        const readLen: number = await fs.read(file.fd, buffer, readOptions);
        if (readLen <= 0) {
          break;
        }
        pos += readLen;
        const piece: Uint8Array = new Uint8Array(buffer, 0, readLen);
        const data: Uint8Array = TxtParser.concatBytes(carry, piece);
        let cut: number = data.length;
        if (pos < to) {
          // 不是最后一块：裁到最后一个完整行尾，剩下的留到下一块
          const lastBreak: number = TxtParser.findLastLineBreakEnd(data, charset);
          if (lastBreak <= 0) {
            carry = TxtParser.copyBytes(data);
            continue;
          }
          cut = lastBreak;
        }
        TxtParser.consumeBlock(data.subarray(0, cut), carryStart, charset, state);
        carry = TxtParser.copyBytes(data.subarray(cut));
        carryStart += cut;
      }
      if (carry.length > 0) {
        TxtParser.consumeBlock(carry, carryStart, charset, state);
      }
    } finally {
      try {
        await fs.close(file);
      } catch (e) {
        // 关不上也不影响已经解析出来的内容
      }
    }
  }

  /**
   * 消费一块字节：解码 → 用**字节里的换行位置**切行（不是用字符数估），
   * 逐行交给 handleLine。这样 start/end 是精确的文件字节偏移。
   */
  private static consumeBlock(data: Uint8Array, baseOffset: number, charset: string, state: TxtParseState): void {
    if (data.length === 0) {
      return;
    }
    const text: string = Codec.decodeBytes(data, charset);
    if (text.length === 0) {
      return;
    }
    const bounds: number[] = TxtParser.findLineBreaks(data, charset);
    const parts: string[] = text.split('\n');
    if (parts.length === bounds.length + 1) {
      for (let i = 0; i < parts.length; i++) {
        const start: number = (i === 0 ? 0 : bounds[i - 1]) + baseOffset;
        const end: number = (i < bounds.length ? bounds[i] : data.length) + baseOffset;
        TxtParser.handleLine(state, parts[i], start, end);
      }
      return;
    }
    // 极端情况（非法/混杂编码让解码结果的换行数与字节对数不上）：退化成按平均字节宽估算偏移
    const ratio: number = text.length > 0 ? data.length / text.length : 1;
    let pos: number = baseOffset;
    for (let i = 0; i < parts.length; i++) {
      const seg: string = parts[i];
      const width: number = Math.max(1, Math.round((seg.length + 1) * ratio));
      TxtParser.handleLine(state, seg, pos, pos + width);
      pos += width;
    }
  }

  /** 处理一行：命中标题 → 收束上一章、开新章；否则归入当前章（或前言） */
  private static handleLine(state: TxtParseState, rawLine: string, start: number, end: number): void {
    let text: string = rawLine;
    if (text.length > 0 && text.charCodeAt(text.length - 1) === CR) {
      text = text.substring(0, text.length - 1);
    }
    const chars: number = text.length;
    state.totalChars += chars;

    const pattern: RegExp | null = state.chapterPattern;
    let matched: RegExpExecArray | null = null;
    if (pattern !== null && text.length > 0) {
      matched = TxtParser.matchLine(pattern, text);
    }
    if (matched === null) {
      // 普通正文行
      const cur: BookChapter | null = state.cur;
      if (cur !== null) {
        state.curChars += chars;
        if (end > cur.end) {
          cur.end = end;
        }
      } else {
        state.prefaceChars += chars;
        if (state.prefaceText.length < MAX_INTRO_LENGTH) {
          state.prefaceText += text + '\n';
        }
      }
      return;
    }

    // 命中标题：先收束上一章
    const cur: BookChapter | null = state.cur;
    if (cur !== null) {
      cur.end = start;
      cur.wordCount = StringUtils.wordCountFormat(state.curChars);
      if (state.chapterChars.length > 0) {
        state.chapterChars[state.chapterChars.length - 1] = state.curChars;
      }
    } else if (!state.firstTitleSeen && StringUtils.trim(state.prefaceText).length > 0) {
      // 首个标题之前有正文 → 自成「前言」一章（legado 也是这么干的）
      const preface: BookChapter = new BookChapter();
      preface.title = PREFACE_TITLE;
      preface.start = state.contentStart;
      preface.end = start;
      preface.wordCount = StringUtils.wordCountFormat(state.prefaceChars);
      state.chapters.push(preface);
      state.chapterChars.push(state.prefaceChars);
    }
    state.firstTitleSeen = true;

    const chapter: BookChapter = new BookChapter();
    chapter.title = TxtParser.extractTitle(matched);
    chapter.start = start;
    chapter.end = end;
    const volumePattern: RegExp | null = state.volumePattern;
    if (volumePattern !== null) {
      chapter.isVolume = volumePattern.test(chapter.title);
    }
    state.chapters.push(chapter);
    state.chapterChars.push(0);
    state.cur = chapter;
    state.curChars = 0;
  }

  /** 收尾：补最后一章的 end/字数；一章都没切出来（无规则/无正文）时兜底成「全文」一章 */
  private static finishState(state: TxtParseState, fileEnd: number): void {
    const cur: BookChapter | null = state.cur;
    if (cur !== null) {
      if (fileEnd > cur.end) {
        cur.end = fileEnd;
      }
      cur.wordCount = StringUtils.wordCountFormat(state.curChars);
      if (state.chapterChars.length > 0) {
        state.chapterChars[state.chapterChars.length - 1] = state.curChars;
      }
    }
    if (state.chapters.length > 0 || state.totalChars <= 0) {
      return;
    }
    const chapter: BookChapter = new BookChapter();
    chapter.title = WHOLE_BOOK_TITLE;
    chapter.start = state.contentStart;
    chapter.end = fileEnd;
    chapter.wordCount = StringUtils.wordCountFormat(state.totalChars);
    state.chapters.push(chapter);
    state.chapterChars.push(state.totalChars);
  }

  // ────────────────────────── 结果整形 ──────────────────────────

  /**
   * 去重 / 跳过空白章节 / 编号 / 生成虚拟 url / 超长章节告警。
   *
   * 去重口径：**同名（trim 后完全相同）章节只留第一处**，把后出现那处的正文范围延伸给首章
   * （`base.end = dup.end`），保证一个字都不丢；因为区间可能重叠，同一段正文在目录里可能被
   * 算进两个章节范围，这是「重复标题」这种脏数据下最保守的取舍，宁可多读也不丢。想关掉用
   * options.dedupeSameTitle = false。
   */
/**
 * P0 修复：把超长章按字节偏移拆成多个子章（对齐 legado getSplitLongChapter）。
 *
 * 原来「没有目录规则命中 → 全书一章」时，10MB 单章一次 readChapterContent 会把
 * 10MB 全读成字符串再排版，直接卡死/闪退。拆成 512KB 子章后每章只读一小段。
 *
 * 切点对齐换行边界：在目标偏移附近读 SPLIT_BOUNDARY_WINDOW 字节，
 * 找 >= 目标偏移的第一个换行之后的位置，避免把 UTF-8 多字节字符或一行切成两半。
 */
static async splitLongChapters(
  filePath: string,
  chapters: BookChapter[],
  charset: string,
  bookUrl: string,
  bookName: string,
  warnings: string[]
): Promise<BookChapter[]> {
  const out: BookChapter[] = [];
  const urlSeed: string = bookName.length > 0 ? bookName : bookUrl;
  const utf16: boolean = TxtParser.isUtf16Le(charset) || TxtParser.isUtf16Be(charset);
  for (let i = 0; i < chapters.length; i++) {
    const ch: BookChapter = chapters[i];
    const len: number = ch.end - ch.start;
    if (len <= SPLIT_CHAPTER_MIN_BYTES || ch.isVolume) {
      out.push(ch);
      continue;
    }
    // 预估子章数，按目标大小均匀切
    const count: number = Math.max(2, Math.ceil(len / SPLIT_CHAPTER_TARGET_BYTES));
    let cursor: number = ch.start;
    for (let part: number = 0; part < count; part++) {
      const isLast: boolean = part === count - 1;
      let partEnd: number = isLast ? ch.end : ch.start + Math.floor(len * (part + 1) / count);
      if (!isLast && partEnd < ch.end) {
        // 读切点附近找换行；窗口向前覆盖，取 >= 目标位的第一个行首
        const winStart: number = Math.max(ch.start, partEnd - SPLIT_BOUNDARY_WINDOW / 2);
        const winEnd: number = Math.min(ch.end, partEnd + SPLIT_BOUNDARY_WINDOW);
        const win: Uint8Array = await TxtParser.readByteRange(filePath, winStart, winEnd);
        const breaks: number[] = TxtParser.findLineBreaks(win, charset);
        for (let b = 0; b < breaks.length; b++) {
          const abs: number = winStart + breaks[b];
          if (abs >= partEnd && abs < ch.end) {
            partEnd = abs;
            break;
          }
        }
      }
      if (partEnd <= cursor) {
        partEnd = isLast ? ch.end : cursor + 1;
      }
      const sub: BookChapter = new BookChapter();
      sub.title = ch.title + '（' + (part + 1) + '/' + count + '）';
      sub.start = cursor;
      sub.end = partEnd;
      sub.bookUrl = bookUrl;
      sub.baseUrl = ch.baseUrl;
      sub.tocLevel = ch.tocLevel;
      sub.isVolume = false;
      sub.wordCount = StringUtils.wordCountFormat(Math.floor((partEnd - cursor) / (utf16 ? 2 : 3)));
      sub.url = md5Encode16(urlSeed + out.length + sub.title);
      out.push(sub);
      cursor = partEnd;
      if (cursor >= ch.end) {
        break;
      }
    }
    if (warnings.length < MAX_WARNINGS) {
      warnings.push('章节「' + ch.title + '」超过 ' + SPLIT_CHAPTER_MIN_BYTES / 1024
        + 'KB，已自动拆成 ' + count + ' 段以免阅读卡顿');
    }
  }
  // 重新编号
  for (let i = 0; i < out.length; i++) {
    out[i].index = i;
  }
  return out;
}

  private static fillResult(result: TxtParseResult, state: TxtParseState, options: TxtParseOptions): void {
    const kept: BookChapter[] = [];
    const keptChars: number[] = [];
    const indexByTitle: Map<string, number> = new Map<string, number>();
    const warnings: string[] = [];
    for (let i = 0; i < state.chapters.length; i++) {
      const chapter: BookChapter = state.chapters[i];
      const chars: number = i < state.chapterChars.length ? state.chapterChars[i] : 0;
      const title: string = StringUtils.trim(chapter.title);
      if (title.length === 0) {
        // 标题空白：不是什么章节，正文并入上一章
        if (kept.length > 0) {
          if (chapter.end > kept[kept.length - 1].end) {
            kept[kept.length - 1].end = chapter.end;
          }
          keptChars[kept.length - 1] += chars;
        }
        continue;
      }
      chapter.title = title;
      const dup: number | undefined = options.dedupeSameTitle ? indexByTitle.get(title) : undefined;
      if (dup !== undefined) {
        const base: BookChapter = kept[dup];
        if (chapter.end > base.end) {
          base.end = chapter.end;
        }
        keptChars[dup] += chars;
        continue;
      }
      if (chars <= 0 && !chapter.isVolume) {
        // 空白章节（只有标题行、没有正文）：跳过，区间与字数并给上一章
        if (kept.length > 0) {
          if (chapter.end > kept[kept.length - 1].end) {
            kept[kept.length - 1].end = chapter.end;
          }
          keptChars[kept.length - 1] += chars;
          continue;
        }
      }
      indexByTitle.set(title, kept.length);
      kept.push(chapter);
      keptChars.push(chars);
    }

    // 编号 / 虚拟 url / 层级 / 告警
    const threshold: number = options.longChapterThreshold > 0
      ? options.longChapterThreshold : DEFAULT_LONG_CHAPTER_THRESHOLD;
    const urlSeed: string = options.bookName.length > 0 ? options.bookName : options.bookUrl;
    let tocLevel: number = 0;
    let longCount: number = 0;
    for (let i = 0; i < kept.length; i++) {
      const chapter: BookChapter = kept[i];
      const chars: number = keptChars[i];
      chapter.index = i;
      chapter.bookUrl = options.bookUrl;
      // legado: MD5Utils.md5Encode16(book.originName + index + chapter.title)
      chapter.url = md5Encode16(urlSeed + i + chapter.title);
      chapter.wordCount = StringUtils.wordCountFormat(chars);
      if (chapter.isVolume) {
        tocLevel = 0;
      }
      chapter.tocLevel = tocLevel;
      if (chapter.isVolume) {
        tocLevel = 1;
      }
      if (chars > threshold) {
        longCount++;
        if (warnings.length < MAX_WARNINGS) {
          warnings.push('章节「' + chapter.title + '」有 ' + StringUtils.wordCountFormat(chars)
            + '，超过 ' + StringUtils.wordCountFormat(threshold)
            + '（start=' + chapter.start + ', end=' + chapter.end + '），阅读/排版可能卡顿');
        }
      }
    }
    if (longCount > warnings.length) {
      warnings.push('另有 ' + (longCount - warnings.length) + ' 个超长章节未逐条列出');
    }

    result.chapters = kept;
    result.charCount = state.totalChars;
    result.intro = TxtParser.introOf(state);
    for (let i = 0; i < warnings.length; i++) {
      result.warnings.push(warnings[i]);
    }
  }

  /** 前言正文（截 500 字） */
  private static introOf(state: TxtParseState): string {
    let text: string = StringUtils.trim(state.prefaceText);
    if (text.length > MAX_INTRO_LENGTH) {
      text = text.substring(0, MAX_INTRO_LENGTH);
    }
    return text;
  }

  // ────────────────────────── 内部工具 ──────────────────────────

  /** 补默认值：传进来的选项对象可能是手工拼的（字段缺省/为负） */
  private static normalizeOptions(options: TxtParseOptions): TxtParseOptions {
    const base: TxtParseOptions = TxtParser.defaultOptions();
    if (options === null || options === undefined) {
      return base;
    }
    base.userRules = options.userRules === null || options.userRules === undefined ? [] : options.userRules;
    base.charset = options.charset === null || options.charset === undefined ? '' : options.charset;
    base.bookUrl = options.bookUrl === null || options.bookUrl === undefined ? '' : options.bookUrl;
    base.bookName = options.bookName === null || options.bookName === undefined ? '' : options.bookName;
    base.longChapterThreshold = options.longChapterThreshold > 0
      ? options.longChapterThreshold : DEFAULT_LONG_CHAPTER_THRESHOLD;
    base.chunkSize = options.chunkSize > 0 ? options.chunkSize : DEFAULT_CHUNK_SIZE;
    base.sampleBytes = options.sampleBytes > 0 ? options.sampleBytes : DEFAULT_SAMPLE_BYTES;
    base.dedupeSameTitle = options.dedupeSameTitle;
    base.minTocMatches = options.minTocMatches > 0 ? options.minTocMatches : MIN_TOC_MATCHES;
    base.splitLongChapter = options.splitLongChapter !== false;
    return base;
  }

  /**
   * 编码探测：HTML meta 优先，其次 Codec.detectCharset（BOM → UTF-16 null 模式 → UTF-8 严格校验 → GBK/BIG5）。
   *
   * ⚠️ 探测前必须把样本裁到**最后一个换行**：head 是按字节数硬截的，末尾很可能正好是半个多字节字符，
   * `Codec.isValidUtf8` 会因此判假，接着 GBK 双字节合法率胜出 —— 一本好好的 UTF-8 中文书就被判成 GBK，
   * 全文变乱码（实测 512000 字节处截断的 UTF-8 文件必然踩到）。换行在 UTF-8/GBK/BIG5 里都是单字节 0x0A，
   * 裁到它后面就得到一个「字符对齐」的样本，UTF-16 也不受影响（它有自己的 2 字节换行判断）。
   */
  private static detectCharset(head: Uint8Array, options: TxtParseOptions, warnings: string[]): string {
    if (options.charset.length > 0) {
      return Codec.normalizeCharsetName(options.charset);
    }
    const sample: Uint8Array = TxtParser.trimToLastLineBreak(head);
    const meta: string = FileUtils.metaCharset(sample);
    if (meta.length > 0) {
      return meta;
    }
    const guess = Codec.detectCharset(sample);
    if (guess.confidence < 0.6) {
      warnings.push('编码探测置信度偏低（' + guess.name + ' / ' + guess.reason
        + '），若显示乱码请为本书手动指定编码');
    }
    return guess.name;
  }

  /** 裁到最后一个换行之后（含），用于拿到字符对齐的探测样本；没有换行就原样返回 */
  private static trimToLastLineBreak(bytes: Uint8Array): Uint8Array {
    if (bytes === null || bytes === undefined || bytes.length === 0) {
      return bytes;
    }
    for (let i = bytes.length - 1; i > 0; i--) {
      if (bytes[i] === LF) {
        return bytes.subarray(0, i + 1);
      }
    }
    return bytes;
  }

  /** BOM 字节数（UTF-8 三字节、UTF-16 两字节、无 BOM 为 0） */
  private static bomLength(head: Uint8Array): number {
    if (head === null || head === undefined || head.length === 0) {
      return 0;
    }
    const bom: string = Codec.detectBom(head);
    if (bom === 'UTF-8') {
      return 3;
    }
    if (bom === 'UTF-16LE' || bom === 'UTF-16BE') {
      return 2;
    }
    return 0;
  }

  /** 解码头部用作选规则的样本；截到最后一个完整行，避免半行把规则打分带偏 */
  private static sampleText(bytes: Uint8Array, from: number, charset: string): string {
    if (bytes === null || bytes === undefined || bytes.length === 0 || from >= bytes.length) {
      return '';
    }
    const slice: Uint8Array = from <= 0 ? bytes : bytes.subarray(from);
    let text: string = Codec.decodeBytes(slice, charset);
    if (text.length > 0 && text.charCodeAt(0) === 0xFEFF) {
      text = text.substring(1);
    }
    const lastBreak: number = text.lastIndexOf('\n');
    if (lastBreak > 0) {
      text = text.substring(0, lastBreak);
    }
    // 选规则只关心行首/行尾，CRLF 统一成 LF，避免引擎差异把 `$` 卡在 \r 上
    return text.replace(/\r\n/g, '\n');
  }

  /** 按 serialNumber 升序（稳定：相同序号保持传入顺序） */
  private static sortRules(rules: TxtTocRule[]): TxtTocRule[] {
    if (rules === null || rules === undefined || rules.length <= 1) {
      return rules === null || rules === undefined ? [] : rules;
    }
    const out: TxtTocRule[] = rules.slice(0);
    out.sort((a: TxtTocRule, b: TxtTocRule): number => a.serialNumber - b.serialNumber);
    return out;
  }

  /**
   * 在一组规则里挑「最贴合样本」的那条（TxtTocRuleSelector 的等价实现）：
   * 从序号大的往序号小的遍历，命中数 >= 当前最大值才替换 —— 于是同分时序号小的胜出，
   * 也就是「命中数最多的规则里，序号最小的那条 = 第一命中」。
   */
  private static bestHit(rules: TxtTocRule[], sample: string, minMatches: number): TxtTocRule | null {
    let maxNum: number = minMatches;
    let best: TxtTocRule | null = null;
    for (let i = rules.length - 1; i >= 0; i--) {
      const rule: TxtTocRule = rules[i];
      if (!rule.enable) {
        continue;
      }
      const pattern: RegExp | null = TxtParser.compilePattern(rule.chapterRule);
      if (pattern === null) {
        continue;
      }
      const num: number = TxtParser.countChapterLikeMatches(pattern, sample, MIN_MATCH_GAP);
      if (num >= maxNum && num > 0) {
        maxNum = num;
        best = rule;
      }
    }
    return best;
  }

  /** 行匹配；规则对缩进的容差不够时，再用 trim 后的文本试一次（`^[ 　\t]{0,4}` 之外的情况） */
  private static matchLine(pattern: RegExp, text: string): RegExpExecArray | null {
    const matched: RegExpExecArray | null = pattern.exec(text);
    if (matched !== null) {
      return matched;
    }
    const trimmed: string = StringUtils.trim(text);
    if (trimmed.length === 0 || trimmed.length === text.length) {
      return null;
    }
    return pattern.exec(trimmed);
  }

  /** 带 g 标志的副本（countChapterLikeMatches 要遍历全部匹配） */
  private static withGlobal(pattern: RegExp): RegExp {
    let flags: string = 'g';
    if (pattern.ignoreCase) {
      flags += 'i';
    }
    if (pattern.multiline) {
      flags += 'm';
    }
    return new RegExp(pattern.source, flags);
  }

  /** 每处换行之后的字节下标（UTF-16 的换行是两字节，单独处理） */
  private static findLineBreaks(data: Uint8Array, charset: string): number[] {
    const out: number[] = [];
    const utf16le: boolean = TxtParser.isUtf16Le(charset);
    const utf16be: boolean = TxtParser.isUtf16Be(charset);
    for (let i = 0; i < data.length; i++) {
      if (utf16le) {
        if (i + 1 < data.length && data[i] === LF && data[i + 1] === 0x00) {
          out.push(i + 2);
          i += 1;
        }
      } else if (utf16be) {
        if (i + 1 < data.length && data[i] === 0x00 && data[i + 1] === LF) {
          out.push(i + 2);
          i += 1;
        }
      } else if (data[i] === LF) {
        out.push(i + 1);
      }
    }
    return out;
  }

  /** 最后一个换行之后的字节下标；没有换行返回 -1 */
  private static findLastLineBreakEnd(data: Uint8Array, charset: string): number {
    if (TxtParser.isUtf16Le(charset)) {
      for (let i = data.length - 2; i >= 0; i--) {
        if (data[i] === LF && data[i + 1] === 0x00) {
          return i + 2;
        }
      }
      return -1;
    }
    if (TxtParser.isUtf16Be(charset)) {
      for (let i = data.length - 2; i >= 0; i--) {
        if (data[i] === 0x00 && data[i + 1] === LF) {
          return i + 2;
        }
      }
      return -1;
    }
    for (let i = data.length - 1; i >= 0; i--) {
      if (data[i] === LF) {
        return i + 1;
      }
    }
    return -1;
  }

  private static isUtf16Le(charset: string): boolean {
    return charset !== null && charset !== undefined && charset.toUpperCase() === 'UTF-16LE';
  }

  private static isUtf16Be(charset: string): boolean {
    return charset !== null && charset !== undefined && charset.toUpperCase() === 'UTF-16BE';
  }

  /** 拼接两个字节数组（carry + 新读到的块） */
  private static concatBytes(a: Uint8Array, b: Uint8Array): Uint8Array {
    if (a.length === 0) {
      return b;
    }
    if (b.length === 0) {
      return a;
    }
    const out: Uint8Array = new Uint8Array(a.length + b.length);
    out.set(a, 0);
    out.set(b, a.length);
    return out;
  }

  /** 浅拷贝成独立数组（subarray 是视图，留着会把整块 buffer 钉在内存里） */
  private static copyBytes(view: Uint8Array): Uint8Array {
    if (view.length === 0) {
      return new Uint8Array(0);
    }
    const out: Uint8Array = new Uint8Array(view.length);
    out.set(view, 0);
    return out;
  }

  /** 读任意字节区间（阅读页回读正文用；同样分块，不整段塞进内存） */
  private static async readByteRange(filePath: string, start: number, end: number): Promise<Uint8Array> {
    const total: number = end - start;
    if (total <= 0) {
      return new Uint8Array(0);
    }
    const file: fs.File = await fs.open(filePath, fs.OpenMode.READ_ONLY);
    try {
      const out: Uint8Array = new Uint8Array(total);
      let pos: number = start;
      let offset: number = 0;
      while (pos < end) {
        const want: number = Math.min(DEFAULT_CHUNK_SIZE, end - pos);
        const buffer: ArrayBuffer = new ArrayBuffer(want);
        const readOptions: ReadOptions = { offset: pos, length: want };
        const readLen: number = await fs.read(file.fd, buffer, readOptions);
        if (readLen <= 0) {
          break;
        }
        out.set(new Uint8Array(buffer, 0, readLen), offset);
        offset += readLen;
        pos += readLen;
      }
      return offset === total ? out : out.subarray(0, offset);
    } finally {
      try {
        await fs.close(file);
      } catch (e) {
        // 忽略
      }
    }
  }
}
