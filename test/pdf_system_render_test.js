/**
 * PDF 系统渲染（PDF Kit）接入测试。
 *
 * 背景：扫描件 / 文字转曲的印刷稿没有文本层，必须光栅化才能显示。
 * 本工程改用鸿蒙系统 PDF Kit，而不是引入 pdfium（避免 GN+ninja 交叉编译 + NAPI 桥接）。
 */
const fs = require('node:fs');
const path = require('node:path');

const ROOT = path.join(__dirname, '..');
const E = path.join(ROOT, 'entry/src/main/ets');
const read = (rel) => fs.readFileSync(path.join(E, rel), 'utf8');

const svc = read('book/PdfRenderService.ets');
const loader = read('book/LocalBookLoader.ets');
const about = read('pages/AboutPage.ets');
const notice = fs.readFileSync(path.join(ROOT, 'NOTICE.md'), 'utf8');

let pass = 0, fail = 0;
function ok(name, cond) {
  if (cond) { pass++; console.log('  ✓ ' + name); }
  else { fail++; console.log('  ✗ ' + name); }
}

console.log('== 1. 用系统 PDF Kit，不引 pdfium ==');
ok('import @kit.PDFKit', /from '@kit\.PDFKit'/.test(svc));
ok('用 pdfService.PdfDocument', /pdfService\.PdfDocument/.test(svc));
ok('渲染用 getAreaPixelMapWithOptions（可指定尺寸）',
  /getAreaPixelMapWithOptions\(matrix, bw, bh, pixelOptions\)/.test(svc));
ok('PixelMap 打包成 PNG 落盘', /image\/png/.test(svc) && /packing\(/.test(svc));
// 注释里解释「为什么不用 pdfium」是正常的，这里只查有没有真的调用/包含
ok('没有真正引入 pdfium（无 include / 无 napi 绑定）',
  !/#include/.test(svc) && !/napi_/i.test(svc) && !/pdfium\./.test(svc));

console.log('== 2. 能力检测与回退 ==');
ok('canIUse 能力检测', /canIUse\(PDF_SYSCAP\)/.test(svc));
ok('能力名正确', /SystemCapability\.OfficeService\.PDFService\.Core/.test(svc));
ok('不支持时返回 error 而非崩溃', /当前设备没有 PDF 渲染能力/.test(svc));
ok('loadPdfToc 先判能力再渲染', /PdfRenderService\.isSupported\(\)/.test(loader));
ok('渲染失败回退内嵌图片', /退回内嵌图片/.test(loader));
ok('渲染目录按书 md5 隔离', /PDF_RENDER_DIR, Codec\.md5/.test(svc));

console.log('== 3. 只对扫描件渲染（有文本层仍走文字阅读器） ==');
ok('有文本层直接 return', /if \(!parsed\.scanned\) \{\s*\n\s*return result;/.test(loader));
ok('扫描件才渲染', /扫描件 \/ 转曲稿/.test(loader));
ok('每页一章', /'第 ' \+ \(i \+ 1\) \+ ' 页'/.test(loader));
ok('页数上限防千页扫描书拖死', /PDF_RENDER_MAX_PAGES/.test(loader));

console.log('== 4. 健壮性 ==');
ok('单页失败只记 warning 不中断整本', /warnings\.push\('第 ' \+ \(pageIndex \+ 1\)/.test(svc));
ok('渲染区域上限必须够覆盖超宽页（4096 会把 6236pt 页面右侧/底部裁掉）',
  /PDF_MAX_AREA_POINTS: number = 7000/.test(svc));
// 真机回归：PdfMatrix 不赋值 → 区域宽高 0 → 渲染出全空白图（已缓存 N/N 页但画面全白）
ok('PdfMatrix 显式填渲染区域（CropBox 的 x/y/宽/高 + rotate）',
  /matrix\.x = region\.x/.test(svc) && /matrix\.width = region\.width/.test(svc)
  && /matrix\.height = region\.height/.test(svc)
  && /matrix\.rotate = pdfService\.RotationAngle\.ANGLE_0/.test(svc));
ok('区域优先，无参整页只作兜底',
  svc.indexOf('renderByArea(page, pageIndex') < svc.indexOf('renderByPagePixelMap(page, pageIndex'));
ok('区域渲染拿不到图时回退无参 getPagePixelMap', /page\.getPagePixelMap\(\)/.test(svc));
ok('超宽页显示改由 MangaReaderPage 横向滚动处理', /isWidePage/.test(
  fs.readFileSync(path.join(E, 'pages/MangaReaderPage.ets'), 'utf8')));
ok('空白页检测（PNG 过小判失败）', /PDF_MIN_PNG_BYTES/.test(svc));
ok('PixelMap 尺寸异常直接跳过', /getImageInfo\(\)/.test(svc));
ok('bitmap 单边按上限封顶（上限本身要够大，不能卡 4096 裁内容）',
  /bLong = Math\.min\(bLong, PDF_MAX_AREA_POINTS\)/.test(svc));
ok('输出图再由 finishPage 等比缩到纹理上限（不二次裁切）',
  /if \(longSide > PDF_MAX_SIDE\)/.test(svc) && /pixelMap\.scale\(k, k\)/.test(svc));
ok('渲染目标像素可配置（默认 2600）',
  /PDF_TARGET_LONG_SIDE_PX: number = 2600/.test(svc));
ok('倍率自校准（首轮按实测回填，不靠常量猜）',
  /pxPerPoint = observed/.test(svc) && /pxPerPointCalibrated = true/.test(svc));
ok('出图宽高比自检（截断自动回退，不再靠人记）', /aspectOk\(size, region\)/.test(svc));
ok('PixelMap 用完 release', /pixelMap\.release\(\)/.test(svc));
ok('Packer 用完 release', /packer\.release\(\)/.test(svc));
ok('密码/格式错误有中文提示', /需要密码/.test(svc) && /格式错误/.test(svc));

console.log('== 4.1 清晰度：分辨率显式指定 ==');
ok('渲染目标像素可配（默认 2600，屏宽 1260 的 2 倍余量）',
  /PDF_TARGET_LONG_SIDE_PX: number = 2600/.test(svc));
ok('bitmap 长边按目标反算，不小于页面原始尺寸',
  /bLong = Math\.max\(bLong, Math\.ceil\(longPts\)\)/.test(svc));
ok('首轮按实测校准倍率，偏差大就重渲这一页',
  /pxPerPoint = observed/.test(svc) && /offBy > 0\.15/.test(svc));
ok('每次进程只打一行校准日志（换机型可查）', /\[PdfRender\] bitmap /.test(svc));

console.log('== 4.2 页缓存自愈 ==');
ok('LocalBookLoader 提供按源文件重建（同路径覆盖，不改库）',
  /static async rebuildPdfPages\(pdfPath: string\)/.test(loader));
ok('阅读页缺图时触发一次自愈', /rebuildPdfPages\(this\.bookUrl\)/.test(
  fs.readFileSync(path.join(E, 'pages/MangaReaderPage.ets'), 'utf8')));
ok('自愈只做一次（失败不反复重试）', /pdfRebuilt/.test(
  fs.readFileSync(path.join(E, 'pages/MangaReaderPage.ets'), 'utf8')));

console.log('== 5. 版权声明 ==');
ok('NOTICE 说明用系统 PDF Kit', /PDF 光栅化：使用鸿蒙系统 PDF Kit/.test(notice));
ok('NOTICE 说明不随应用分发、无新增义务',
  /是否随本工程分发/.test(notice) && /不打包其代码/.test(notice) && /无新增义务/.test(notice));
ok('NOTICE 更新 pdfium 结论为不需要', /已不需要/.test(notice));
ok('关于页登记 PDF 光栅化能力', /PDF 光栅化/.test(about));

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
if (fail > 0) process.exit(1);
