/**
 * PDF 大图显示测试：
 *  ① 渲染尺寸必须压到 GPU 纹理上限以内（否则 Image 解码失败 → 显示空白）
 *  ② 超宽页（说明书/横向扫描件）走「整页缩略」：一眼看全整页，
 *     靠双指放大看细节（不再撑满一屏高 + 横向滚动 —— 那样一屏只能看 1/10）
 *  ③ 放大要真的能看清：超宽页解码到原生分辨率，倍数上限放宽
 *  ④ 加载失败要能看见原因（onError 诊断）
 */
const fs = require('node:fs');
const path = require('node:path');

const E = path.join(__dirname, '../entry/src/main/ets');
const svc = fs.readFileSync(path.join(E, 'book/PdfRenderService.ets'), 'utf8');
const page = fs.readFileSync(path.join(E, 'pages/MangaReaderPage.ets'), 'utf8');

let pass = 0, fail = 0;
function ok(name, cond) {
  if (cond) { pass++; console.log('  ✓ ' + name); }
  else { fail++; console.log('  ✗ ' + name); }
}

console.log('== 1. 渲染尺寸不超过纹理上限 ==');
ok('区域渲染优先（唯一能指定输出尺寸的通道，清晰度靠它）',
  svc.indexOf('renderByArea(page, pageIndex') < svc.indexOf('renderByPagePixelMap(page, pageIndex'));
ok('区域取 CropBox，不再用 [0,0,页宽,页高]',
  /getBox\(pdfService\.BoxType\.BOX_CROP\)/.test(svc));
ok('超限按比例等比缩放而非裁切', /await pixelMap\.scale\(k, k\)/.test(svc));
ok('统一单边上限 4096（纹理上限）', /PDF_MAX_SIDE: number = 4096/.test(svc));
ok('无参整页仍作为备选', /renderByPagePixelMap\(page, pageIndex, opts, warnings\)/.test(svc));
ok('bitmap 长边按目标像素反算并封顶',
  /bLong = Math\.min\(bLong, PDF_MAX_AREA_POINTS\)/.test(svc));
ok('bitmap 不小于页面原始尺寸（不主动降分辨率）',
  /bLong = Math\.max\(bLong, Math\.ceil\(longPts\)\)/.test(svc));
ok('出图宽高比自检，判截断就回退', /aspectOk\(size, region\)/.test(svc));

console.log('== 2. 超宽页撑满高度 + 横向滚动（一屏看一段，可放大看细节） ==');
ok('记录图片原始比例', /@State private imgRatios: number\[\]/.test(page));
ok('onComplete 记录宽高', /this\.setRatio\(p\.index, evt\.width, evt\.height\)/.test(page));
ok('超宽判定用 1.5 倍（1.1 倍会把普通竖页也判成超宽、全部强制横滑）',
  /ratio <= \(w \/ h\) \* 1\.5|ratio > \(w \/ h\) \* 1\.5/.test(page));
ok('矮横幅不撑满高度（800×389 撑满要放大 6 倍，一屏只剩一小块）',
  /const WIDE_MAX_UPSCALE: number = \d+;/.test(page)
  && /h \* ratio > natVp \* WIDE_MAX_UPSCALE/.test(page));
ok('原始像素宽随比例一起记录（imgNatW 与 imgRatios 同步整体替换）',
  /@State private imgNatW: number\[\] = \[\];/.test(page)
  && /this\.imgNatW = nextW;/.test(page)
  && /private natWOf\(index: number\): number/.test(page));
ok('视口未量到时用兜底尺寸判定（否则首帧判成普通页，之后永远不重判）',
  /this\.listW > 1 \? this\.listW : 360/.test(page)
  && /this\.listH > 1 \? this\.listH : 640/.test(page));
ok('显示尺寸不按纹理上限压缩（纹理约束的是解码像素，不是显示 vp）',
  !/textureCapVp/.test(page)
  && /不按 GPU 纹理上限压缩显示尺寸/.test(page));
ok('统一的 fitSize 算显示尺寸（宽高同源，来自同一次计算）',
  /private fitSize\(index: number\): ImageDecodeSize/.test(page));
ok('超宽页按可用高度撑满反算宽度',
  /if \(this\.isWidePage\(index\)\) \{[\s\S]{0,120}?const h: number = viewH;[\s\S]{0,80}?h \* ratio/.test(page));
ok('普通页按宽度适配反算高度',
  /const w: number = viewW;[\s\S]{0,80}?w \/ ratio/.test(page));
ok('pageW / pageH 统一从 fitSize 取（不会一边压缩另一边不压）',
  /private pageW\(index: number\): number \{[\s\S]{0,80}?this\.fitSize\(index\)\.width/.test(page)
  && /private pageH\(index: number\): number \{[\s\S]{0,80}?this\.fitSize\(index\)\.height/.test(page)
  && /\.width\(this\.pageW\(p\.index\)\)/.test(page)
  && /\.height\(this\.pageH\(p\.index\)\)/.test(page));
ok('旧的 wideWidth / displayH 已删除（避免两套尺寸逻辑打架）',
  !/private wideWidth\(/.test(page) && !/private displayH\(/.test(page));
ok('单指平移手势未放大时阈值极大（不拦截横滑），放大后恢复 30vp',
  /PanGesture\(\{[\s\S]{0,120}?distance: this\.isZoomed\(p\.index\) && this\.zoomScale > 1\.01 \? 30 : 1e9/.test(page));
ok('横向 Scroll 存在（撑满后宽于屏幕，左右滑看全幅）',
  /Scroll\(this\.hScrollerOf\(p\.index\)\)/.test(page)
  && /\.scrollable\(ScrollDirection\.Horizontal\)/.test(page));
ok('竖向滚动条用 Auto（多页时能看出下面还有内容）',
  /\.scrollBar\(BarState\.Auto\)/.test(page));
ok('Scroll 里垫 Row 内容盒（否则子节点被压回视口尺寸）',
  /Scroll\(this\.hScrollerOf\(p\.index\)\) \{\s*\/\/[\s\S]{0,200}?Row\(\) \{/.test(page));
ok('只有一层横向 Scroll（双层嵌套会把内容压扁）',
  (page.match(/Scroll\(this\.hScrollerOf/g) || []).length === 1
  && !/ScrollDirection\.Vertical/.test(page));
ok('超宽页用 Fill（宽高已按比例算好，不变形且无白边）',
  /\.objectFit\(this\.isWidePage\(p\.index\) \? ImageFit\.Fill : ImageFit\.Contain\)/.test(page));
ok('ListItem 的 key 含宽高比（比例到达后重建，否则尺寸停在首帧）',
  /Math\.round\(this\.ratioOf\(p\.index\) \* 1000\)/.test(page));
ok('key 还含「是否超宽」与视口尺寸（视口后到也能重建，否则压扁）',
  /this\.isWidePage\(p\.index\) \? 'w' : 'n'/.test(page)
  && /Math\.round\(this\.listW\)\}x\$\{Math\.round\(this\.listH\)/.test(page));
ok('比例数组整体替换触发重绘', /this\.imgRatios = next;/.test(page));

console.log('== 2b. 内存：懒加载 + 解码尺寸封顶（真机曾被整本漫画解码打爆） ==');
ok('列表用 LazyForEach（ForEach 会一次性解码整本漫画，内存耗尽）',
  /LazyForEach\(this\.pageSource/.test(page) && !/ForEach\(this\.pages,/.test(page));
ok('实现 IDataSource 数据源', /class MangaPageSource implements IDataSource/.test(page));
ok('换数据时通知列表刷新', /this\.pageSource\.reset\(parsed\)/.test(page)
  && /this\.pageSource\.reset\(\[\]\)/.test(page));
ok('缓冲页数收敛（留多了内存峰值翻倍）', /\.cachedCount\(1\)/.test(page));
ok('首帧不按解码上限给 sourceSize（视口未量到时给一屏宽兜底）',
  /this\.listW > 0 \? this\.listW : 360/.test(page));

console.log('== 2c. 翻章按钮浮在图片之上（图片区拿到整屏高度） ==');
ok('按钮不再是列表项（那样要滚到最底才看得到，还占掉一屏内容）',
  !/ListItem\(\) \{\s*this\.bottomBar\(\)/.test(page));
// 2026-12-08：常驻底栏改成可收起的浮层（Stack 对齐底部 + 条件渲染），
// 图片区因此能吃满整屏；这里盯住「浮层 + 可收起」这两个特征。
ok('按钮是 Stack 里的浮层（不再是 Column 的常驻子节点）',
  /Stack\(\{ alignContent: Alignment\.Bottom \}\) \{/.test(page)
  && /if \(this\.toolbarVisible\) \{\s*\n\s*this\.bottomBar\(\)/.test(page));
ok('放大态用透明度让位（visibility 会让布局塌掉、图片跳位）',
  /\.opacity\(this\.isAnyZoomed\(\) \? 0 : 1\)/.test(page)
  && /\.hitTestBehavior\(this\.isAnyZoomed\(\) \? HitTestMode\.None : HitTestMode\.Default\)/.test(page));
ok('超宽页不显示页码（撑满后再挂一行会超出可视区）',
  /if \(!this\.isWidePage\(p\.index\)\) \{\s*Text\(`\$\{p\.index \+ 1\} \/ \$\{this\.pages\.length\}`\)/.test(page));

console.log('== 3. 放大看细节 ==');
ok('超宽页放大上限放宽（缩略后只有约 64vp 高，2 倍等于没放大）',
  /const MAX_ZOOM_WIDE: number = 8/.test(page)
  && /private zoomLimitOf\(index: number\): number/.test(page)
  && /return this\.isWidePage\(index\) \? MAX_ZOOM_WIDE : MAX_ZOOM/.test(page));
ok('双指缩放用按页算的上限', /const cap: number = this\.zoomLimitOf\(p\.index\)/.test(page));
ok('双击统一放大 2 倍（超宽页已撑满，再跳 4 倍只剩糊）',
  /this\.zoomScale = 2;/.test(page));
ok('平移余量按该页实际尺寸算（不按视口，否则一拖就甩出屏幕）',
  /this\.pageW\(p\.index\)\)/.test(page)
  && /this\.pageH\(p\.index\)\)/.test(page));
ok('解码上限按 vp 换算（sourceSize 单位是 vp，直接传 4096 等于 14336px 会爆内存）',
  /private decodeCapVp\(\): number/.test(page)
  && /px2vp\(MAX_DECODE_SIDE\)/.test(page));
ok('超宽页解码到纹理上限且比例正确（放大才不糊，也不被误判成 1:1）',
  /if \(this\.isWidePage\(index\)\) \{[\s\S]{0,400}?Math\.min\(cap, cap \/ ratio\)[\s\S]{0,120}?return \{ width: Math\.max\(1, cap\)/
    .test(page));
ok('视口未量到时给保守值，绝不按上限解码（首帧防爆）',
  /this\.listW > 0 \? this\.listW : 360/.test(page));

console.log('== 4. 加载失败可见 ==');
ok('两条渲染路径都挂 onError（封面/翻页 + 列表页）',
  (page.match(/\.onError\(\(err: ImageError\)/g) || []).length === 2);
ok('错误写进 @State 显示', /@State private imgError: string/.test(page));
ok('页脚渲染错误文案', /Text\(this\.imgError\)/.test(page));
ok('解码尺寸按显示尺寸自动算（非固定值）', /decodeSizeOf\(index: number\): ImageDecodeSize/.test(page));
ok('Image 用自动算的 sourceSize',
  (page.match(/\.sourceSize\(this\.decodeSizeOf\(p\.index\)\)/g) || []).length === 1);

console.log('== 5. 渲染端空白判定仍生效 ==');
ok('PNG 过小判空白', /PDF_MIN_PNG_BYTES/.test(svc));
ok('空白时删掉坏文件', /await FileUtils\.deletePath\(dest, true\)/.test(svc));
ok('PdfMatrix 渲染区域按 CropBox 填', /matrix\.width = region\.width/.test(svc));

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
if (fail > 0) process.exit(1);
