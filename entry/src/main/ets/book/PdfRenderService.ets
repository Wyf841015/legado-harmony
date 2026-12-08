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
/**
 * 区域渲染的 bitmap 单边上限（points 口径）。
 *
 * ⚠ 这个上限不能卡在 4096：getAreaPixelMapWithOptions 的 bw/bh 既决定输出像素、
 * 也决定**实际渲染的页面区域大小**。对 6236pt 宽的折叠说明书，bw 封顶到 4096
 * 就只画了页面左上 4096pt —— 右侧 2236pt 和底部内容直接丢失（真机实证：
 * 「高压危险警告标」文字被切、「INSTRUCTIONS 功能说明」只剩半截）。
 * 必须让 bw/bh 覆盖整个 CropBox，输出后再由 finishPage 等比缩到纹理上限内。
 */
const PDF_MAX_AREA_POINTS: number = 7000;
/** 小于这个字节数的 PNG 视为空白页（纯白图压缩率极高） */
const PDF_MIN_PNG_BYTES: number = 2048;
/**
 * bitmap 参数（points 口径）→ 输出像素 的初始猜测倍率。
 * 只用于第一次调用；渲染完会量实际像素回填 `pxPerPoint`，之后各页按实测倍率算，
 * 不依赖这个常量猜得准不准。
 */
const PDF_PX_PER_POINT_HINT: number = 2;
/**
 * 默认输出长边像素目标。
 * 屏宽 1260 px 的机器上 2600 px 已有约 2 倍放大余量；再高只涨内存与磁盘，
 * 而显示侧受 GPU 纹理 4096 上限约束，超过也不会更清晰。
 */
const PDF_TARGET_LONG_SIDE_PX: number = 2600;
/** 输出宽高比与页面区域偏差超过此比例 → 判定「渲染被截断」 */
const PDF_ASPECT_TOLERANCE: number = 0.05;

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
  /** 渲染输出长边像素目标；0 = 用默认（PDF_TARGET_LONG_SIDE_PX） */
  targetLongSidePx: number = 0;
  /** 只渲染前 N 页（0 = 全部） */
  maxPages: number = 0;
  /** 灰度渲染（省内存，扫描件够用） */
  gray: boolean = false;
  /** 画注释 */
  drawAnnotations: boolean = true;
}

/** 页面可见区域（PDF 用户单位 = points） */
class PdfRegion {
  x: number = 0;
  y: number = 0;
  width: number = 595;
  height: number = 842;
}

/** 一次区域渲染的结果（连同当时请求的 bitmap 长边，供校准倍率用） */
class PdfAreaRender {
  pixelMap: image.PixelMap | null = null;
  /** 本次请求的 bitmap 长边（points 口径） */
  bitmapLong: number = 0;
}

/** 位图像素尺寸 */
class PdfSize {
  width: number = 0;
  height: number = 0;
}

export class PdfRenderService {
  /** bitmap points → 输出像素 的倍率；首轮渲染后按实测值回填 */
  private static pxPerPoint: number = PDF_PX_PER_POINT_HINT;
  /** 是否已用实测值校准过 */
  private static pxPerPointCalibrated: boolean = false;
  /** 最近一次区域渲染失败的原因（用于拼装 warning） */
  private static lastAreaError: string = '未知原因';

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
    // ① 区域渲染是主路径：只有这条能**指定输出分辨率**，清晰度全靠它。
    //    区域必须取 CropBox（页面可见范围），不能想当然用 [0,0,getWidth,getHeight)：
    //    CropBox 带偏移或做过裁切时，那种写法会渲不全（真机症状：原图被截断）。
    //    渲染后还会校验宽高比，判到截断就自动回退 ②，不再靠人记着别踩。
    let dest: string = await PdfRenderService.renderByArea(page, pageIndex, opts, warnings);
    if (dest.length > 0) {
      return dest;
    }
    // ② 兜底：无参整页渲染。分辨率由系统决定（实测偏低，但不裁切），
    //    只用来保证「① 失败时至少能完整显示一页」。
    dest = await PdfRenderService.renderByPagePixelMap(page, pageIndex, opts, warnings);
    return dest;
  }

  /** 兜底路径：无参整页渲染（getPagePixelMap，尺寸由系统决定） */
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

  /**
   * 方案 A（主路径）：按区域渲染（getAreaPixelMapWithOptions）—— 唯一能指定输出尺寸的通道。
   *
   * 三件事必须一起做，缺一个就会退回「糊」或「截断」：
   *   ① 区域取 CropBox，不是 [0,0,页宽,页高]；
   *   ② bitmap 参数按目标像素反算，保证输出够大；
   *   ③ 出图后校验宽高比，判到截断就让它失败 → 上层回退无参整页渲染。
   */
  private static async renderByArea(page: pdfService.PdfPage, pageIndex: number,
    opts: PdfRenderOptions, warnings: string[]): Promise<string> {
    const region: PdfRegion = PdfRenderService.pageRegion(page);
    const targetPx: number = opts.targetLongSidePx > 0 ? opts.targetLongSidePx : PDF_TARGET_LONG_SIDE_PX;
    let area: PdfAreaRender | null =
      await PdfRenderService.renderRegionOnce(page, region, targetPx, opts);
    if (area === null || area.pixelMap === null) {
      if (warnings.length < 30) {
        warnings.push('第 ' + (pageIndex + 1) + ' 页区域渲染失败：' + PdfRenderService.lastAreaError);
      }
      return '';
    }
    let map: image.PixelMap = area.pixelMap;
    let bitmapLong: number = area.bitmapLong;
    // 倍率自校准：第一次拿到真实像素后回填，并在偏差过大时按实测倍率重渲这一页。
    // 这样不依赖 PDF_PX_PER_POINT_HINT 猜得准，换机型也自动适配。
    const first: PdfSize = await PdfRenderService.pixelSizeOf(map);
    if (first.width > 0 && !PdfRenderService.pxPerPointCalibrated) {
      const gotLong: number = Math.max(first.width, first.height);
      const observed: number = bitmapLong > 0 ? gotLong / bitmapLong : 0;
      if (observed > 0.2 && observed < 20) {
        PdfRenderService.pxPerPoint = observed;
        PdfRenderService.pxPerPointCalibrated = true;
        // 每次进程只打一行：换机型/换 ROM 后倍率变了，靠这行就能看出来
        console.info('[PdfRender] bitmap ' + bitmapLong + 'pt → ' + gotLong + 'px，倍率 '
          + observed.toFixed(3));
      }
      const offBy: number = observed > 0
        ? Math.abs(observed - PDF_PX_PER_POINT_HINT) / PDF_PX_PER_POINT_HINT : 1;
      if (offBy > 0.15) {
        PdfRenderService.safeRelease(map);
        const retry: PdfAreaRender | null =
          await PdfRenderService.renderRegionOnce(page, region, targetPx, opts);
        if (retry === null || retry.pixelMap === null) {
          return '';
        }
        map = retry.pixelMap;
      }
    }
    const pixelMap: image.PixelMap = map;
    // 截断自检：区域渲染最常见的失败形态是「只渲出一部分」，宽高比会明显偏离。
    const size: PdfSize = await PdfRenderService.pixelSizeOf(pixelMap);
    if (!PdfRenderService.aspectOk(size, region)) {
      if (warnings.length < 30) {
        warnings.push('第 ' + (pageIndex + 1) + ' 页区域渲染宽高比异常（疑似截断），改用整页渲染');
      }
      PdfRenderService.safeRelease(pixelMap);
      return '';
    }
    return await PdfRenderService.finishPage(pixelMap, pageIndex, opts, warnings);
  }

  /** 区域渲染一次：把「目标像素」反算成 bitmap 参数（points 口径） */
  private static async renderRegionOnce(page: pdfService.PdfPage, region: PdfRegion,
    targetPx: number, opts: PdfRenderOptions): Promise<PdfAreaRender | null> {
    const longPts: number = Math.max(region.width, region.height);
    if (longPts <= 0) {
      PdfRenderService.lastAreaError = '页面区域尺寸无效';
      return null;
    }
    // bitmap 单位是 points，系统再折算成像素 → 先按当前倍率反算，且**不低于原页面尺寸**
    // （低分辨率文件渲染成更低分辨率只会更糊），再按单边上限封顶防爆内存。
    let bLong: number = Math.round(targetPx / PdfRenderService.pxPerPoint);
    bLong = Math.max(bLong, Math.ceil(longPts));
    bLong = Math.min(bLong, PDF_MAX_AREA_POINTS);
    const k: number = bLong / longPts;
    const bw: number = Math.max(1, Math.round(region.width * k));
    const bh: number = Math.max(1, Math.round(region.height * k));
    // ⚠️ PdfMatrix 是**渲染区域**（x/y 起点 + width/height 区域大小 + rotate），
    // 不是线性变换矩阵。`new` 完不赋值 → 区域宽高 0 → 全空白图。
    const matrix: pdfService.PdfMatrix = new pdfService.PdfMatrix();
    matrix.x = region.x;
    matrix.y = region.y;
    matrix.width = region.width;
    matrix.height = region.height;
    matrix.rotate = pdfService.RotationAngle.ANGLE_0;
    const pixelOptions: pdfService.PixelOptions = new pdfService.PixelOptions();
    pixelOptions.isGray = opts.gray;
    pixelOptions.drawAnnotations = opts.drawAnnotations;
    pixelOptions.isTransparent = false;
    const out: PdfAreaRender = new PdfAreaRender();
    out.bitmapLong = bLong;
    try {
      out.pixelMap = page.getAreaPixelMapWithOptions(matrix, bw, bh, pixelOptions);
    } catch (raw) {
      PdfRenderService.lastAreaError = (raw as Error).message;
      return null;
    }
    if (out.pixelMap === null) {
      PdfRenderService.lastAreaError = '返回空位图';
      return null;
    }
    return out;
  }

  /** 页面可见区域：优先 CropBox（含偏移），取不到才退回整页范围 */
  private static pageRegion(page: pdfService.PdfPage): PdfRegion {
    const out: PdfRegion = new PdfRegion();
    try {
      const rect: pdfService.PdfRect = page.getBox(pdfService.BoxType.BOX_CROP);
      const w: number = rect.right - rect.left;
      const h: number = rect.top - rect.bottom;
      if (w > 0 && h > 0) {
        out.x = rect.left;
        out.y = rect.bottom;
        out.width = w;
        out.height = h;
        return out;
      }
    } catch (e) {
      // 落到下面用整页范围
    }
    let pw: number = 595;
    let ph: number = 842;
    try {
      const vw: number = page.getWidth();
      const vh: number = page.getHeight();
      if (vw > 0 && vh > 0) {
        pw = vw;
        ph = vh;
      }
    } catch (e) {
      // 用 A4 兜底
    }
    out.x = 0;
    out.y = 0;
    out.width = pw;
    out.height = ph;
    return out;
  }

  private static async pixelSizeOf(pixelMap: image.PixelMap): Promise<PdfSize> {
    const out: PdfSize = new PdfSize();
    try {
      const info: image.ImageInfo = await pixelMap.getImageInfo();
      out.width = info.size.width;
      out.height = info.size.height;
    } catch (e) {
      // 取不到就留 0，调用方按「未知」处理
    }
    return out;
  }

  /** 出图宽高比是否与页面区域一致（不一致 = 渲染被截断/旋转） */
  private static aspectOk(size: PdfSize, region: PdfRegion): boolean {
    if (region.width <= 0 || region.height <= 0 || size.width <= 0 || size.height <= 0) {
      return true;
    }
    const want: number = region.width / region.height;
    const got: number = size.width / size.height;
    if (want <= 0) {
      return true;
    }
    // 允许 90° 旋转（比例取倒数），只有两者都对不上才是截断
    const diffDirect: number = Math.abs(got - want) / want;
    const wantInv: number = 1 / want;
    const diffRotated: number = Math.abs(got - wantInv) / wantInv;
    return Math.min(diffDirect, diffRotated) <= PDF_ASPECT_TOLERANCE;
  }

  /** 方案 B（兜底）：无参整页渲染（getPagePixelMap） */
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
    if (options.targetLongSidePx > 0) {
      base.targetLongSidePx = options.targetLongSidePx;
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
