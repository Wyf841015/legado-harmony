/**
 * PDF 渲染服务 —— 基于鸿蒙系统 PDF Kit（HMS）。
 *
 * 为什么不用 pdfium：本工程原先的 `PdfParser` 只能抽**文本层**和**内嵌图片流**，
 * 遇到两类文件就只剩空白：
 *   ① 扫描件（页面就是一整张位图）
 *   ② 文字被转曲的印刷稿（CorelDRAW/Illustrator 导出，内容流里没有 /Font，
 *      全是矢量描边路径，任何文本抽取器都拿不到字）
 * 这类文件必须**把页面光栅化**才能显示。鸿蒙系统自带的 PDF Kit 正好提供
 * `PdfPage.getAreaPixelMapWithOptions()`（可指定输出位图尺寸），因此无需引入
 * pdfium 这类需要 GN+ninja 交叉编译 + NAPI 桥接的第三方库。
 *
 * 许可证：PDF Kit 是鸿蒙系统能力（HMS），不随本工程分发，无新增许可证义务。
 * 能力缺失时（旧设备 / 非 HarmonyOS 设备）由调用方回退到文本层 + 内嵌图片通道。
 */
import { pdfService } from '@kit.PDFKit';
import { image } from '@kit.ImageKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { FileUtils } from '../utils/FileUtils';
import { Codec } from '../utils/Codec';

/** 系统能力名（canIUse 用） */
const PDF_SYSCAP: string = 'SystemCapability.OfficeService.PDFService.Core';
/** 渲染图片落盘目录名 */
const PDF_RENDER_DIR: string = 'pdf-render';
/**
 * 渲染输出单边上限（像素）。
 * 4096 是 GPU 纹理的常见上限，超过后 Image 组件解码失败会**显示空白**
 * （真机踩过：图确实生成了，但页面一片白）。超限时**等比缩放**，绝不裁切。
 */
const PDF_MAX_SIDE: number = 4096;
/** 区域渲染的 bitmap 单边上限（points 口径） */
const PDF_MAX_AREA_POINTS: number = 4096;
/** 小于这个字节数的 PNG 视为空白页（纯白图压缩率极高） */
const PDF_MIN_PNG_BYTES: number = 2048;

export class PdfRenderResult {
  /** 成功渲染出的图片路径（按页序） */
  paths: string[] = [];
  /** 页数 */
  pageCount: number = 0;
  /** 非空 = 整体失败 */
  error: string = '';
  warnings: string[] = [];
}

export class PdfRenderOptions {
  /** 输出目录（默认 <filesDir>/pdf-render/<md5>） */
  outDir: string = '';
  /** 区域渲染时的短边目标（points）；0 = 用页面原始尺寸（由系统按设备密度定像素） */
  width: number = 0;
  /** 只渲染前 N 页（0 = 全部） */
  maxPages: number = 0;
  /** 灰度渲染（省内存，扫描件够用） */
  gray: boolean = false;
  /** 画注释 */
  drawAnnotations: boolean = true;
}

export class PdfRenderService {
  /** 当前设备是否有 PDF 渲染能力 */
  static isSupported(): boolean {
    try {
      return canIUse(PDF_SYSCAP);
    } catch (e) {
      return false;
    }
  }

  static defaultOptions(pdfPath: string): PdfRenderOptions {
    const opts: PdfRenderOptions = new PdfRenderOptions();
    opts.outDir = FileUtils.getPath(FileUtils.filesDir(), [PDF_RENDER_DIR, Codec.md5(pdfPath)]);
    return opts;
  }

  /**
   * 把整本 PDF 逐页渲染成 PNG。
   * 单页失败只记 warning，不打断整本（个别畸形页不该毁掉整本书）。
   */
  static async renderAll(pdfPath: string, options: PdfRenderOptions | null): Promise<PdfRenderResult> {
    const opts: PdfRenderOptions = PdfRenderService.normalize(options, pdfPath);
    const result: PdfRenderResult = new PdfRenderResult();
    if (!PdfRenderService.isSupported()) {
      result.error = '当前设备没有 PDF 渲染能力（缺 ' + PDF_SYSCAP + '）';
      return result;
    }
    const doc: pdfService.PdfDocument = new pdfService.PdfDocument();
    let parsed: pdfService.ParseResult;
    try {
      parsed = doc.loadDocument(pdfPath);
    } catch (raw) {
      const e = raw as BusinessError;
      result.error = 'PDF 打开失败：' + (e.message ?? '未知错误');
      return result;
    }
    if (parsed !== pdfService.ParseResult.PARSE_SUCCESS) {
      result.error = 'PDF 解析失败（' + PdfRenderService.parseResultName(parsed)
        + '），文件可能加密或损坏';
      return result;
    }
    let pageCount: number = 0;
    try {
      pageCount = doc.getPageCount();
    } catch (raw) {
      result.error = '读取页数失败：' + (raw as Error).message;
      return result;
    }
    result.pageCount = pageCount;
    if (pageCount <= 0) {
      result.error = 'PDF 没有页面';
      return result;
    }
    if (!(await FileUtils.makeDirs(opts.outDir))) {
      result.error = '渲染目录创建失败：' + opts.outDir;
      return result;
    }
    const limit: number = opts.maxPages > 0 ? Math.min(opts.maxPages, pageCount) : pageCount;
    for (let i = 0; i < limit; i++) {
      const dest: string = await PdfRenderService.renderPage(doc, i, opts, result.warnings);
      if (dest.length > 0) {
        result.paths.push(dest);
      }
    }
    if (result.paths.length === 0) {
      result.error = '所有页面渲染失败（' + result.warnings.length + ' 条警告）';
    }
    return result;
  }

  /**
   * 渲染单页 → PNG 落盘。
   * 返回空串表示该页失败（原因写进 warnings）。
   */
  static async renderPage(doc: pdfService.PdfDocument, pageIndex: number,
    opts: PdfRenderOptions, warnings: string[]): Promise<string> {
    let page: pdfService.PdfPage | null = null;
    try {
      page = doc.getPage(pageIndex);
    } catch (raw) {
      if (warnings.length < 30) {
        warnings.push('第 ' + (pageIndex + 1) + ' 页打不开：' + (raw as Error).message);
      }
      return '';
    }
    if (page === null) {
      return '';
    }
    // ① 用无参 getPagePixelMap()：由系统渲染**完整页面**，不做区域裁剪。
    //    区域渲染（getAreaPixelMapWithOptions）虽然能指定输出尺寸，但 matrix 的
    //    区域边界要和页面实际范围严格对应，否则只渲出一部分 —— 真机症状就是
    //    「横向纵向都没渲全、原图被截断」。宁可要完整图，尺寸在下面自动降采样。
    let dest: string = await PdfRenderService.renderByPagePixelMap(page, pageIndex, opts, warnings);
    if (dest.length > 0) {
      return dest;
    }
    // ② 无参渲染失败时才退回区域渲染（此时 matrix 按 CropBox 精确算）
    dest = await PdfRenderService.renderByArea(page, pageIndex, opts, warnings);
    return dest;
  }

  /** 方案 A：无参整页渲染（getPagePixelMap） */
  private static async renderByPagePixelMap(page: pdfService.PdfPage, pageIndex: number,
    opts: PdfRenderOptions, warnings: string[]): Promise<string> {
    let pixelMap: image.PixelMap | null = null;
    try {
      pixelMap = page.getPagePixelMap();
    } catch (raw) {
      if (warnings.length < 30) {
        warnings.push('第 ' + (pageIndex + 1) + ' 页整页渲染失败：' + (raw as Error).message);
      }
      return '';
    }
    return await PdfRenderService.finishPage(pixelMap, pageIndex, opts, warnings);
  }

  /** 方案 B：按区域渲染（getAreaPixelMapWithOptions），尺寸保守 */
  private static async renderByArea(page: pdfService.PdfPage, pageIndex: number,
    opts: PdfRenderOptions, warnings: string[]): Promise<string> {
    let pw: number = 595;
    let ph: number = 842;
    try {
      pw = page.getWidth();
      ph = page.getHeight();
    } catch (e) {
      // 取不到就用 A4
    }
    if (pw <= 0 || ph <= 0) {
      pw = 595;
      ph = 842;
    }
    // bitmap 尺寸单位是 points：直接给页面原始尺寸（scale=1），由系统按设备密度
    // 决定实际像素。要更大就给 opts.width（按短边比例放大），并封顶防爆内存。
    const shortSide: number = Math.min(pw, ph);
    let scale: number = 1;
    if (opts.width > 0 && shortSide > 0) {
      scale = opts.width / shortSide;
    }
    let bw: number = Math.round(pw * scale);
    let bh: number = Math.round(ph * scale);
    // 单边封顶（points 口径，按 3 倍密度折算仍在安全区）
    const maxDim: number = Math.max(bw, bh);
    if (maxDim > PDF_MAX_AREA_POINTS) {
      const k: number = PDF_MAX_AREA_POINTS / maxDim;
      bw = Math.max(1, Math.round(bw * k));
      bh = Math.max(1, Math.round(bh * k));
    }
    let pixelMap: image.PixelMap | null = null;
    try {
      // ⚠️ PdfMatrix 是**渲染区域**（x/y 起点 + width/height 区域大小 + rotate），
      // 不是线性变换矩阵。`new` 完不赋值 → 区域宽高 0 → 全空白图。
      const matrix: pdfService.PdfMatrix = new pdfService.PdfMatrix();
      matrix.x = 0;
      matrix.y = 0;
      matrix.width = pw;
      matrix.height = ph;
      matrix.rotate = pdfService.RotationAngle.ANGLE_0;
      const pixelOptions: pdfService.PixelOptions = new pdfService.PixelOptions();
      pixelOptions.isGray = opts.gray;
      pixelOptions.drawAnnotations = opts.drawAnnotations;
      pixelOptions.isTransparent = false;
      pixelMap = page.getAreaPixelMapWithOptions(matrix, bw, bh, pixelOptions);
    } catch (raw) {
      if (warnings.length < 30) {
        warnings.push('第 ' + (pageIndex + 1) + ' 页区域渲染失败：' + (raw as Error).message);
      }
      return '';
    }
    return await PdfRenderService.finishPage(pixelMap, pageIndex, opts, warnings);
  }

  /** 统一收尾：尺寸校验 → 打包 PNG → 落盘 → 空白检测 */
  private static async finishPage(pixelMap: image.PixelMap | null, pageIndex: number,
    opts: PdfRenderOptions, warnings: string[]): Promise<string> {
    if (pixelMap === null) {
      return '';
    }
    let w: number = 0;
    let h: number = 0;
    try {
      const info: image.ImageInfo = await pixelMap.getImageInfo();
      w = info.size.width;
      h = info.size.height;
    } catch (e) {
      // 取不到就交给 packing 兜底
    }
    if (w > 0 && (w < 2 || h < 2)) {
      if (warnings.length < 30) {
        warnings.push('第 ' + (pageIndex + 1) + ' 页渲染尺寸异常（' + w + 'x' + h + '），已跳过');
      }
      PdfRenderService.safeRelease(pixelMap);
      return '';
    }
    // 尺寸自动收敛：超过单边上限就**按比例整体缩放**（scale 保比例，不裁切）。
    // 上限按设备能力取，不写死成某张图专用值。
    const longSide: number = Math.max(w, h);
    if (longSide > PDF_MAX_SIDE) {
      const k: number = PDF_MAX_SIDE / longSide;
      try {
        await pixelMap.scale(k, k);
        const scaled: image.ImageInfo = await pixelMap.getImageInfo();
        w = scaled.size.width;
        h = scaled.size.height;
        if (warnings.length < 5) {
          warnings.push('第 ' + (pageIndex + 1) + ' 页原图 ' + Math.round(longSide / k)
            + 'px 长边，已等比缩到 ' + w + 'x' + h);
        }
      } catch (e) {
        // 缩放失败就按原尺寸存，显示侧还有 sourceSize 兜底
      }
    }
    const dest: string = FileUtils.getPath(opts.outDir, ['page' + (pageIndex + 1) + '.png']);
    const ok: boolean = await PdfRenderService.savePng(pixelMap, dest);
    PdfRenderService.safeRelease(pixelMap);
    if (!ok) {
      if (warnings.length < 30) {
        warnings.push('第 ' + (pageIndex + 1) + ' 页写文件失败：' + dest);
      }
      return '';
    }
    const bytes: number = await FileUtils.getLength(dest);
    if (bytes < PDF_MIN_PNG_BYTES) {
      if (warnings.length < 30) {
        warnings.push('第 ' + (pageIndex + 1) + ' 页渲染结果是空白（PNG 仅 ' + bytes
          + ' 字节，' + w + 'x' + h + '），已跳过');
      }
      await FileUtils.deletePath(dest, true);
      return '';
    }
    return dest;
  }

  private static safeRelease(pixelMap: image.PixelMap): void {
    try {
      pixelMap.release();
    } catch (e) {
      // ignore
    }
  }

  /** PixelMap → PNG 文件 */
  private static async savePng(pixelMap: image.PixelMap, dest: string): Promise<boolean> {
    const packer: image.ImagePacker = image.createImagePacker();
    try {
      const buf: ArrayBuffer = await packer.packing(pixelMap, {
        format: 'image/png',
        quality: 100
      });
      return await FileUtils.writeBytes(dest, new Uint8Array(buf));
    } catch (raw) {
      return false;
    } finally {
      try {
        packer.release();
      } catch (e) {
        // ignore
      }
    }
  }

  private static normalize(options: PdfRenderOptions | null, pdfPath: string): PdfRenderOptions {
    const base: PdfRenderOptions = PdfRenderService.defaultOptions(pdfPath);
    if (options === null || options === undefined) {
      return base;
    }
    if (options.outDir.length > 0) {
      base.outDir = options.outDir;
    }
    if (options.width > 0) {
      base.width = options.width;
    }
    base.maxPages = options.maxPages;
    base.gray = options.gray;
    base.drawAnnotations = options.drawAnnotations !== false;
    return base;
  }

  private static parseResultName(r: pdfService.ParseResult): string {
    if (r === pdfService.ParseResult.PARSE_SUCCESS) {
      return '成功';
    }
    if (r === pdfService.ParseResult.PARSE_ERROR_PASSWORD) {
      return '需要密码';
    }
    if (r === pdfService.ParseResult.PARSE_ERROR_FORMAT) {
      return '格式错误';
    }
    return '错误码 ' + r;
  }
}
