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
/** 渲染时把页面**短边**撑到的像素数（长边等比）—— 按短边定尺才对超长横向页友好 */
const PDF_TARGET_SHORT_SIDE: number = 1600;
/** 单边尺寸上限，防超长页面吃爆内存 */
const PDF_MAX_DIMENSION: number = 12000;
/** 单页像素上限（宽×高） */
const PDF_MAX_PIXELS: number = 40000000;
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
  /** 短边目标像素；0 = 用内置默认（PDF_TARGET_SHORT_SIDE） */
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
    // 页面尺寸（pt）
    let pw: number = 595;
    let ph: number = 842;
    try {
      pw = page.getWidth();
      ph = page.getHeight();
    } catch (e) {
      // 取不到尺寸就用 A4 默认值
    }
    if (pw <= 0 || ph <= 0) {
      pw = 595;
      ph = 842;
    }
    // 按**短边**定尺：说明书这类超长横向页（如 6236x1133）若按宽度定尺，
    // 高度会被压成 200 多像素，内容小到看不见。
    const shortSide: number = Math.min(pw, ph);
    let scale: number = opts.width > 0
      ? opts.width / shortSide
      : PDF_TARGET_SHORT_SIDE / shortSide;
    let width: number = Math.max(1, Math.round(pw * scale));
    let height: number = Math.max(1, Math.round(ph * scale));
    // 单边上限 + 总像素上限
    const maxDim: number = Math.max(width, height);
    if (maxDim > PDF_MAX_DIMENSION) {
      const k: number = PDF_MAX_DIMENSION / maxDim;
      width = Math.max(1, Math.round(width * k));
      height = Math.max(1, Math.round(height * k));
    }
    if (width * height > PDF_MAX_PIXELS) {
      const k: number = Math.sqrt(PDF_MAX_PIXELS / (width * height));
      width = Math.max(1, Math.round(width * k));
      height = Math.max(1, Math.round(height * k));
    }
    let pixelMap: image.PixelMap | null = null;
    try {
      // ⚠️ PdfMatrix 是**渲染区域**（x/y 起点 + width/height 区域大小 + rotate），
      // 不是线性变换矩阵。`new` 完不赋值 → 区域宽高为 0 → 渲染出**全空白图**
      // （真机症状：漫画页显示「已缓存 1/1 页」但画面全白）。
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
      pixelMap = page.getAreaPixelMapWithOptions(matrix, width, height, pixelOptions);
    } catch (raw) {
      if (warnings.length < 30) {
        warnings.push('第 ' + (pageIndex + 1) + ' 页渲染失败：' + (raw as Error).message);
      }
      pixelMap = null;
    }
    // 兜底：区域渲染没拿到图时，用无参整页渲染（API 12 起就有，尺寸由系统定）
    if (pixelMap === null) {
      try {
        pixelMap = page.getPagePixelMap();
      } catch (raw) {
        if (warnings.length < 30) {
          warnings.push('第 ' + (pageIndex + 1) + ' 页整页渲染也失败：' + (raw as Error).message);
        }
        return '';
      }
    }
    if (pixelMap === null) {
      return '';
    }
    // 尺寸校验：0 尺寸或异常小的图必定是空白，直接判失败让上层走回退
    try {
      const info: image.ImageInfo = await pixelMap.getImageInfo();
      if (info.size.width < 2 || info.size.height < 2) {
        if (warnings.length < 30) {
          warnings.push('第 ' + (pageIndex + 1) + ' 页渲染尺寸异常（'
            + info.size.width + 'x' + info.size.height + '），已跳过');
        }
        pixelMap.release();
        return '';
      }
    } catch (e) {
      // 取不到信息就继续，交给 packing 失败兜底
    }
    const dest: string = FileUtils.getPath(opts.outDir, ['page' + (pageIndex + 1) + '.png']);
    const ok: boolean = await PdfRenderService.savePng(pixelMap, dest);
    try {
      pixelMap.release();
    } catch (e) {
      // release 失败不影响结果
    }
    if (!ok) {
      if (warnings.length < 30) {
        warnings.push('第 ' + (pageIndex + 1) + ' 页写文件失败：' + dest);
      }
      return '';
    }
    // 空白检测：纯白/纯透明页 PNG 压缩后极小（几十到几百字节）。
    // 真机踩过「已缓存 1/1 页但画面全白」，靠这一步把静默空白变成可见警告。
    const bytes: number = await FileUtils.getLength(dest);
    if (bytes < PDF_MIN_PNG_BYTES) {
      if (warnings.length < 30) {
        warnings.push('第 ' + (pageIndex + 1) + ' 页渲染结果是空白（PNG 仅 '
          + bytes + ' 字节），已跳过');
      }
      return '';
    }
    return dest;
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
