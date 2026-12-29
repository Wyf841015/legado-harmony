#!/usr/bin/env node
/**
 * HarmonyOS 7 UI 规范机器审计（可回归）。
 *
 * 用途：把官方设计规范里**能机器判定**的条目变成断言，避免"看着像合规"。
 * 规范来源（developer.huawei.com doccenter-ux-design，2026-11 抓取）：
 *   视觉风格 / 色彩 / 文本排版 / 圆角参数 / 间隔参数 / 沉浸光感
 *   布局基础 / 响应式应用架构 / 动效属性 / 转场动效 / 手势动效
 *   标题栏 / 底部页签 / 列表 / 按钮 / 半模态面板 / 弹出框 / 工具栏 / 菜单 / 即时反馈
 *
 * 用法：
 *   node scripts/ui_spec_audit.js            # 人类可读报告
 *   node scripts/ui_spec_audit.js --json     # 机器可读（CI 用）
 *   node scripts/ui_spec_audit.js --fail-on-p0   # 有 P0 违规时退出码 1
 *
 * 判据分三档：
 *   P0 官方硬指标（触控 44vp、圆角档位、字号阶梯、token 对齐、硬编码色值）
 *   P1 规范推荐（间距网格、材质接线、无障碍描述、动效时长档位）
 *   P2 优化项（LazyForEach、stateStyles、响应式断点）
 */
'use strict';

const fs = require('fs');
const path = require('path');

const ROOT = path.resolve(__dirname, '..');
const ETS = path.join(ROOT, 'entry/src/main/ets');
const RES = path.join(ROOT, 'entry/src/main/resources');

/* ─────────────── 官方规范数值（改这里 = 改判据）─────────────── */

// 文本排版阶梯（phone）：Display 56/48/38、Title 30/24/20、Subtitle 18/16/14、Body 16/14/12、Caption 12/10
const FONT_STEPS = [10, 12, 14, 16, 18, 20, 24, 30, 38, 48, 56];
// 圆角档位：4/8/16/20/32 + 0(直角) + 999(胶囊)
const RADIUS_STEPS = [0, 4, 8, 16, 20, 32, 999];
// 间隔合法值：官方 Padding token 全量（padding_level* 序列：0/2/4/6/8/10/12/14/16/18/20/22/24/26/32/34/…）
// 注意别只写 8 的倍数——官方 token 里 10/12/14/18/22/26 都是合法的，写成"必须 8 倍数"会误报一片
const GRID_STEPS = [
  0, 2, 4, 6, 8, 10, 12, 14, 16, 18, 20, 22, 24, 26, 28, 30, 32, 34, 36, 38, 40, 42, 44, 46,
  48, 50, 52, 54, 56, 58, 60, 62, 64, 66, 68, 70, 72, 80, 88, 96, 100, 120, 160,
];
// 交互热区下限（无障碍基线）
const TOUCH_MIN = 44;
// 动效五档时长
const DURATION_STEPS = [100, 150, 200, 250, 300, 350, 400, 500];

/* ─────────────── 采集 ─────────────── */

function walk(dir, out = []) {
  for (const name of fs.readdirSync(dir)) {
    const p = path.join(dir, name);
    const st = fs.statSync(p);
    if (st.isDirectory()) walk(p, out);
    else if (name.endsWith('.ets') || name.endsWith('.ts')) out.push(p);
  }
  return out;
}

/**
 * 逐字符扫描，跳过字符串/模板/注释 —— 统计括号和正则时不能把字面量算进去。
 *
 * **必须保留换行**：报告里要给出真实文件行号，供人工定位。早期版本把整段字符串
 * 压成 `""` 导致行号漂移，报出来的行号和源码对不上，等于定位不了。
 */
function stripCode(text) {
  let out = '';
  let i = 0;
  const n = text.length;
  const newlinesOf = (from, to) => {
    let k = 0;
    for (let j = from; j < to && j < n; j++) if (text[j] === '\n') k++;
    return '\n'.repeat(k);
  };
  while (i < n) {
    const c = text[i];
    const next = text[i + 1];
    if (c === '/' && next === '/') {
      const start = i;
      while (i < n && text[i] !== '\n') i++;
      out += newlinesOf(start, i);
      continue;
    }
    if (c === '/' && next === '*') {
      const start = i;
      i += 2;
      while (i < n && !(text[i] === '*' && text[i + 1] === '/')) i++;
      i += 2;
      out += newlinesOf(start, Math.min(i, n));
      continue;
    }
    if (c === "'" || c === '"' || c === '`') {
      const quote = c;
      const start = i;
      i++;
      while (i < n) {
        if (text[i] === '\\') { i += 2; continue; }
        if (text[i] === quote) { i++; break; }
        i++;
      }
      out += '""' + newlinesOf(start, Math.min(i, n));
      continue;
    }
    out += c;
    i++;
  }
  return out;
}

/** 提取所有 .method(number) 的数值 */
function collectNumbers(text, method) {
  const re = new RegExp('\\.' + method + '\\(\\s*(-?[0-9]+(?:\\.[0-9]+)?)\\s*\\)', 'g');
  const out = [];
  let m;
  while ((m = re.exec(text)) !== null) out.push(Number(m[1]));
  return out;
}

const files = walk(ETS);
// Windows 上 path.join 产生反斜杠，路径分类必须先归一化为 '/' 再判断
const normPath = (p) => p.split(path.sep).join('/');
const pageFiles = files.filter((f) => normPath(f).includes('/pages/'));
const uiFiles = files.filter((f) => normPath(f).includes('/ui/'));
const themeFiles = files.filter((f) => normPath(f).includes('/theme/'));
const componentFiles = pageFiles.concat(uiFiles);

const issues = [];
function add(level, rule, file, detail, hint) {
  issues.push({
    level,
    rule,
    file: path.relative(ROOT, file),
    detail,
    hint,
  });
}

/* ─────────────── 1. 硬编码色值（P0）─────────────── */

const HEX_RE = /#[0-9A-Fa-f]{3,8}\b/g;
for (const f of componentFiles) {
  const code = stripCode(fs.readFileSync(f, 'utf8'));
  const hits = code.match(HEX_RE) || [];
  if (hits.length > 0) {
    add('P0', 'no-hardcoded-hex', f, `${hits.length} 处字符串色值: ${[...new Set(hits)].slice(0, 5).join(' ')}`,
      '颜色走 $r(\'app.color.*\') 或 theme token');
  }
}

// 0x 颜色字面量：允许在 theme/ 与阅读器主题系统（合法 number 用法），组件层禁止
const HEXNUM_RE = /0x[0-9A-Fa-f]{8}\b/g;
/**
 * 豁免清单（调色板数据 ≠ 组件样式硬编码）。
 * 这几个文件里的 ARGB 是**用户可选的配色预设**（主题/高亮/气泡样式），
 * 属于内容数据，本来就应该有形如十六进制的取值；把它们塞进 token 反而没法枚举。
 * 规范禁止的是「组件样式里写死颜色」，不是「调色板表里不能有颜色值」。
 */
const PALETTE_FILES = [
  'MarkingSheet.ets',               // 划线颜色预设色板（用户可选 8 色）
  'CustomThemePage.ets',            // 自定义主题预设色板
  'HighlightGroupRulePage.ets',     // 高亮分组预设色板
  'CastCapsuleStylePage.ets',       // 朗读气泡样式预览
  'ReaderPage.ets',                 // 阅读器主题（阴影/透明/高亮），走 ColorScheme 语义
  'ReadAloudPage.ets',              // 朗读遮罩透明色
];
const exemptColors = [];
for (const f of componentFiles) {
  const code = stripCode(fs.readFileSync(f, 'utf8'));
  const hits = code.match(HEXNUM_RE) || [];
  if (hits.length === 0) continue;
  const base = path.basename(f);
  if (PALETTE_FILES.includes(base)) {
    exemptColors.push(`${base}(${hits.length})`);
    continue;
  }
  add('P1', 'no-hardcoded-argb', f, `${hits.length} 处 0xARGB: ${[...new Set(hits)].slice(0, 4).join(' ')}`,
    '改用 token；确属调色板数据的写进 PALETTE_FILES 豁免清单并注明理由');
}

/* ─────────────── 2. 字号阶梯（P0）─────────────── */

const fontSizes = new Map();
for (const f of componentFiles) {
  const code = stripCode(fs.readFileSync(f, 'utf8'));
  for (const n of collectNumbers(code, 'fontSize')) {
    fontSizes.set(n, (fontSizes.get(n) || 0) + 1);
  }
}
const badFonts = [...fontSizes.keys()].filter((n) => !FONT_STEPS.includes(n));
if (badFonts.length > 0) {
  add('P0', 'font-ladder', ETS, `非阶梯字号: ${badFonts.sort((a, b) => a - b).join(', ')}`,
    `只允许 ${FONT_STEPS.join('/')}`);
}
if (fontSizes.size > 8) {
  add('P1', 'font-too-many-steps', ETS, `字号取值 ${fontSizes.size} 档（规范 ≤8 级）`,
    '收敛到最接近的档位');
}

/* ─────────────── 3. 圆角档位（P0）─────────────── */

const radii = new Map();
for (const f of componentFiles) {
  const code = stripCode(fs.readFileSync(f, 'utf8'));
  for (const n of collectNumbers(code, 'borderRadius')) {
    radii.set(n, (radii.get(n) || 0) + 1);
  }
}
const badRadii = [...radii.keys()].filter((n) => !RADIUS_STEPS.includes(n));
if (badRadii.length > 0) {
  add('P0', 'radius-ladder', ETS, `非规范圆角: ${badRadii.sort((a, b) => a - b).join(', ')}`,
    `只允许 ${RADIUS_STEPS.join('/')}（层级正相关：角标4 图片8 卡片16 按钮20 弹层32）`);
}

/* ─────────────── 4. 间距网格（P1）─────────────── */

const badSpacing = new Map();
for (const f of componentFiles) {
  const code = stripCode(fs.readFileSync(f, 'utf8'));
  // padding(N) / padding({all:N}) / margin(N) / margin({top:N...}) / space: N
  const pats = [
    /\.padding\(\s*([0-9]+)\s*\)/g,
    /\.margin\(\s*([0-9]+)\s*\)/g,
    /\.(?:padding|margin)\(\{[^}]*?\b(?:top|bottom|left|right|all)\s*:\s*([0-9]+)/g,
    /\bspace\s*:\s*([0-9]+)\b/g,
  ];
  const vals = [];
  for (const re of pats) {
    let m;
    while ((m = re.exec(code)) !== null) vals.push(Number(m[1]));
  }
  const bad = vals.filter((n) => !GRID_STEPS.includes(n));
  if (bad.length > 0) {
    badSpacing.set(f, bad);
    add('P1', 'spacing-grid', f, `${bad.length} 处非网格间距: ${[...new Set(bad)].sort((a, b) => a - b).slice(0, 6).join(', ')}`,
      '间距取 4/8 网格倍数（卡片间 12、明显边界 16、无边界 8）');
  }
}

/* ─────────────── 5. 触控热区（P0）─────────────── */
/* 启发式：同一链上既有 .onClick 又写死了 height(<44) 的，视为热区不足 */

let smallTargets = 0;
// 组件开标签：用于判断「.height 是否属于 onClick 所在的那条链」
const COMP_OPEN_RE = /^\s{0,40}(Text|Button|Row|Column|Stack|Flex|Image|Checkbox|Toggle|Slider|Counter|Search|List|ListItem|HIcon|Badge|Circle|Divider|Progress|LoadingProgress|Grid|Tabs|TabContent|Swiper|Radio|Rating|Blank|Scroll|SymbolGlyph|TextInput|TextArea|QRCode)\s*[({]/;
for (const f of componentFiles) {
  const src = fs.readFileSync(f, 'utf8');
  const code = stripCode(src);
  const lines = code.split('\n');
  for (let i = 0; i < lines.length; i++) {
    if (!lines[i].includes('.onClick')) continue;
    // 向上沿**同一条链式调用**找组件开标签：只跨连续的 .method(...) 行，
    // 一旦碰到组件闭合 `}` 就停止（说明 onClick 属于更外层容器，
    // 内层装饰元素/加载圈的 height 不能算在它头上）。
    let openAt = -1;
    for (let j = i - 1; j >= Math.max(0, i - 40); j--) {
      const t = lines[j].trim();
      if (t.length === 0 || t.startsWith('//') || t.startsWith('*')) continue;
      if (COMP_OPEN_RE.test(lines[j])) {
        openAt = j;
        break;
      }
      if (/^\}|\bif\s*\(|\belse\b/.test(t)) break;
    }
    if (openAt < 0) continue;
    for (let j = openAt; j <= i; j++) {
      const m = lines[j].match(/\.height\(\s*([0-9]+)\s*\)/);
      if (m === null) continue;
      const h = Number(m[1]);
      // 只有「自身写死小高度」才算热区不足；h<16 的多为分隔线/指示条，跳过
      if (h >= 16 && h < TOUCH_MIN) {
        // 已经用 responseRegion 把热区扩到 ≥44 的，算达标（规范推荐做法：
        // 视觉尺寸不变、热区放大，不要逼着把 28vp 的 chip 做成 44vp 的胖按钮）
        let expanded = false;
        for (let k = j; k <= Math.min(lines.length - 1, i + 12); k++) {
          const rr = lines[k].match(new RegExp('responseRegion\\(.*height\\s*:\\s*(?:HMOS_TOUCH_TARGET_MIN|([0-9]+))'));
          if (rr !== null) {
            const v = rr[1] === undefined ? 999 : Number(rr[1]);
            if (v >= TOUCH_MIN) expanded = true;
            break;
          }
        }
        if (!expanded) {
          smallTargets++;
          add('P0', 'touch-target', f, `可点击元素高度 ${h}vp < ${TOUCH_MIN}vp（第 ${j + 1} 行）`,
            '保持视觉不变，加 responseRegion 竖向扩到 44vp');
        }
      }
      break;
    }
  }
}

/* ─────────────── 6. 无障碍描述（P1）─────────────── */
/* 纯图标按钮：Button 里只有 HIcon/Image/SymbolGlyph 的，应有 accessibilityDescription */

let iconButtons = 0;
let iconButtonsDescribed = 0;
for (const f of componentFiles) {
  // 这里刻意用**原始源码**而不是 stripCode：判断"体内有没有真实文字"必须看字符串内容，
  // 被剥成 `""` 之后就全看成了空文本，会把带文字的按钮误判成纯图标按钮。
  const src = fs.readFileSync(f, 'utf8');
  const btnRe = /Button\s*\(\s*(?:\{[^}]*\})?\s*\)\s*\{/g;
  let m;
  while ((m = btnRe.exec(src)) !== null) {
    // 取该 Button 体（到下一个 Button 之前，最多 700 字符）
    const seg = src.slice(m.index, m.index + 700);
    if (!/HIcon\(|Image\(|SymbolGlyph\(/.test(seg)) continue;
    const hasText = /Text\(\s*['"][^'"]*[\u4e00-\u9fa5A-Za-z0-9]/.test(seg);
    if (hasText) continue;
    iconButtons++;
    if (/accessibilityDescription|accessibilityText/.test(seg)) {
      iconButtonsDescribed++;
    } else {
      const line = src.slice(0, m.index).split('\n').length;
      add('P1', 'a11y-description', f, `纯图标按钮缺无障碍描述（第 ${line} 行）`,
        "accessibilityDescription('动作说明')");
    }
  }
}


/* ─────────────── 7. 动效时长档位（P1）─────────────── */

const badDur = new Map();
for (const f of componentFiles) {
  const code = stripCode(fs.readFileSync(f, 'utf8'));
  const vals = collectNumbers(code, 'duration')
    .concat(collectNumbers(code, 'animationDuration'));
  const bad = vals.filter((n) => !DURATION_STEPS.includes(n));
  if (bad.length > 0) {
    badDur.set(f, bad);
    add('P1', 'duration-steps', f, `非档位时长: ${[...new Set(bad)].join(', ')}ms`,
      `规范五档 100/150/200/300/350（另 250/400/500 可用于长列表/加载）`);
  }
}

/* ─────────────── 8. 材质接线（P1）─────────────── */

const allCode = componentFiles.map((f) => ({ f, code: stripCode(fs.readFileSync(f, 'utf8')) }));
// 只统计**自绘**顶栏。用系统 Navigation 的页面不要求手动 systemMaterial ——
// Navigation 的系统标题栏自带模糊/材质（HDS 默认行为），再叠一层 systemMaterial 反而多余。
// 这 6 个页面（Bookshelf/Reader/Settings/BookSource/TtsEngine/ReadAloud）都已是 Navigation，
// 早先判据把它们全报成"未接材质"，是误报。
const withTopBar = allCode.filter((x) => /HMOS_TITLE_BAR_HEIGHT|\btopBar\(/.test(x.code));
// 自绘顶栏接的是 blurStyleFor(scene, MaterialPrefs.current())（组件级毛玻璃），
// 系统容器接的是 systemMaterial/materialFor —— 两种都是「材质已接线」，一并认可
const withMaterial = allCode.filter((x) => /systemMaterial|materialFor\(|blurStyleFor\(/.test(x.code));
/**
 * 自绘顶栏（`.hideTitleBar(true)`）豁免这条规则。
 *
 * 沉浸光感材质只对系统容器生效：Navigation / NavDestination 的标题栏、
 * barPosition=End 的 Tabs 页签栏、弹窗类接口。页面自己画的 Row 不在作用域里，
 * 调用 `.systemMaterial()` 会打 `Material inactive: out of scope` 并被静默忽略。
 *
 * 这类页面（如朗读页的沉浸式播放器）是刻意去掉标题栏的，不能要求它接材质。
 */
const isSelfDrawnTopBar = (code) => /hideTitleBar\(true\)/.test(code);
const matMissing = withTopBar
  .filter((x) => !isSelfDrawnTopBar(x.code))
  .map((x) => path.relative(ROOT, x.f))
  .filter((rel) => !withMaterial.some((y) => path.relative(ROOT, y.f) === rel));
for (const rel of matMissing) {
  add('P1', 'material-wiring', path.join(ROOT, rel),
    '顶栏没接沉浸光感材质',
    'HarmonyOS 7：顶栏 ULTRA_THIN / 底栏 THIN / 弹出 THICK / 半模态 ULTRA_THICK；'
    + '同时保留 backgroundColor 作降级（材质生效时底色被忽略）');
}

/* ─────────────── 9. 长列表 LazyForEach（P2）─────────────── */

/**
 * 只对**已知会长**的列表页要求 LazyForEach。
 *
 * 早先用「ForEach ≥3 且 LazyForEach 0」当判据，结果 15 个页面常年报红，
 * 而其中多数渲染的是 tab 条、分组标签、十来个音色选项 —— 几十条根本不需要虚拟化，
 * 硬改反而是给维护加成本。判据改成显式清单：这里列的都是数据量会随用户增长的表。
 */
const LONG_LIST_PAGES = [
  'BookshelfPage.ets',        // 书架：上千本
  'BookSourcePage.ets',       // 书源：上千个
  'TocPage.ets',              // 目录：几千章
  'SearchPage.ets',           // 搜索结果 + 历史
  'ExploreBooksPage.ets',     // 发现页翻页结果
  'ReadRecordPage.ets',       // 阅读记录：每本读过的书一条
  'RssSourceManagePage.ets',  // 订阅源：可导入上千
];
for (const f of componentFiles) {
  const base = path.basename(f);
  if (!LONG_LIST_PAGES.includes(base)) continue;
  const code = stripCode(fs.readFileSync(f, 'utf8'));
  if (!/\bLazyForEach\s*\(/.test(code)) {
    const forEach = (code.match(/\bForEach\s*\(/g) || []).length;
    add('P2', 'lazy-list', f, `长列表页仍在用 ForEach（${forEach} 处）、无 LazyForEach`,
      '这些页的数据量随用户增长，必须 LazyForEach（一次性建节点会卡）');
  }
}

/* ─────────────── 9b. LazyForEach 不能被 Scroll 包住（P1）─────────────── */
/*
 * LazyForEach 只在**可滚动容器自身**（List/Grid/Swiper/WaterFlow）里才按需创建节点；
 * 一旦被外层 Scroll 包住，框架会把所有项一次性建出来 —— 等于退回 ForEach，
 * 但代码上还写着 LazyForEach，看起来像是优化过，排查时最容易被骗过去。
 */
for (const f of componentFiles) {
  const src = fs.readFileSync(f, 'utf8');
  if (src.indexOf('LazyForEach') < 0) continue;
  const lines = src.split('\n');
  for (let i = 0; i < lines.length; i++) {
    if (lines[i].indexOf('LazyForEach') < 0) continue;
    const trimmed = lines[i].trim();
    if (trimmed.startsWith('*') || trimmed.startsWith('//')) continue;
    const ind = lines[i].length - lines[i].trimStart().length;
    for (let j = i - 1; j >= 0; j--) {
      const l2 = lines[j];
      if (l2.trim().length === 0) continue;
      const ind2 = l2.length - l2.trimStart().length;
      if (ind2 >= ind) continue;
      if (/^\s*(Scroll|Column|Row)\s*\(/.test(l2)) {
        if (/\bScroll\s*\(/.test(l2)) {
          add('P1', 'lazy-in-scroll', f,
            `LazyForEach 被外层 Scroll 包住（Scroll 在第 ${j + 1} 行，LazyForEach 在第 ${i + 1} 行）`,
            '去掉外层 Scroll，让 List 自己滚动；否则 LazyForEach 失效、全部项一次性创建');
        }
        break;
      }
    }
  }
}

/* ─────────────── 10. 状态反馈（P1）─────────────── */

// 按压反馈看**按钮**覆盖率。549 个 onClick 里大多是列表行/整块区域的点击，
// 给它们加按压态反而会和滚动手势打架，规范也不要求；真正需要反馈的是按钮。
// 统一组件层（AppButton / AppChip / HIconButton / HTextAction）在内部分别实现
// stateStyles pressed/disabled，调用点按组件覆盖计入；组件自身实现文件不重复统计。
const FEEDBACK_COMPONENT_FILES = new Set([
  'ui/AppButton.ets', 'ui/AppChip.ets', 'ui/AppTopBar.ets', 'ui/AppDialog.ets',
  'ui/LoadingView.ets', 'ui/SearchBar.ets', 'ui/AloudFloatBar.ets', 'ui/AudioFloatBar.ets'
]);
let buttonTotal = 0;
let buttonWithFeedback = 0;
for (const f of componentFiles) {
  const src = fs.readFileSync(f, 'utf8');
  const isComponentImpl = FEEDBACK_COMPONENT_FILES.has(normPath(f).split('/ui/')[1]);
  for (const m of src.match(/\bButton\s*\([^]*?(?=\n\s*\n|$)/g) || []) {
    if (!/\.onClick\s*\(/.test(m)) continue;
    buttonTotal++;
    if (/\.stateStyles\s*\(/.test(m)) buttonWithFeedback++;
  }
  // 统一按钮组件调用点：反馈由组件层统一提供
  const unified = (src.match(/\b(?:AppButton|AppChip|HIconButton|HTextAction)\s*\(\{/g) || []).length;
  buttonTotal += unified;
  buttonWithFeedback += isComponentImpl ? 0 : unified;
}
if (buttonTotal > 0 && buttonWithFeedback < buttonTotal) {
  add('P1', 'pressed-feedback', ETS,
    `可点按钮 ${buttonTotal} 个，其中 ${buttonWithFeedback} 个有 pressed/disabled 反馈`,
    '裸 Button 加 stateStyles({pressed:{opacity:0.6},disabled:{opacity:0.4}})，或改用 AppButton / AppChip / HIconButton / HTextAction');
}

/* ─────────────── 11. Token 对齐（P0）─────────────── */

function loadColorKeys(file) {
  if (!fs.existsSync(file)) return null;
  const json = JSON.parse(fs.readFileSync(file, 'utf8'));
  return new Set((json.color || []).map((c) => c.name));
}
const baseKeys = loadColorKeys(path.join(RES, 'base/element/color.json'));
const darkKeys = loadColorKeys(path.join(RES, 'dark/element/color.json'));
if (baseKeys !== null && darkKeys !== null) {
  const onlyBase = [...baseKeys].filter((k) => !darkKeys.has(k));
  const onlyDark = [...darkKeys].filter((k) => !baseKeys.has(k));
  if (onlyBase.length > 0 || onlyDark.length > 0) {
    add('P0', 'token-parity', path.join(RES, 'element/color.json'),
      `base 独有 ${onlyBase.length} 个 ${onlyBase.slice(0, 5).join(',')}；dark 独有 ${onlyDark.length} 个 ${onlyDark.slice(0, 5).join(',')}`,
      'base 与 dark 必须同名 key 两套');
  }
}
// 引用的 key 必须都有定义
const refRe = /app\.color\.([A-Za-z0-9_]+)/g;
const refs = new Set();
for (const f of componentFiles) {
  const src = fs.readFileSync(f, 'utf8');
  let m;
  while ((m = refRe.exec(src)) !== null) refs.add(m[1]);
}
if (baseKeys !== null) {
  const missing = [...refs].filter((k) => !baseKeys.has(k));
  if (missing.length > 0) {
    add('P0', 'token-undefined', path.join(RES, 'element/color.json'),
      `${missing.length} 个被引用但未定义的 color key: ${missing.slice(0, 8).join(', ')}`,
      '未定义引用运行时会取不到色值（暗雷）');
  }
}

/* ─────────────── 输出 ─────────────── */

const byLevel = { P0: [], P1: [], P2: [] };
for (const it of issues) byLevel[it.level].push(it);

const usedFonts = [...fontSizes.keys()].sort((a, b) => a - b);
const usedRadii = [...radii.keys()].sort((a, b) => a - b);

const summary = {
  scanned: { total: files.length, pages: pageFiles.length, ui: uiFiles.length, theme: themeFiles.length },
  fontSizes: usedFonts,
  radii: usedRadii,
  touchTargetTooSmall: smallTargets,
  a11y: { iconButtons, described: iconButtonsDescribed },
  pressedFeedback: { buttons: buttonTotal, withFeedback: buttonWithFeedback },
  counts: { P0: byLevel.P0.length, P1: byLevel.P1.length, P2: byLevel.P2.length },
};

if (process.argv.includes('--json')) {
  console.log(JSON.stringify({ summary, issues }, null, 2));
} else {
  console.log('══════════ HarmonyOS 7 UI 规范审计 ══════════');
  console.log(`扫描：${summary.scanned.total} 文件（pages ${summary.scanned.pages} / ui ${summary.scanned.ui} / theme ${summary.scanned.theme}）`);
  console.log(`字号取值：${usedFonts.join(', ')} （${usedFonts.length} 档，规范 ≤8）`);
  console.log(`圆角取值：${usedRadii.join(', ')}`);
  console.log(`触控热区过小的可点击元素：${smallTargets}`);
  console.log(`纯图标按钮无障碍：${iconButtonsDescribed}/${iconButtons}`);
  console.log(`可点按钮按压反馈：${buttonWithFeedback}/${buttonTotal}`);
  console.log(`LazyForEach 文件数：${componentFiles.filter((f) => fs.readFileSync(f, 'utf8').includes('LazyForEach')).length}`);
  console.log(`沉浸光感材质：带顶栏 ${withTopBar.length} 个页面，已接 ${withTopBar.length - matMissing.length} 个`);
  if (exemptColors.length > 0) {
    console.log(`调色板豁免（用户可选配色预设，非样式硬编码）：${exemptColors.join(' ')}`);
  }
  console.log('');
  for (const level of ['P0', 'P1', 'P2']) {
    const list = byLevel[level];
    console.log(`── ${level}：${list.length} 项 ──`);
    // 同类规则聚合
    const byRule = new Map();
    for (const it of list) {
      if (!byRule.has(it.rule)) byRule.set(it.rule, []);
      byRule.get(it.rule).push(it);
    }
    for (const [rule, items] of byRule) {
      console.log(`  [${rule}] ${items.length} 处 — ${items[0].hint}`);
      for (const it of items.slice(0, 6)) {
        console.log(`      ${it.file}: ${it.detail}`);
      }
      if (items.length > 6) console.log(`      …还有 ${items.length - 6} 处`);
    }
    console.log('');
  }
}

if (process.argv.includes('--fail-on-p0') && byLevel.P0.length > 0) {
  process.exit(1);
}
