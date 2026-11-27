#!/usr/bin/env node
/**
 * 最小 ArkTS 编译检测器 —— 在没有 DevEco / hvigorw 的机器上做真类型检查
 *
 * 用法：
 *   node check.js                 # 检查被检测工程的全部 .ets
 *   node check.js --verbose       # 不截断，每文件全部诊断
 *   node check.js --raw           # 不过滤 ArkUI struct 语义类误报（默认过滤）
 *   node check.js <file...>       # 只检查指定文件
 *
 * 原理：鸿蒙官方 fork 的 TypeScript（ohos-typescript）+ 从 OpenHarmony
 * interface_sdk-js 拉取的真实 @ohos.* / @kit.* 声明，跑完整语义分析。
 *
 * 能力边界（诚实声明）：
 *   ✓ 语法、类型不匹配、成员/方法不存在、参数个数/类型、未定义符号、
 *     模块找不到、接口实现缺失、struct 内非 builder 逻辑
 *   ✗ ArkUI 声明式渲染语义、struct 调用语义、装饰器真实行为、.so 原生层、
 *     $r/$rawfile 资源校验 —— TS 表达不了，已 stub 或过滤
 */
const fs = require('fs');
const path = require('path');
const ts = require('ohos-typescript');

const ROOT = __dirname;
const TYPES = path.join(ROOT, 'types');
const PROJECT = path.resolve(ROOT, '..');
const SRC = path.join(PROJECT, 'entry', 'src', 'main', 'ets');

const argv = process.argv.slice(2);
const VERBOSE = argv.includes('--verbose');
const RAW = argv.includes('--raw');
const explicitFiles = argv.filter((a) => !a.startsWith('--'));

/**
 * ArkUI struct 调用语义造成的**必然**误报：TS 里 class 不可直接调用 / 不能当命名空间，
 * 而 ArkUI 的组件就是 `AppIcon({...})`、`this.getUIContext()` 这么用。
 *
 * 注意：**不能只按错误码过滤**。TS2339（属性不存在）既会命中 struct 的框架方法，
 * 也会命中真正的拼写错误（`this.methodThatDoesntExist()`）——按码全过滤会把真错误
 * 一起丢掉。所以只有「消息里提到的类型确实是本项目某个 struct」时才过滤。
 */
const STRUCT_SEMANTIC_CODES = new Set([2348, 2351]);

/** 收集工程里所有 struct 名字（预处理前的原文） */
function collectStructNames(files) {
  const names = new Set();
  for (const f of files) {
    const src = fs.readFileSync(f, 'utf8');
    const re = /\bstruct\s+([A-Za-z_$][\w$]*)/g;
    let m;
    while ((m = re.exec(src)) !== null) names.add(m[1]);
  }
  return names;
}

/**
 * 已知项：不是项目代码的问题，但也不是本轮能修的（编译器/声明版本差异）。
 * 单独统计并在输出末尾提示，不计入错误数。
 */
function isKnownDiff(diag, tsMod) {
  const msg = tsMod.flattenDiagnosticMessageText(diag.messageText, ' ');
  // ① SDK master 声明里 UIAbility.onDestroy 是 `void | Promise<void>` 的**重载**，
  //    项目按旧版 SDK（单一 `(): void`）写；ArkTS 接受，TS 的重载匹配不接受。
  if (diag.code === 2416 && msg.includes('onDestroy')) return true;
  // ② OpenHarmony 声明的 AsyncCallback<T> 在当前 ohos-typescript 下把回调首参
  //    推成 any（已用 12 行最小复现验证：ws.loadContent('p', (err) => err.code)
  //    同样报 TS7006，与项目代码无关）。因此 `(err) => {}` 必然报隐式 any。
  if (diag.code === 7006 && /Parameter '(err|error)'/.test(msg)) return true;
  return false;
}

/** 该诊断是否属于「struct 语义」类必然误报 */
function isStructSemantic(diag, structNames, tsMod) {
  if (STRUCT_SEMANTIC_CODES.has(diag.code)) return true;
  if (diag.code !== 2339) return false;
  const msg = tsMod.flattenDiagnosticMessageText(diag.messageText, ' ');
  // 形如 `Property 'getUIContext' does not exist on type 'AppIcon'.`
  for (const n of structNames) {
    if (msg.includes(`type '${n}'`) || msg.includes(`type 'typeof ${n}'`)) return true;
  }
  return false;
}

/* ═══════════════ 预处理 ═══════════════
 * 1) `struct X` → `class X`（ArkUI 的 struct 在 AST 上等价 class）
 * 2) build() / @Builder 方法体清空
 *
 * 为何清空而不是转换 `Column() { ... }`：那是 ets-loader 的扩展语法，TS parser
 * 不接受；任何"重排成合法 TS"的尝试都会在嵌套/链式上产出大量假语法错误把真错误
 * 埋掉。builder 体内本就是 ArkUI 声明（已 stub 成 any），无法有效校验，清空不损失
 * 检查能力。方法签名、字段、全部业务逻辑方法仍完整检查。
 */
function preprocess(src) {
  return blankBuilderBodies(src.replace(/\bstruct\s+([A-Za-z_$][\w$]*)/g, 'class $1'));
}

function skipNoise(s, i) {
  const c = s[i];
  if (c === '/' && s[i + 1] === '/') { while (i < s.length && s[i] !== '\n') i++; return i; }
  if (c === '/' && s[i + 1] === '*') { i += 2; while (i < s.length && !(s[i] === '*' && s[i + 1] === '/')) i++; return i + 2; }
  if (c === '"' || c === "'" || c === '`') {
    const q = c; i++;
    while (i < s.length) {
      if (s[i] === '\\') { i += 2; continue; }
      if (s[i] === q) return i + 1;
      i++;
    }
    return i;
  }
  return i;
}

function matchBracket(s, open, o, c) {
  let depth = 0;
  let i = open;
  while (i < s.length) {
    const j = skipNoise(s, i);
    if (j !== i) { i = j; continue; }
    if (s[i] === o) depth++;
    else if (s[i] === c) { depth--; if (depth === 0) return i; }
    i++;
  }
  return -1;
}

function blankBuilderBodies(s) {
  const ranges = [];
  let m;

  // ① `build() { ... }`
  const buildRe = /(?:^|\n)[ \t]*(?:public\s+|private\s+|protected\s+)?(?:async\s+)?build\s*\(\s*\)\s*(?::[^{]*)?\{/g;
  while ((m = buildRe.exec(s)) !== null) {
    const braceAt = s.indexOf('{', m.index + m[0].length - 1);
    if (braceAt < 0) continue;
    const close = matchBracket(s, braceAt, '{', '}');
    if (close > 0) ranges.push([braceAt, close]);
  }

  // ② `@Builder name(...) { ... }`
  const bRe = /@Builder\s+(?:(?:private|public|protected|static)\s+)*([A-Za-z_$][\w$]*)\s*\(/g;
  while ((m = bRe.exec(s)) !== null) {
    const openParen = s.indexOf('(', m.index + m[0].length - 1);
    if (openParen < 0) continue;
    const closeParen = matchBracket(s, openParen, '(', ')');
    if (closeParen < 0) continue;
    let p = closeParen + 1;
    while (p < s.length && /\s/.test(s[p])) p++;
    if (s[p] === ':') { while (p < s.length && s[p] !== '{') p++; }
    if (s[p] !== '{') continue;
    const close = matchBracket(s, p, '{', '}');
    if (close > 0) ranges.push([p, close]);
  }

  ranges.sort((a, b) => b[0] - a[0]);
  let out = s;
  for (const [open, close] of ranges) out = out.slice(0, open) + '{}' + out.slice(close + 1);
  return out;
}

/* ═══════════════ stub 声明 ═══════════════ */
function ensureStubs() {
  const stubDir = path.join(TYPES, 'stub');
  fs.mkdirSync(stubDir, { recursive: true });

  const decorators = [
    'Component', 'Entry', 'State', 'Prop', 'Link', 'Observed', 'ObjectLink', 'Watch',
    'Builder', 'BuilderParam', 'Styles', 'Extend', 'Provide', 'Consume', 'Require',
    'Track', 'Reusable', 'Local', 'Param', 'Once', 'Event', 'Monitor', 'Computed',
    'Type', 'Concurrent', 'Sendable', 'AnimatableExtend', 'CustomDialog', 'Preview',
    'StorageProp', 'StorageLink', 'StateStyles', 'LocalBuilder', 'MotionPath',
    'ReusableV2', 'ComponentV2', 'Provider', 'Consumer', 'Require',
  ].map((n) => `declare const ${n}: any;`).join('\n');

  const globals = `
// ── ArkUI / Ability 全局（项目直接使用，不经 import）──
declare function px2vp(v: number): number;
declare function vp2px(v: number): number;
declare function fp2px(v: number): number;
declare function px2fp(v: number): number;
declare function px2lpx(v: number): number;
declare function lpx2px(v: number): number;
interface GlobalStateContainer {
  // 真实 SDK 声明为 T | undefined；ArkTS 编译器允许把它直接当 T 用，
  // 为减少假阳性这里按 T 声明（若要检查空值风险，改回 T | undefined）
  get<T>(key: string): T;
  get<T>(key: string, def: T): T;
  set<T>(key: string, val: T): boolean;
  setOrCreate<T>(key: string, val: T): void;
  has(key: string): boolean;
  delete(key: string): boolean;
  keys(): string[];
  clear(): boolean;
  link<T>(key: string, def?: T): any;
  prop<T>(key: string, def?: T): any;
  setAndLink<T>(key: string, val: T): any;
  setAndProp<T>(key: string, val: T): any;
}
declare const AppStorage: GlobalStateContainer;
declare const LocalStorage: GlobalStateContainer;
declare const PersistentStorage: GlobalStateContainer;
declare const Environment: any;
declare const UserStorage: GlobalStateContainer;
// BusinessError 由真实 @ohos.base 提供（此处不可重复声明，会干扰 AsyncCallback 推断）
declare const emitter: any;
declare const promptAction: any;
declare const animateTo: any;
declare const curve: any;
declare const globalThis: any;
declare const window: any;
declare const getContext: any;
declare function $r(a: any, b?: any, c?: any): any;
declare function $rawfile(a: string): any;
type ResourceStr = string | any;
// OpenHarmony 的 .d.ts 使用 ArkTS 专有标量类型 int/double 等，TS 内建没有
// （缺了它们，声明文件内部会报 4000+ 个 Cannot find name 'int'，
//   连锁让第三方类型退化成 any，项目侧推断随之失效）
type int = number;
type double = number;
type float = number;
type long = number;
type short = number;
type byte = number;
type char = string;
type uint = number;
// console 由 TS lib 与 OpenHarmony 声明提供，此处不可重复声明
declare const setTimeout: (fn: () => void, ms?: number, ...a: any[]) => number;
declare const clearTimeout: (id?: number) => void;
declare const setInterval: (fn: () => void, ms?: number, ...a: any[]) => number;
declare const clearInterval: (id?: number) => void;
declare class XComponentController {
  constructor();
  getXComponentSurfaceId(): string;
  setXComponentSurfaceSize(o: any): void;
  onSurfaceCreated(surfaceId: string, xcomponentId?: string): void;
  onSurfaceChanged(surfaceId: string, rect?: any): void;
  onSurfaceDestroyed(surfaceId: string): void;
}
declare class XComponent { }
interface UIContext { animateTo(o: any): void; getPromptAction(): any; showAlertDialog(o: any): void; }
`;
  fs.writeFileSync(path.join(stubDir, 'arkui.d.ts'), decorators + '\n' + globals);

  // 原生 .so 模块（NAPI）
  fs.writeFileSync(path.join(stubDir, 'native.d.ts'),
    'declare const nativeMod: any;\nexport default nativeMod;\n');
  // GitHub 限流未拉到的 @arkts.* 边缘模块兜底
  fs.writeFileSync(path.join(stubDir, 'arkts.d.ts'),
    ['collections', 'lang', 'utils', 'math', 'math.Decimal']
      .map((n) => `declare module '@arkts.${n}' { const m: any; export = m; }`).join('\n'));
}

/* ═══════════════ 主流程 ═══════════════ */
function collectFiles() {
  const out = [];
  const walk = (d) => {
    for (const ent of fs.readdirSync(d, { withFileTypes: true })) {
      const p = path.join(d, ent.name);
      if (ent.isDirectory()) walk(p);
      else if (ent.name.endsWith('.ets')) out.push(p);
    }
  };
  walk(SRC);
  return out;
}

function main() {
  ensureStubs();

  const targets = explicitFiles.length > 0
    ? explicitFiles.map((f) => path.resolve(f))
    : collectFiles();

  const options = {
    target: ts.ScriptTarget.ES2021,
    module: ts.ModuleKind.ESNext,
    moduleResolution: ts.ModuleResolutionKind.NodeJs,
    strict: true,
    strictPropertyInitialization: false,  // @State/@Prop 由 ArkUI 框架初始化
    useUnknownInCatchVariables: false,    // ArkTS 默认不启用（TS4.4+ 才默认开）
    noEmit: true,
    skipLibCheck: true,
    experimentalDecorators: true,
    esModuleInterop: true,
    forceConsistentCasingInFileNames: true,
    baseUrl: ROOT,
    paths: {
      '@kit.*': ['types/kits/@kit.*'],
      '@ohos.*': ['types/api/@ohos.*'],
      '@arkts.*': ['types/api/@arkts.*'],
      '@ohos/webrtc': ['types/third/webrtc/index.d.ts'],
      '*.so': ['types/stub/native.d.ts'],
    },
    types: [],
  };

  const preprocessed = new Map();
  for (const f of targets) preprocessed.set(f, preprocess(fs.readFileSync(f, 'utf8')));

  const host = ts.createCompilerHost(options, true);
  const origGet = host.getSourceFile.bind(host);
  host.getSourceFile = (fn, lv, oe, sc) =>
    preprocessed.has(fn)
      ? ts.createSourceFile(fn, preprocessed.get(fn), lv, true, ts.ScriptKind.TS)
      : origGet(fn, lv, oe, sc);
  const origRead = host.readFile.bind(host);
  host.readFile = (fn) => (preprocessed.has(fn) ? preprocessed.get(fn) : origRead(fn));

  const program = ts.createProgram(
    // stub .d.ts 必须进 rootFiles 才会生效（declare module / 全局声明）
    [...targets, ...fs.readdirSync(path.join(TYPES, 'stub'))
      .filter((f) => f.endsWith('.d.ts'))
      .map((f) => path.join(TYPES, 'stub', f))],
    options, host);
  let diags = [
    ...program.getSyntacticDiagnostics(),
    ...program.getSemanticDiagnostics(),
  ].filter((d) => d.file && !d.file.fileName.includes(`${path.sep}types${path.sep}`));

  const filtered = [];
  const knownDiff = [];
  if (!RAW) {
    const structNames = collectStructNames(targets);
    diags = diags.filter((d) => {
      if (isStructSemantic(d, structNames, ts)) { filtered.push(d); return false; }
      if (isKnownDiff(d, ts)) { knownDiff.push(d); return false; }
      return true;
    });
  }

  const byFile = new Map();
  for (const d of diags) {
    const f = d.file.fileName.replace(SRC + path.sep, '');
    if (!byFile.has(f)) byFile.set(f, []);
    byFile.get(f).push(d);
  }

  const errCount = diags.filter((d) => d.category === ts.DiagnosticCategory.Error).length;
  const kd = path.join(TYPES, 'kits');
  const ad = path.join(TYPES, 'api');
  const validKits = fs.existsSync(kd) ? fs.readdirSync(kd).length : 0;
  const validApi = fs.existsSync(ad) ? fs.readdirSync(ad).length : 0;

  console.log(`═══ ArkTS 编译检测 ═══`);
  console.log(`引擎 ohos-typescript ${ts.version} | 真实声明 ${validKits} kits + ${validApi} api | 文件 ${targets.length}\n`);

  if (byFile.size === 0) {
    console.log('✓ 未发现错误');
  } else {
    for (const [file, ds] of [...byFile.entries()].sort((a, b) => b[1].length - a[1].length)) {
      console.log(`── ${file}  (${ds.length}) ──`);
      for (const d of ds.slice(0, VERBOSE ? 9999 : 15)) {
        const { line, character } = d.file.getLineAndCharacterOfPosition(d.start);
        const sev = d.category === ts.DiagnosticCategory.Error ? '✗' : '⚠';
        console.log(`  ${sev} ${line + 1}:${character + 1} [TS${d.code}] ${ts.flattenDiagnosticMessageText(d.messageText, ' ')}`);
      }
      if (!VERBOSE && ds.length > 15) console.log(`  … 另有 ${ds.length - 15} 条（--verbose）`);
      console.log();
    }
  }

  if (filtered.length > 0) {
    console.log(`（默认过滤 ${filtered.length} 条 ArkUI struct 语义类必然误报，--raw 可看）`);
  }
  if (knownDiff.length > 0) {
    console.log(`（另有 ${knownDiff.length} 条已知项：SDK 声明/编译器版本差异导致，非项目代码问题；--raw 可看）`);
  }
  console.log(`═════ ${errCount} 个错误 / ${diags.length} 条诊断 / ${byFile.size} 个文件 ═════`);
  return errCount > 0 ? 1 : 0;
}

process.exit(main());
