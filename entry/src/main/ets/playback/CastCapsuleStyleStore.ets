/**
 * 角色胶囊样式运行时（偏好前缀 cast.capsule.*）。
 *
 * 设置页只负责落偏好；朗读悬浮胶囊（AloudFloatBar / AloudFloatPage）读这里，
 * 通过 AppStorage 的 castCapsuleStyleVer 版本号感知设置页改动。
 */
import { common } from '@kit.AbilityKit';
import { AppPrefs } from '../utils/AppPrefs';

export const CAST_CAPSULE_STYLE_VERSION_KEY: string = 'castCapsuleStyleVer';
const P: string = 'cast.capsule.';

export class CastCapsuleStyleData {
  cornerRadius: number = 100;
  bgColor: number = 0;
  bgColorNight: number = 0;
  bgImage: string = '';
  bgImageNight: string = '';
  avatarRadius: number = 100;
  avatarScale: number = 100;
  avatarDx: number = 0;
  avatarDy: number = 0;
  showAvatar: boolean = true;
  showName: boolean = true;
  showPool: boolean = true;
}

export class CastCapsuleStyleStore {
  private static cache: CastCapsuleStyleData = new CastCapsuleStyleData();
  private static loaded: boolean = false;

  static async load(ctx: common.Context, force: boolean = false): Promise<CastCapsuleStyleData> {
    if (CastCapsuleStyleStore.loaded && !force) {
      return CastCapsuleStyleStore.cache;
    }
    const d = new CastCapsuleStyleData();
    d.cornerRadius = await AppPrefs.getNumber(ctx, `${P}cornerRadius`, 100);
    d.bgColor = await AppPrefs.getNumber(ctx, `${P}bgColor`, 0);
    d.bgColorNight = await AppPrefs.getNumber(ctx, `${P}bgColorNight`, 0);
    d.bgImage = await AppPrefs.getString(ctx, `${P}bgImage`, '');
    d.bgImageNight = await AppPrefs.getString(ctx, `${P}bgImageNight`, '');
    d.avatarRadius = await AppPrefs.getNumber(ctx, `${P}avatarRadius`, 100);
    d.avatarScale = await AppPrefs.getNumber(ctx, `${P}avatarScale`, 100);
    d.avatarDx = await AppPrefs.getNumber(ctx, `${P}avatarDx`, 0);
    d.avatarDy = await AppPrefs.getNumber(ctx, `${P}avatarDy`, 0);
    d.showAvatar = (await AppPrefs.getNumber(ctx, `${P}showAvatar.b`, 1)) !== 0;
    d.showName = (await AppPrefs.getNumber(ctx, `${P}showName.b`, 1)) !== 0;
    d.showPool = (await AppPrefs.getNumber(ctx, `${P}showPool.b`, 1)) !== 0;
    CastCapsuleStyleStore.cache = d;
    CastCapsuleStyleStore.loaded = true;
    return d;
  }

  static current(): CastCapsuleStyleData {
    return CastCapsuleStyleStore.cache;
  }

  /** 设置页保存后调用：版本号 +1，已挂载的胶囊收到 @Watch 后重新加载偏好 */
  static bump(): void {
    CastCapsuleStyleStore.loaded = false;
    const old: number = AppStorage.get<number>(CAST_CAPSULE_STYLE_VERSION_KEY) ?? 0;
    AppStorage.setOrCreate<number>(CAST_CAPSULE_STYLE_VERSION_KEY, old + 1);
  }
}
