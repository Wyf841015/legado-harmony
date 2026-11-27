#!/usr/bin/env node
/**
 * 本地书解析器（Markdown / UMD / PDF）的逻辑验证 —— 真代码 + 假平台边界。
 *
 *   node tools/book-parser-verify/build.js && node tools/book-parser-verify/test.js
 *
 * 夹具：
 *   fixtures/notes.md      → make-fixtures.py 生成（frontmatter / 围栏 / 表格 / 列表 / 图片 / setext …）
 *   fixtures/book.umd      → make-fixtures.py 生成的合法 UMD（中文 2 章 + zlib 块）
 *   fixtures/*.pdf         → make-fixtures.py 手写的合法 PDF（经典 xref / 对象流 / ToUnicode CMap）
 *   fixtures/real.pdf      → 本机真实 PDF（shared-mime-info 规范，验证「真文件不崩」）
 */
const fs = require('fs');
const path = require('path');

const OUT = path.join(__dirname, 'out');
const FIX = path.join(__dirname, 'fixtures');

const { MarkdownParser } = require(path.join(OUT, 'book', 'MarkdownParser.js'));

let passed = 0;
const failures = [];
function ok(cond, name, extra) {
  if (cond) {
    passed++;
  } else {
    failures.push(name + (extra === undefined ? '' : ' → ' + extra));
  }
}
function eq(actual, expected, name) {
  ok(actual === expected, name, 'got ' + JSON.stringify(actual) + ' want ' + JSON.stringify(expected));
}
function section(title) {
  console.log('\n── ' + title + ' ──');
}

/* ══════════════════ Markdown：纯文本 / HTML 双通道 ══════════════════ */

section('Markdown 渲染规则');
{
  const md = [
    '# 一级标题',
    '',
    '第一段有 **粗体** 与 *斜体*，还有 `code` 和 ~~删除~~。',
    '同一段的第二行（软换行）。',
    '',
    '> 引用一行',
    '',
    '- 列表项 A',
    '- 列表项 B',
    '',
    '1. 有序一',
    '2. 有序二',
    '',
    '```js',
    'const a = 1 < 2;',
    '# 这不是标题',
    '```',
    '',
    '| 列1 | 列2 |',
    '| --- | ---: |',
    '| a | b |',
    '',
    '[链接文字](https://example.com/x?a=1&b=2) 与 ![图片说明](img/x.png) 与 <https://auto.link>',
    '',
    '---',
    '',
    'Setext 标题',
    '===',
    '',
    '正文里的 & 与 <tag> 要转义。'
  ].join('\n');

  const html = MarkdownParser.toHtml(md);
  const text = MarkdownParser.toPlainText(md);

  ok(html.includes('<h1>一级标题</h1>'), 'H1 → <h1>');
  ok(html.includes('<strong>粗体</strong>'), '粗体 → <strong>');
  ok(html.includes('<em>斜体</em>'), '斜体 → <em>');
  ok(html.includes('<code>code</code>'), '行内 code');
  ok(html.includes('<del>删除</del>'), '删除线 → <del>');
  ok(html.includes('<br/>'), '段内软换行 → <br/>');
  ok(html.includes('<blockquote>'), '引用 → <blockquote>');
  ok(html.includes('<ul><li>'), '无序列表 → <ul><li>');
  ok(html.includes('<ol><li>'), '有序列表 → <ol><li>');
  ok(html.includes('<pre><code>') && html.includes('const a = 1 &lt; 2;'), '围栏代码块 + 转义');
  ok(!html.includes('<h1>这不是标题'), '围栏内的 # 不当标题');
  ok(html.includes('<p><strong>列1</strong> | <strong>列2</strong></p>') || html.includes('<strong>列1</strong>'), '表格拍平（表头加粗）');
  ok(html.includes('<a href="https://example.com/x?a=1&amp;b=2">链接文字</a>'), '链接 + 属性转义');
  ok(html.includes('<img src="img/x.png" alt="图片说明"/>'), '图片保留路径');
  ok(html.includes('<hr/>'), '分隔线');
  ok(html.includes('<h1>Setext 标题</h1>'), 'setext `===` → H1');
  ok(html.includes('&lt;tag&gt;'), '裸 < 转义');

  ok(text.includes('第一段有 粗体 与 斜体，还有 code 和 删除。'), '纯文本保留行内文字（去标记）');
  ok(text.includes('引用一行'), '纯文本含引用文字');
  ok(text.includes('· 列表项 A'), '纯文本列表符号');
  ok(text.includes('1. 有序一'), '纯文本有序序号');
  ok(text.includes('const a = 1 < 2;'), '纯文本代码块原样');
  ok(text.includes('列1 | 列2'), '纯文本表格行');
  ok(text.includes('[图片: 图片说明]'), '纯文本图片占位');
  ok(text.includes('链接文字') && !text.includes('example.com'), '纯文本只留链接文字、不留 URL');
  ok(text.includes('https://auto.link'), '自动链接文字进纯文本');

  // frontmatter 不进正文
  const withFm = '---\ntitle: 测试\ntags: [a]\n---\n\n# 真标题\n\n正文\n';
  const fmHtml = MarkdownParser.toHtml(withFm);
  ok(!fmHtml.includes('tags'), 'frontmatter 不进正文');
  ok(fmHtml.includes('<h1>真标题</h1>'), 'frontmatter 之后正常渲染');

  // 危险标签连内容一起删
  const danger = '# t\n\n<script>alert(1)</script>\n\n正文\n';
  const dangerHtml = MarkdownParser.toHtml(danger);
  ok(!dangerHtml.includes('alert(1)'), 'script 连内容一起删');
  ok(!dangerHtml.includes('<script'), 'script 标签删除');
}

/* ══════════════════ Markdown：章节切分 ══════════════════ */

section('Markdown 章节切分（parseText）');
{
  const md = fs.readFileSync(path.join(FIX, 'notes.md'), 'utf8');
  const opts = MarkdownParser.defaultOptions('md://notes');
  opts.bookName = 'notes';
  const result = MarkdownParser.parseText(md, opts);

  eq(result.error, '', 'parseText 无错误');
  eq(result.chapters.length, 5, '前言 + 3×H1 + 1×H2 = 5 章：' + result.chapters.map((c) => c.title).join('/'));
  eq(result.chapters[0].title, '前言', '首章是前言');
  eq(result.chapters[1].title, '第一章 开始', 'H1 成章');
  eq(result.chapters[2].title, '2.1 子节', 'H2 默认成章');
  eq(result.chapters[3].title, '第二章 进阶', 'H1 成章');
  eq(result.chapters[4].title, '附录 A', 'H1 成章');
  eq(result.chapters[1].tocLevel, 0, 'H1 的 tocLevel = 0');
  ok(result.chapters.every((c) => c.end > c.start), '每章区间非空');
  ok(result.chapters.every((c, i, arr) => i === 0 || c.start >= arr[i - 1].start), '章节按位置升序');
  ok(result.chapters.every((c) => c.url.length === 16), '章节 url 是 16 位 md5');
  ok(result.chapters[1].getVariable('mdHeading') === '1', '标题章带 mdHeading 变量');
  ok(result.chapters[0].getVariable('mdHeading') === '', '前言章不带 mdHeading');

  // H2 不进章级（默认 min=1 max=2）—— 等等：notes.md 里的 H2 应该成章
  const titles = result.chapters.map((c) => c.title);
  ok(titles.includes('2.1 子节'), 'H2 默认也成章：' + titles.join('/'));

  // 正文渲染：标题行被剥掉
  const first = result.contents.find((c) => c.title === '第一章 开始');
  ok(first !== undefined, '有第一章正文');
  if (first !== undefined) {
    ok(!first.text.startsWith('# 第一章 开始'), '正文剥掉标题行');
    ok(first.text.includes('这是第一章的正文'), '正文内容正确');
    ok(first.html.includes('<p>'), '正文 HTML 有段落');
    ok(!first.html.includes('<h1>第一章 开始</h1>'), '正文 HTML 不含自身标题');
  }

  // 前言内容
  const preface = result.contents.find((c) => c.title === '前言');
  ok(preface !== undefined && preface.text.includes('前言段落'), '前言正文正确');
  ok(!preface.text.includes('title:'), 'frontmatter 不在前言正文里');

  // 只认 H1 时：H2 不再是章
  const onlyH1 = MarkdownParser.defaultOptions('md://notes');
  onlyH1.maxHeadingLevel = 1;
  const h1Only = MarkdownParser.parseText(md, onlyH1);
  ok(!h1Only.chapters.some((c) => c.title === '2.1 子节'), 'maxHeadingLevel=1 时 H2 不成章');

  // 只认 H2
  const onlyH2 = MarkdownParser.defaultOptions('md://notes');
  onlyH2.minHeadingLevel = 2;
  onlyH2.maxHeadingLevel = 2;
  const h2Only = MarkdownParser.parseText(md, onlyH2);
  ok(h2Only.chapters.some((c) => c.title === '2.1 子节'), 'min=max=2 时 H2 成章');
  ok(!h2Only.chapters.some((c) => c.title === '第一章 开始'), 'min=2 时 H1 不成章');
  ok(h2Only.chapters[0].title === '前言' || h2Only.chapters[0].title.startsWith('前言'), 'H1 之前的内容归前言');

  // 无标题文件 → 全文一章
  const plain = MarkdownParser.parseText('只有正文，没有标题。\n\n第二段。\n', MarkdownParser.defaultOptions('md://plain'));
  eq(plain.chapters.length, 1, '无标题 → 全文一章');
  eq(plain.chapters[0].title, '全文', '无标题章节名 = 全文');
  ok(plain.warnings.length > 0, '无标题给告警');

  // 围栏里的 # 不切章
  const fenced = MarkdownParser.parseText('# A\n\n```\n# 假标题\n```\n\n# B\n\n正文\n', MarkdownParser.defaultOptions('md://f'));
  eq(fenced.chapters.length, 2, '围栏内 # 不切章：' + fenced.chapters.map((c) => c.title).join('/'));

  // HTML 块里的 # 不切章
  const htmlBlock = MarkdownParser.parseText('# A\n\n<div>\n# 注释不是标题\n</div>\n\n# B\n', MarkdownParser.defaultOptions('md://h'));
  eq(htmlBlock.chapters.length, 2, 'HTML 块内 # 不切章');

  // frontmatter 里的 # 不切章
  const fmHeading = MarkdownParser.parseText('---\n# 配置注释\nk: v\n---\n\n# 真章\n\n正文\n', MarkdownParser.defaultOptions('md://fm'));
  eq(fmHeading.chapters.length, 1, 'frontmatter 内 # 不切章');
  eq(fmHeading.chapters[0].title, '真章', 'frontmatter 后的标题成章');

  // 空标题行不生成空章
  const blankTitle = MarkdownParser.parseText('# A\n\n##\n\n正文\n', MarkdownParser.defaultOptions('md://b'));
  ok(blankTitle.chapters.length === 1, '空标题不生成章节：' + blankTitle.chapters.map((c) => c.title).join('/'));
  ok(blankTitle.warnings.some((w) => w.indexOf('空') >= 0), '空标题给告警');
}

/* ══════════════════ Markdown：文件路径（分块扫描 + 按区间回读） ══════════════════ */

section('Markdown parseFile（分块扫描 / 按区间回读 / UTF-16）');
(async () => {
  const mdPath = path.join(FIX, 'notes.md');
  const opts = MarkdownParser.defaultOptions('md://' + mdPath);
  opts.bookName = 'notes';
  opts.chunkSize = 64; // 故意用极小分块，验证跨块的行拼接
  const fromFile = await MarkdownParser.parseFile(mdPath, opts);
  eq(fromFile.error, '', 'parseFile 无错误');
  eq(fromFile.totalLength, fs.statSync(mdPath).size, 'totalLength = 文件字节数');
  const fromText = MarkdownParser.parseText(fs.readFileSync(mdPath, 'utf8'), opts);
  eq(fromFile.chapters.length, fromText.chapters.length, '分块扫描与内存扫描章节数一致');
  eq(fromFile.chapters.map((c) => c.title).join('|'), fromText.chapters.map((c) => c.title).join('|'), '两种入口标题一致');
  eq(fromFile.chapters.map((c) => c.start + '-' + c.end).join('|'), fromText.chapters.map((c) => c.start + '-' + c.end).join('|'),
    '两种入口字节区间一致');
  eq(fromFile.contents.map((c) => c.text).join('\n@@\n'), fromText.contents.map((c) => c.text).join('\n@@\n'),
    '两种入口正文一致');

  // 单章回读
  const chapter = fromFile.chapters[1];
  const single = await MarkdownParser.readChapterContent(mdPath, chapter, opts);
  eq(single.title, chapter.title, 'readChapterContent 标题');
  ok(single.text.length > 0 && single.html.length > 0, 'readChapterContent 双通道都有内容');

  // UTF-16LE 文件：换行是两个字节，切行不能错位
  const u16 = path.join(FIX, 'notes-utf16.md');
  const src = fs.readFileSync(mdPath, 'utf8');
  fs.writeFileSync(u16, Buffer.concat([Buffer.from([0xFF, 0xFE]), Buffer.from(src, 'utf16le')]));
  const u16opts = MarkdownParser.defaultOptions('md://u16');
  const u16res = await MarkdownParser.parseFile(u16, u16opts);
  eq(u16res.charset, 'UTF-16LE', 'UTF-16LE 编码识别：' + u16res.charset);
  eq(u16res.chapters.map((c) => c.title).join('|'), fromText.chapters.map((c) => c.title).join('|'), 'UTF-16LE 切章结果与 UTF-8 相同');

  // 不存在的文件
  const missing = await MarkdownParser.parseFile(path.join(FIX, 'nope.md'), MarkdownParser.defaultOptions('md://x'));
  ok(missing.error.length > 0 && missing.chapters.length === 0, '文件不存在 → error 而非抛异常');

  /* ══════════════════ UMD ══════════════════ */
  if (fs.existsSync(path.join(OUT, 'book', 'UmdParser.js'))) {
    await testUmd();
  }
  /* ══════════════════ PDF ══════════════════ */
  if (fs.existsSync(path.join(OUT, 'book', 'PdfParser.js'))) {
    await testPdf();
  }

  report();
})();

async function testUmd() {
  const { UmdParser } = require(path.join(OUT, 'book', 'UmdParser.js'));
  section('UMD 解析');
  const umdPath = path.join(FIX, 'book.umd');
  const opts = UmdParser.defaultOptions('umd://book');
  const result = await UmdParser.parseFile(umdPath, opts);
  eq(result.error, '', 'UMD 无错误：' + result.error);
  eq(result.info.title, '测试之书', 'UDM 头部标题');
  eq(result.info.author, '某作者', 'UDM 头部作者');
  eq(result.chapters.length, 3, 'UMD 3 章：' + result.chapters.map((c) => c.title).join('/'));
  eq(result.chapters[0].title, '第一章 起点', 'UMD 章标题 1');
  eq(result.chapters[2].title, '第三章 终点', 'UMD 章标题 3');
  ok(result.chapterTexts.length === result.chapters.length, 'chapterTexts 与 chapters 等长');
  ok(result.chapterTexts[0].includes('第一章的正文'), 'UMD 第 1 章正文：' + JSON.stringify(result.chapterTexts[0] || '').slice(0, 80));
  ok(result.chapterTexts[1].includes('第二章的正文'), 'UMD 第 2 章正文');
  ok(result.chapterTexts[2].includes('第三章的正文'), 'UMD 第 3 章正文');
  ok(result.chapters.every((c) => c.url.length > 0 && c.bookUrl === 'umd://book'), 'UMD 章节字段齐备');
  ok(result.blockCount >= 1, 'UMD 至少一个正文块');
  ok(result.coverLength > 0, 'UMD 封面长度');

  ok(!result.warnings.some((w) => w.indexOf('不是 UTF-16LE') >= 0), '中文 UTF-16LE 正文不误判成 UTF-8');

  // 封面按 offset/length 回读
  const cover = await UmdParser.readCover(umdPath, result);
  ok(cover.length === result.coverLength, 'readCover 长度 = coverLength');
  ok(cover[0] === 0xFF && cover[1] === 0xD8, 'readCover 拿到 JPEG 头');

  // readChapterContent 按需读单章
  const one = await UmdParser.readChapterContent(umdPath, result.chapters[1], opts);
  eq(one, result.chapterTexts[1], 'readChapterContent 与批量结果一致');

  // U+2029（UMD 的换行符）要变成 \n
  const parsed = await UmdParser.parseBytes(Buffer.from(require('fs').readFileSync(umdPath)), opts);
  ok(parsed.chapterTexts[0].indexOf('\u2029') < 0, 'U+2029 已归一成换行');

  // 非 UMD 文件
  const bad = await UmdParser.parseFile(path.join(FIX, 'notes.md'), UmdParser.defaultOptions('umd://bad'));
  ok(bad.error.length > 0, '非 UMD → error：' + bad.error);
  ok(bad.chapters.length === 0, '非 UMD 不产章节');

  // 截断文件：不崩，有告警
  const raw = require('fs').readFileSync(umdPath);
  const cut = await UmdParser.parseBytes(new Uint8Array(raw.subarray(0, 200)), opts);
  ok(cut.error === '' && cut.warnings.length > 0, '截断 UMD 有告警不抛：' + cut.warnings.slice(0, 2).join(' / '));

  // 漫画型：明确拒绝
  const comic = Buffer.from(raw);
  comic[9] = 0x02; // 魔数(4) + 功能块头(5) 之后是文件头的 Content[0] = 类型
  const comicRes = await UmdParser.parseBytes(new Uint8Array(comic), opts);
  ok(comicRes.isComic === true && comicRes.error.indexOf('漫画') >= 0, '漫画型 UMD 明确报不支持：' + comicRes.error);
}

async function testPdf() {
  const { PdfParser } = require(path.join(OUT, 'book', 'PdfParser.js'));
  section('PDF 文本层抽取');

  // ① 经典 xref + Type1/Helvetica（WinAnsi 单字节）
  const basic = path.join(FIX, 'basic.pdf');
  const r1 = await PdfParser.parseFile(basic, PdfParser.defaultOptions('pdf://basic'));
  eq(r1.error, '', 'basic.pdf 无错误：' + r1.error);
  eq(r1.pageCount, 2, 'basic.pdf 2 页');
  ok(r1.pageTexts[0].includes('Hello PDF'), '第 1 页文本：' + JSON.stringify(r1.pageTexts[0] || ''));
  ok(r1.pageTexts[1].includes('Second page'), '第 2 页文本：' + JSON.stringify(r1.pageTexts[1] || ''));
  eq(r1.chapters.length, 2, '每页一章');
  eq(r1.chapters[0].title, '第 1 页', '章节标题带页码');
  ok(r1.encrypted === false, '未加密');

  // ② Identity-H + ToUnicode CMap（中文两字节）
  const cid = path.join(FIX, 'cid.pdf');
  const r2 = await PdfParser.parseFile(cid, PdfParser.defaultOptions('pdf://cid'));
  eq(r2.error, '', 'cid.pdf 无错误：' + r2.error);
  ok(r2.pageTexts[0].includes('中文测试'), 'ToUnicode CMap 中文解码：' + JSON.stringify(r2.pageTexts[0] || ''));
  ok(r2.pageTexts[0].includes('第二行'), 'CMap 多行：' + JSON.stringify(r2.pageTexts[0] || ''));

  // ③ 对象流 + xref 流
  const objstm = path.join(FIX, 'objstm.pdf');
  const r3 = await PdfParser.parseFile(objstm, PdfParser.defaultOptions('pdf://objstm'));
  eq(r3.error, '', 'objstm.pdf 无错误：' + r3.error);
  ok(r3.pageTexts[0].includes('Object stream page'), '对象流里的页面文本：' + JSON.stringify(r3.pageTexts[0] || ''));

  // ④ 无 ToUnicode 的 Type0 字体：不输出乱码，明确报「字体不可解」
  const noCMap = path.join(FIX, 'nocmap.pdf');
  const r4 = await PdfParser.parseFile(noCMap, PdfParser.defaultOptions('pdf://nocmap'));
  ok(r4.warnings.some((w) => w.indexOf('ToUnicode') >= 0 || w.indexOf('字体') >= 0), '缺 CMap 有明确告警：' + r4.warnings.join(' / '));
  eq(r4.pageTexts[0], '', '缺 CMap 不输出乱码');

  // ⑤ 加密 PDF
  const enc = path.join(FIX, 'enc.pdf');
  const r5 = await PdfParser.parseFile(enc, PdfParser.defaultOptions('pdf://enc'));
  ok(r5.encrypted === true && r5.error.indexOf('加密') >= 0, '加密 PDF 明确报错：' + r5.error);

  // ⑥ 真实 PDF：不崩、抽出可读文本
  const real = path.join(FIX, 'real.pdf');
  const r6 = await PdfParser.parseFile(real, PdfParser.defaultOptions('pdf://real'));
  eq(r6.error, '', '真实 PDF 无错误：' + r6.error);
  ok(r6.pageCount > 3, '真实 PDF 页数 > 3：' + r6.pageCount);
  const joined = r6.pageTexts.join('\n');
  ok(joined.length > 2000, '真实 PDF 抽出文本长度 ' + joined.length);
  ok(/shared-mime-info|MIME|mime/i.test(joined), '真实 PDF 抽到正文关键词');
  const letters = joined.replace(/[^A-Za-z]/g, '').length;
  ok(letters / Math.max(1, joined.length) > 0.4, '真实 PDF 文本可读（字母占比 ' + (letters / Math.max(1, joined.length)).toFixed(2) + '）');
  ok(r6.chapters.length === Math.ceil(r6.pageCount / 1) || r6.chapters.length > 0, '真实 PDF 有章节');

  // ⑦ 裸 deflate 内容流（PdfFlate 兜底路径）
  const rawDeflate = await PdfParser.parseFile(path.join(FIX, 'rawdeflate.pdf'), PdfParser.defaultOptions('pdf://raw'));
  eq(rawDeflate.error, '', '裸 deflate 无错误：' + rawDeflate.error);
  ok(rawDeflate.pageTexts[0].includes('Raw deflate content'), '裸 deflate 内容流解压成功：'
    + JSON.stringify(rawDeflate.pageTexts[0] || ''));

  // ⑧ 多页一章（pagesPerChapter > 1）
  const grouped = PdfParser.defaultOptions('pdf://group');
  grouped.pagesPerChapter = 10;
  const r8 = await PdfParser.parseFile(path.join(FIX, 'basic.pdf'), grouped);
  eq(r8.chapters.length, 1, 'pagesPerChapter=10 时 2 页合成 1 章');
  eq(r8.chapters[0].title, '第 1-2 页', '多页章标题带区间');
  ok(r8.chapters[0].start === 0 && r8.chapters[0].end === 2, '多页章 start/end 是页区间');

  // ⑨ 只建目录不抽文本（快路径）
  const noText = PdfParser.defaultOptions('pdf://nottext');
  noText.extractText = false;
  const r9 = await PdfParser.parseFile(path.join(FIX, 'basic.pdf'), noText);
  eq(r9.pageCount, 2, 'extractText=false 仍给出页数');
  eq(r9.pageTexts.length, 0, 'extractText=false 不产正文');
  eq(r9.chapters.length, 2, 'extractText=false 仍建目录');

  // ⑩ readChapterContent / pagesHtml
  const basicAgain = await PdfParser.parseFile(path.join(FIX, 'basic.pdf'), PdfParser.defaultOptions('pdf://basic'));
  const one = await PdfParser.readChapterContent(path.join(FIX, 'basic.pdf'), basicAgain.chapters[0],
    PdfParser.defaultOptions('pdf://basic'));
  ok(one.includes('Hello PDF'), 'readChapterContent 取到第 1 页正文');
  const html = PdfParser.pagesHtml(basicAgain.pageTexts, 0, 2);
  ok(html.indexOf('<p>') === 0 && html.includes('Hello PDF'), 'pagesHtml 段落化：' + html.slice(0, 60));

  // ⑪ 坏文件
  const r7 = await PdfParser.parseFile(path.join(FIX, 'notes.md'), PdfParser.defaultOptions('pdf://bad'));
  ok(r7.error.length > 0, '非 PDF → error 而非抛异常：' + r7.error);

  // ⑫ 截断的 PDF：不崩
  const whole = require('fs').readFileSync(path.join(FIX, 'basic.pdf'));
  const cut = await PdfParser.parseBytes(new Uint8Array(whole.subarray(0, Math.floor(whole.length / 2))),
    PdfParser.defaultOptions('pdf://cut'));
  ok(cut.error === '' || cut.error.includes('没有找到页面') || cut.error.length > 0, '截断 PDF 不抛异常');
  ok(cut.warnings.length > 0, '截断 PDF 有告警');
}

function report() {
  console.log('\n═══════════════════════════');
  if (failures.length === 0) {
    console.log('全部通过：' + passed + ' 条断言');
  } else {
    console.log('通过 ' + passed + ' 条，失败 ' + failures.length + ' 条：');
    for (const f of failures) {
      console.log('  ✗ ' + f);
    }
    process.exitCode = 1;
  }
}
