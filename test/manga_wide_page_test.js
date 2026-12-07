/**
 * PDF 大图显示修复测试：
 *  ① 渲染尺寸必须压到 GPU 纹理上限以内（否则 Image 解码失败 → 显示空白）
 *  ② 超宽页（说明书/横向扫描件）要按高度撑满 + 横向滚动，而不是压成细条
 *  ③ 加载失败要能看见原因（onError 诊断）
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
ok('完整页面渲染优先（不裁区域，避免截断）',
  svc.indexOf('renderByPagePixelMap(page, pageIndex') < svc.indexOf('renderByArea(page, pageIndex'));
ok('超限按比例等比缩放而非裁切', /await pixelMap\.scale\(k, k\)/.test(svc));
ok('统一单边上限 4096（纹理上限）', /PDF_MAX_SIDE: number = 4096/.test(svc));
ok('无参整页仍作为备选', /renderByPagePixelMap\(page, pageIndex, opts, warnings\)/.test(svc));
ok('超限时按比例缩到上限内',
  /const k: number = PDF_MAX_AREA_POINTS \/ maxDim/.test(svc));

console.log('== 2. 超宽页横向滚动 ==');
ok('记录图片原始比例', /@State private imgRatios: number\[\]/.test(page));
ok('onComplete 记录宽高', /this\.setRatio\(p\.index, evt\.width, evt\.height\)/.test(page));
ok('超宽判定（比视口宽 10% 以上）', /ratio > \(this\.listW \/ this\.listH\) \* 1\.1/.test(page));
ok('超宽页宽度按可视高度等比撑开', /this\.listH \* ratio/.test(page));
ok('超宽页套横向 Scroll', /Scroll\(this\.hScrollerOf\(p\.index\)\)/.test(page));
ok('ScrollDirection.Horizontal', /\.scrollable\(ScrollDirection\.Horizontal\)/.test(page));
ok('普通页仍按宽度适配（Contain）', /objectFit\(ImageFit\.Contain\)/.test(page));
ok('超宽页用 Fill 填满算好的尺寸', /objectFit\(ImageFit\.Fill\)/.test(page));
ok('比例数组整体替换触发重绘', /this\.imgRatios = next;/.test(page));

console.log('== 3. 加载失败可见 ==');
ok('Image 加 onError', (page.match(/\.onError\(\(err: ImageError\)/g) || []).length === 2);
ok('错误写进 @State 显示', /@State private imgError: string/.test(page));
ok('页脚渲染错误文案', /Text\(this\.imgError\)/.test(page));
ok('解码尺寸按显示尺寸自动算（非固定值）', /decodeSizeOf\(index: number\): ImageDecodeSize/.test(page));
ok('普通页按视口宽度算解码尺寸', /Math\.min\(MAX_DECODE_SIDE, Math\.round\(this\.listW\)\)/.test(page));
ok('超宽页按滚动后真实显示宽度算', /this\.wideWidth\(index\)/.test(page));
ok('两处 Image 都用自动算的 sourceSize', (page.match(/\.sourceSize\(this\.decodeSizeOf\(p\.index\)\)/g) || []).length === 2);

console.log('== 4. 空白判定仍生效 ==');
ok('PNG 过小判空白', /PDF_MIN_PNG_BYTES/.test(svc));
ok('空白时删掉坏文件', /await FileUtils\.deletePath\(dest, true\)/.test(svc));
ok('PdfMatrix 渲染区域已填', /matrix\.width = pw/.test(svc));

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
if (fail > 0) process.exit(1);
