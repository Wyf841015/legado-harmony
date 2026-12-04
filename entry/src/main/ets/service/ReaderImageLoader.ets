/**
 * 正文图片加载器 —— 给阅读页的 `<img>` 段落取图（带书源请求头 + imageDecode 解密）。
 *
 * ## 为什么不能直接用 `Image(url)`
 *
 * 正文图片多数站点有防盗链：必须带 `Referer` / `Cookie` 才给图。
 * `Image(url)` 不能带自定义头，所以这里自己取字节：
 *   `HttpClient(带源头)` → `ImageDecode.evalDecode`（contentRule.imageDecode）→
 *   `image.createImageSource(bytes).createPixelMap()` → 交给 `Image(pixelMap)`。
 *
 * ## 缓存
 *
 * 阅读页一页可能好几张图，翻页来回切也会重复请求，所以：
 *   · `PixelMap` 按 URL 缓存，**上限 24 张**（超出按插入顺序丢最老的）；
 *   · 同一 URL 并发只发一次请求（`loading` 集合挡住）；
 *   · 失败的 URL 记住失败（`failed` 集合），同一次阅读会话内不再重试 ——
 *     避免死链每次翻页都卡一次超时。
 *
 * 解码后的 PixelMap 占内存不小，缓存容量刻意压得比较小；阅读场景翻回去的概率
 * 远低于视频/图库，宁可重取也不占内存。
 */

import { image } from '@kit.ImageKit';
import {
  HttpClient, HttpRequest, RequestMethod, StrResponse, DEFAULT_USER_AGENT
} from '../net/HttpClient';
import { BookSource } from '../core/BookSource';
import { ImageDecode } from '../rule/js/ImageDecode';
import { Codec } from '../utils/Codec';

export class ReaderImageLoader {
  private static readonly MAX_CACHE: number = 24;

  private static cache: Map<string, image.PixelMap> = new Map<string, image.PixelMap>();
  private static order: string[] = [];
  private static loading: Set<string> = new Set<string>();
  private static failed: Set<string> = new Set<string>();

  /** 已缓存（同步查询，渲染层用它决定是画图还是画占位） */
  static cached(url: string): image.PixelMap | undefined {
    return ReaderImageLoader.cache.get(url);
  }

  /** 是否已经是失败态（渲染层据此画"加载失败"，不再转圈） */
  static isFailed(url: string): boolean {
    return ReaderImageLoader.failed.has(url);
  }

  /** 是否正在加载（渲染层据此画进度占位） */
  static isLoading(url: string): boolean {
    return ReaderImageLoader.loading.has(url);
  }

  /**
   * 取图。命中缓存直接返回；并发同 URL 只会有一个请求真正发出。
   *
   * @param bookJson 图片解密脚本要用的 `book` 绑定（JSON）
   * @returns PixelMap；失败给 null（调用方画失败态，不重试）
   */
  static async load(url: string, source: BookSource | null,
    bookJson: string): Promise<image.PixelMap | null> {
    if (url.length === 0) {
      return null;
    }
    const hit: image.PixelMap | undefined = ReaderImageLoader.cache.get(url);
    if (hit !== undefined) {
      return hit;
    }
    if (ReaderImageLoader.failed.has(url)) {
      return null;
    }
    if (ReaderImageLoader.loading.has(url)) {
      // 已经在取：给个 null，UI 下一帧会因为 tick 变化重新查缓存
      return null;
    }
    // data: 内联图不用走网络
    const isInline: boolean = url.startsWith('data:');
    if (!isInline && !url.startsWith('http://') && !url.startsWith('https://')) {
      ReaderImageLoader.failed.add(url);
      return null;
    }

    ReaderImageLoader.loading.add(url);
    try {
      let bytes: Uint8Array;
      if (isInline) {
        bytes = ReaderImageLoader.inlineBytes(url);
      } else {
        const headers: Map<string, string> = source === null
          ? new Map<string, string>() : source.getHeaderMap(DEFAULT_USER_AGENT);
        const req: HttpRequest = new HttpRequest(url)
          .setMethod(RequestMethod.GET)
          .setTimeout(10000, 15000)
          .setRetry(0)
          .headerAll(headers);
        // HttpClient 统一 expectDataType=ARRAY_BUFFER，所以 bytes 一定有值
        const resp: StrResponse = await HttpClient.request(req);
        const raw: Uint8Array | undefined = resp.bytes;
        if (!resp.ok || raw === undefined || raw.length === 0) {
          ReaderImageLoader.failed.add(url);
          return null;
        }
        bytes = raw;
      }
      if (bytes.length === 0) {
        ReaderImageLoader.failed.add(url);
        return null;
      }
      // contentRule.imageDecode：站点把图片字节打乱时，用脚本还原（失败退回原字节）
      const decoded: Uint8Array | null = ImageDecode.evalDecode(source, false, url, bytes, bookJson);
      const useBytes: Uint8Array = decoded === null ? bytes : decoded;

      const pixelMap: image.PixelMap | null = await ReaderImageLoader.toPixelMap(useBytes);
      if (pixelMap === null) {
        ReaderImageLoader.failed.add(url);
        return null;
      }
      ReaderImageLoader.put(url, pixelMap);
      return pixelMap;
    } catch (raw) {
      ReaderImageLoader.failed.add(url);
      return null;
    } finally {
      ReaderImageLoader.loading.delete(url);
    }
  }

  /** 清空（退出阅读页时调用，避免带走整本书的图） */
  static clear(): void {
    // 逐张显式释放：PixelMap 是原生内存（一张大图几十 MB），只清 Map 等于只丢引用，
    // 要等 GC finalizer 才回收，大对象滞后明显。put() 的淘汰路径本来就是 release 的，
    // 这里原先漏了 —— 退出阅读页时最多会留下 24 张整图在那等回收。
    ReaderImageLoader.cache.forEach((pm: image.PixelMap): void => {
      try {
        pm.release();
      } catch (raw) {
        // release 失败不影响功能（可能已被淘汰路径释放过）
      }
    });
    ReaderImageLoader.cache.clear();
    ReaderImageLoader.order = [];
    ReaderImageLoader.loading.clear();
    ReaderImageLoader.failed.clear();
  }

  /** 换书时只清失败态（缓存图还是可以复用的） */
  static resetFailures(): void {
    ReaderImageLoader.failed.clear();
  }

  private static put(url: string, pixelMap: image.PixelMap): void {
    if (ReaderImageLoader.cache.has(url)) {
      return;
    }
    ReaderImageLoader.cache.set(url, pixelMap);
    ReaderImageLoader.order.push(url);
    while (ReaderImageLoader.order.length > ReaderImageLoader.MAX_CACHE) {
      const oldest: string = ReaderImageLoader.order.shift() as string;
      const evicted: image.PixelMap | undefined = ReaderImageLoader.cache.get(oldest);
      ReaderImageLoader.cache.delete(oldest);
      if (evicted !== undefined) {
        try {
          evicted.release();
        } catch (raw) {
          // release 失败不影响功能
        }
      }
    }
  }

  private static async toPixelMap(bytes: Uint8Array): Promise<image.PixelMap | null> {
    let source: image.ImageSource | null = null;
    try {
      source = image.createImageSource(bytes.buffer as ArrayBuffer);
      if (source === null || source === undefined) {
        return null;
      }
      const pixelMap: image.PixelMap = await source.createPixelMap();
      return pixelMap;
    } catch (raw) {
      return null;
    } finally {
      if (source !== null) {
        try {
          source.release();
        } catch (raw) {
          // 忽略
        }
      }
    }
  }

  /** `data:image/png;base64,xxx` → 字节 */
  private static inlineBytes(url: string): Uint8Array {
    const comma: number = url.indexOf(',');
    if (comma < 0) {
      return new Uint8Array(0);
    }
    const header: string = url.substring(0, comma).toLowerCase();
    if (header.indexOf('base64') < 0) {
      return new Uint8Array(0);
    }
    try {
      // ArkTS 没有 atob；用工程的 Codec 解 base64
      return Codec.base64DecodeBytes(url.substring(comma + 1));
    } catch (raw) {
      return new Uint8Array(0);
    }
  }
}
