/**
 * 扫码（上游 ui/qrcode/QrCodeActivity.kt + QrCodeFragment.kt）。
 *
 * 上游自己起 CameraScan Fragment + zxing 解码；鸿蒙这边系统提供了扫码页
 * （`@kit.ScanKit` 的 `scanBarcode.startScanForResult`），
 * 直接拉起系统扫码界面拿结果就行 —— 不用申请相机权限、不用自己写预览与解码。
 *
 * 与上游的差异（刻意）：
 *   · 上游还支持「从相册选图解码」，鸿蒙系统扫码页自带相册入口，不重复做
 *   · 上游扫完就 finish 并回传文本，这里同样只回传文本，解析交给 core/QrImport
 */
import { scanBarcode, scanCore } from '@kit.ScanKit';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';

/** 扫码结果 */
export class ScanOutcome {
  /** 是否拿到内容（用户取消为 false） */
  ok: boolean = false;
  /** 扫码文本 */
  text: string = '';
  /** 失败原因（用户取消时为空） */
  error: string = '';
  /** 是否用户主动取消（不当错误处理，不弹错） */
  cancelled: boolean = false;
}

/**
 * 拉起系统扫码页，只识别二维码。
 *
 * @param ctx UIAbilityContext（从页面的 getContext 取）
 */
export async function scanQrCode(ctx: common.Context): Promise<ScanOutcome> {
  const outcome: ScanOutcome = new ScanOutcome();
  try {
    const options: scanBarcode.ScanOptions = {
      // 只认二维码：书源/订阅源分享码都是 QR，限制类型能少走弯路
      scanTypes: [scanCore.ScanType.QR_CODE],
      enableMultiMode: false,
      enableAlbum: true
    };
    const result: scanBarcode.ScanResult = await scanBarcode.startScanForResult(ctx, options);
    const text: string = result.originalValue === undefined || result.originalValue === null
      ? '' : result.originalValue;
    outcome.ok = text.length > 0;
    outcome.text = text;
    if (!outcome.ok) {
      outcome.error = '没有扫描到内容';
    }
    return outcome;
  } catch (raw) {
    const err = raw as BusinessError;
    // 用户取消：各机型返回的 code 不完全一致，统一按取消处理（不弹错）
    const msg: string = err.message === undefined ? `${raw}` : err.message;
    const lower: string = msg.toLowerCase();
    const isCancel: boolean = lower.indexOf('cancel') >= 0 || err.code === 1000500002;
    // 设备不支持（非华为设备没有 ScanKit 服务 / 系统版本过低）：
    // 这种失败用户无法自己解决，要明确告诉他改用手动导入，而不是报个看不懂的错误码
    const unavailable: boolean = lower.indexOf('not supported') >= 0
      || lower.indexOf('not available') >= 0
      || lower.indexOf('systemcapability') >= 0
      || lower.indexOf('not installed') >= 0
      || err.code === 1000500001;
    outcome.ok = false;
    outcome.cancelled = isCancel;
    if (isCancel) {
      outcome.error = '';
    } else if (unavailable) {
      outcome.error = '当前设备不支持扫码，请点「导入」粘贴书源地址或 JSON';
    } else {
      outcome.error = `扫码失败：${msg}`;
    }
    return outcome;
  }
}
