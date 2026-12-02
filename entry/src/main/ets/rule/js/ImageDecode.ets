/**
 * 图片字节二次解密（对应上游 `ImageUtils.decode` / `skipDecode`）。
 *
 * ## 上游语义
 *
 * ```kotlin
 * val bytes = source?.evalJS(ruleJs) {
 *     put("book", book); put("result", inputStream); put("src", src)
 * } as ByteArray
 * ```
 * `ruleJs` 取值：`BookSource.coverDecodeJs`（封面）/ `BookSource.getContentRule().imageDecode`（正文图）。
 * 脚本拿到原始字节，返回解密后的字节；解析失败返回 null，调用方退回原始字节
 * （上游 `runCatching{}.getOrNull()` 就是这个语义）。
 *
 * ## 与上游的唯一差异：字节怎么进/出 JS
 *
 * 上游把 `InputStream` / `ByteArray` 直接交给 JS（Rhino 能映射 Java 对象）。
 * 本工程的同步解释器只有字符串/数字/数组/对象几种值，所以这里约定：
 *   · **进**：`result` 绑定是原始字节的 **base64 字符串**（配套 `java.base64DecodeToByteArray` 可还原成数字数组）；
 *   · **出**：脚本返回 base64 字符串（也接受脚本里 `java.base64Encode(java.bytesToString(...))` 一类写法）。
 * 书源里现成的 `imageDecode` / `coverDecodeJs` 脚本多是「取密钥 → 按字节异或/解密 → 返回字节」，
 * 用 base64 中转不影响这类逻辑的表达能力，只是把 `result` 的取值方式变了。
 *
 * ## 为什么 imageDecode 目前没有调用点
 *
 * `ruleContent.imageDecode` 只在**正文里出现图片**时才有意义（上游正文是 WebView 渲染 HTML，
 * 有 `<img>`）。本工程正文是纯文本段落渲染（`Text` 组件逐段画），没有内嵌图片通道，
 * 所以 `imageDecode` 挂了也没有消费方 —— 这里只把**机制**做出来并接到真正的消费方
 * （封面 `coverDecodeJs`），等正文图片渲染落地时，`imageDecode` 直接复用同一个函数即可。
 */

import { BookSource } from '../../core/BookSource';
import { Codec } from '../../utils/Codec';
import { SHARED_JS_EVALUATOR } from './JsEvaluatorAdapter';

export class ImageDecode {
  /** 该源这一路图（封面 / 正文图）配的解密脚本；没配返回空串 */
  static ruleJsOf(source: BookSource | null, isCover: boolean): string {
    if (source === null) {
      return '';
    }
    const raw: string = isCover ? source.coverDecodeJs : source.getContentRule().imageDecode;
    return ImageDecode.stripJsPrefix(raw);
  }

  /** 是否完全不用解密（上游 skipDecode） */
  static skipDecode(source: BookSource | null, isCover: boolean): boolean {
    return ImageDecode.ruleJsOf(source, isCover).length === 0;
  }

  /**
   * 执行解密脚本。
   *
   * @param src 图片地址（脚本里 `src` 绑定）
   * @param bookJson 书信息 JSON（脚本里 `book` 绑定；传空串则不给这个绑定）
   * @returns 解密后的字节；没配脚本 / 脚本报错 / 返回空 → **null**（调用方用原始字节）
   */
  static evalDecode(source: BookSource | null, isCover: boolean, src: string, bytes: Uint8Array,
    bookJson: string = ''): Uint8Array | null {
    const script: string = ImageDecode.ruleJsOf(source, isCover);
    if (script.length === 0 || bytes.length === 0) {
      return null;
    }
    const bindings: Map<string, string> = new Map<string, string>();
    bindings.set('result', Codec.base64EncodeBytes(bytes));
    bindings.set('src', src);
    if (bookJson.length > 0) {
      bindings.set('book', bookJson);
    }
    let out: string = '';
    try {
      out = SHARED_JS_EVALUATOR.evalJs(script, bindings);
    } catch (raw) {
      return null;
    }
    const text: string = out.trim();
    if (text.length === 0) {
      return null;
    }
    try {
      const decoded: Uint8Array = Codec.base64DecodeBytes(text);
      return decoded.length > 0 ? decoded : null;
    } catch (raw) {
      return null;
    }
  }

  /**
   * 书源里的脚本可能带 `@js:` 前缀（正文规则那一套写法），也可能直接是裸脚本。
   * 只剥前缀，不动内容。
   */
  private static stripJsPrefix(raw: string): string {
    const text: string = raw.trim();
    if (text.startsWith('@js:')) {
      return text.substring(4).trim();
    }
    return text;
  }
}
