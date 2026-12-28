/**
 * 封面相册运行时：把「默认封面相册」的图片缓存进内存，供书架/书封组件随机取图。
 *
 * 上游 BookCover.defaultDrawable 在没有书封时从选中的相册（浅色/深色两套）随机取一张。
 * 本工程相册页管理 cover_albums / cover_album_images，之前只存不用；这里把它接到
 * 封面占位链路：选相册 → 刷新缓存 → BookCoverView / 书架无封面时取一张。
 */
import { common } from '@kit.AbilityKit';
import { AppPrefs } from '../utils/AppPrefs';
import { DbProvider } from '../data/db/DbProvider';
import { CoverAlbumDao } from '../data/dao/CoverAlbumDao';
import { CoverAlbumImage } from '../core/CoverAlbum';
import { FileUtils } from '../utils/FileUtils';

/** 默认封面相册 id（'' = 不使用相册封面） */
export const PREF_SELECTED_COVER_ALBUM: string = 'setting.cover.selectedAlbumId';
export const COVER_ALBUM_VERSION_KEY: string = 'coverAlbumRuntimeVer';

export class CoverAlbumRuntime {
  private static albumId: string = '';
  private static images: CoverAlbumImage[] = [];
  private static loaded: boolean = false;
  private static loading: Promise<void> | null = null;

  /** 重新读偏好 + 相册图片（选相册/删图片/删相册后调用） */
  static async refresh(ctx: common.Context): Promise<void> {
    const albumId: string = await AppPrefs.getString(ctx, PREF_SELECTED_COVER_ALBUM, '');
    let list: CoverAlbumImage[] = [];
    if (albumId.length > 0) {
      try {
        const store = await DbProvider.awaitStore();
        list = await new CoverAlbumDao(store).images(albumId, null);
      } catch (e) {
        list = [];
      }
    }
    CoverAlbumRuntime.albumId = albumId;
    CoverAlbumRuntime.images = list;
    CoverAlbumRuntime.loaded = true;
    const oldVer: number = AppStorage.get<number>(COVER_ALBUM_VERSION_KEY) ?? 0;
    AppStorage.setOrCreate<number>(COVER_ALBUM_VERSION_KEY, oldVer + 1);
  }

  static ensureLoaded(ctx: common.Context): Promise<void> {
    if (CoverAlbumRuntime.loaded) {
      return Promise.resolve();
    }
    if (CoverAlbumRuntime.loading !== null) {
      return CoverAlbumRuntime.loading;
    }
    CoverAlbumRuntime.loading = CoverAlbumRuntime.refresh(ctx).finally((): void => {
      CoverAlbumRuntime.loading = null;
    });
    return CoverAlbumRuntime.loading;
  }

  /** 选择/清除默认封面相册并刷新缓存 */
  static async setSelectedAlbum(ctx: common.Context, albumId: string): Promise<void> {
    await AppPrefs.setString(ctx, PREF_SELECTED_COVER_ALBUM, albumId);
    await CoverAlbumRuntime.refresh(ctx);
  }

  static selectedAlbumId(): string {
    return CoverAlbumRuntime.albumId;
  }

  static hasImages(): boolean {
    return CoverAlbumRuntime.images.length > 0;
  }

  /**
   * 取一张默认封面（同一 seed 稳定；深色档优先深色图，缺失时退回全部）。
   * 返回 file:// 绝对路径；没有可用图返回空串。
   */
  static defaultCoverFor(seed: string, isDark: boolean): string {
    if (!CoverAlbumRuntime.loaded || CoverAlbumRuntime.images.length === 0) {
      return '';
    }
    const preferred: CoverAlbumImage[] = [];
    for (let i = 0; i < CoverAlbumRuntime.images.length; i++) {
      if (CoverAlbumRuntime.images[i].dark === isDark) {
        preferred.push(CoverAlbumRuntime.images[i]);
      }
    }
    const pool: CoverAlbumImage[] = preferred.length > 0 ? preferred : CoverAlbumRuntime.images;
    let hash: number = 0;
    const key: string = seed.length > 0 ? seed : 'default';
    for (let i = 0; i < key.length; i++) {
      hash = (hash * 31 + key.charCodeAt(i)) % 1000003;
    }
    const index: number = Math.abs(hash) % pool.length;
    const rel: string = pool[index].path;
    const root: string = FileUtils.filesDir();
    if (rel.length === 0 || root.length === 0) {
      return '';
    }
    return 'file://' + FileUtils.getPath(root, [rel]);
  }
}
