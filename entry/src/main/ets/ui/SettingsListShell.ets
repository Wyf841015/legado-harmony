/**
 * 通用设置列表壳。
 *
 * 用途：把 settings/SettingsPageDefs.ets 里的配置渲染成设置页，
 * 一处实现覆盖「其它 / 实验室 / 翻译 / 漫画 / 隐私 / 气泡 / 封面 / 下载缓存」等子页。
 *
 * 为什么用配置驱动：上游这 8 个子页是 8 份结构相同的 Composable（分组标题 + 开关/输入/跳转行），
 * 照抄会得到 8 份 300 行的复制品，改一个交互要改 8 处。这里把「形状」抽到本组件，
 * 「内容」留在配置里。
 *
 * 值的读写：utils/AppPrefs.ets，键即 SettingItem.key（前缀 setting.）。
 * 首屏一次性读出全部开关/文本值，交互时先改内存再落盘（写失败只提示，不阻塞 UI）。
 */
import { HIcon } from './HarmonyIcon';
import { router } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { ToastHelper } from './ToastHelper';
import { setCrashRecordingEnabled, SETTING_KEY_DISABLE_CRASH_REPORT } from '../service/CrashRecorder';
import { SettingsBridge } from '../utils/SettingsBridge';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_RADIUS_CARD, HMOS_FONT_TITLE_S, HMOS_FONT_CAPTION_M, HMOS_FONT_CAPTION_L,
  HMOS_FONT_BODY_M, HMOS_FONT_BODY_L, HMOS_TOUCH_TARGET_MIN, HMOS_RADIUS_BUTTON,
  HMOS_RADIUS_TAG
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens,
  switchSelectedColor,
  switchPointColor,
  switchStyleFor,
} from '../theme/ThemeTokens';
import { ResourceColorTokens } from '../theme/ResourceColorTokens';
import { AppPrefs } from '../utils/AppPrefs';
import { SettingItem, SettingGroup, SettingKind } from '../settings/SettingsPageDefs';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const CIRCLE_BTN_SIZE: number = 36;

function defaultColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

@Component
export struct SettingsListShell {
  /** 页面标题 */
  @Prop title: string = '';
  /** 分组配置 */
  groups: SettingGroup[] = [];

  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = defaultColors();

  /** 开关值（与 key 一一对应，用平行数组避免 Map 的观察问题） */
  @State private boolKeys: string[] = [];
  @State private boolValues: boolean[] = [];
  /** 文本值 */
  @State private textKeys: string[] = [];
  @State private textValues: string[] = [];

  aboutToAppear(): void {
    this.loadValues();
  }

  /** 展平所有 item */
  private flatten(): SettingItem[] {
    const out: SettingItem[] = [];
    for (let i = 0; i < this.groups.length; i++) {
      const g: SettingGroup = this.groups[i];
      for (let j = 0; j < g.items.length; j++) {
        out.push(g.items[j]);
      }
    }
    return out;
  }

  /** 从 preferences 读出全部值 */
  private loadValues(): void {
    const ctx = getContext(this) as common.UIAbilityContext;
    const flat: SettingItem[] = this.flatten();
    const bk: string[] = [];
    const bv: boolean[] = [];
    const tk: string[] = [];
    const tv: string[] = [];
    // 先把默认值填上（preferences 异步读取完成前也能正确显示）
    for (let i = 0; i < flat.length; i++) {
      const it: SettingItem = flat[i];
      if (it.kind === SettingKind.SWITCH && it.key.length > 0) {
        bk.push(it.key);
        bv.push(it.defaultBool);
      } else if (it.kind === SettingKind.TEXT && it.key.length > 0) {
        tk.push(it.key);
        tv.push(it.defaultValue);
      }
    }
    this.boolKeys = bk;
    this.boolValues = bv;
    this.textKeys = tk;
    this.textValues = tv;
    // 再异步覆盖成持久化值
    AppPrefs.getString(ctx, '__settings_loaded__', '').then((_: string): Promise<void> => {
      return this.loadAll(ctx, flat);
    }).catch((e: Error): void => {
      // preferences 打开失败：保持默认值，不阻塞页面（只在调试时打日志）
      console.warn(`[SettingsListShell] 读取设置失败: ${e.message}`);
    });
  }

  private async loadAll(ctx: common.UIAbilityContext, flat: SettingItem[]): Promise<void> {
    const bv: boolean[] = [];
    const tv: string[] = [];
    for (let i = 0; i < flat.length; i++) {
      const it: SettingItem = flat[i];
      if (it.kind === SettingKind.SWITCH && it.key.length > 0) {
        // boolean 用 1/0 存，避免 preferences 类型混用
        const n: number = await AppPrefs.getNumber(ctx, `${it.key}.b`, it.defaultBool ? 1 : 0);
        bv.push(n !== 0);
      } else if (it.kind === SettingKind.TEXT && it.key.length > 0) {
        tv.push(await AppPrefs.getString(ctx, it.key, it.defaultValue));
      }
    }
    this.boolValues = bv;
    this.textValues = tv;
  }

  /** 开关下标 */
  private boolIndex(key: string): number {
    for (let i = 0; i < this.boolKeys.length; i++) {
      if (this.boolKeys[i] === key) {
        return i;
      }
    }
    return -1;
  }

  /** 文本下标 */
  private textIndex(key: string): number {
    for (let i = 0; i < this.textKeys.length; i++) {
      if (this.textKeys[i] === key) {
        return i;
      }
    }
    return -1;
  }

  private boolOf(key: string, def: boolean): boolean {
    const i: number = this.boolIndex(key);
    return i >= 0 && i < this.boolValues.length ? this.boolValues[i] : def;
  }

  private textOf(key: string, def: string): string {
    const i: number = this.textIndex(key);
    return i >= 0 && i < this.textValues.length ? this.textValues[i] : def;
  }

  /** 写开关并落盘 */
  private setBool(key: string, value: boolean, def: boolean): void {
    const i: number = this.boolIndex(key);
    if (i < 0) {
      return;
    }
    const next: boolean[] = this.boolValues.slice();
    next[i] = value;
    this.boolValues = next;
    const ctx = getContext(this) as common.UIAbilityContext;
    const stored: string = value ? '1' : '0';
    // 先刷新同步读缓存并广播，保证运行时消费方立即拿到新值（不等异步落盘）
    SettingsBridge.notify(`${key}.b`, stored);
    AppPrefs.setNumber(ctx, `${key}.b`, value ? 1 : 0).catch((e: Error) => {
      ToastHelper.short(`保存失败：${e.message}`);
    });
    // 崩溃记录开关仍走原有 setter（它维护独立内存标志）
    if (key === SETTING_KEY_DISABLE_CRASH_REPORT) {
      setCrashRecordingEnabled(!value);
    }
  }

  /** 写文本并落盘 */
  private setText(key: string, value: string): void {
    const i: number = this.textIndex(key);
    if (i < 0) {
      return;
    }
    const next: string[] = this.textValues.slice();
    next[i] = value;
    this.textValues = next;
    const ctx = getContext(this) as common.UIAbilityContext;
    SettingsBridge.notify(key, value);
    AppPrefs.setString(ctx, key, value).catch((e: Error) => {
      ToastHelper.short(`保存失败：${e.message}`);
    });
  }

  build() {
    Column() {
      // 标题栏
      Row() {
        HIcon({ name: 'back', iconSize: 24, color: ResourceColorTokens.font_primary(this.colors) })
          .width(CIRCLE_BTN_SIZE)
          .height(CIRCLE_BTN_SIZE)
          .accessibilityDescription('返回')
          .onClick((): void => {
            router.back();
          })
          .hoverEffect(HoverEffect.Highlight)
        Text(this.title)
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .margin({ left: 4 })
        Blank()
      }
      .width('100%')
      .height(HMOS_TITLE_BAR_HEIGHT)
      .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE })
      .alignItems(VerticalAlign.Center)
      .backgroundColor(this.colors.surface)
      .systemMaterial(ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR))

      // 系统组件：List + ListItemGroup（分组标题吸顶、分隔线、滚动由框架实现）
      List() {
        ForEach(this.groups, (g: SettingGroup) => {
          ListItemGroup({ header: this.groupHeader(g) }) {
            ForEach(g.items, (it: SettingItem) => {
              ListItem() {
                this.itemRow(it)
              }
            }, (it: SettingItem) => `${g.title}|${it.label}`)
          }
          .divider({
            strokeWidth: 0.5,
            color: Md3ColorScheme.withAlpha(this.colors.onSurface, 0.08),
            startMargin: 12,
            endMargin: 12
          })
          .backgroundColor(this.colors.surfaceContainerLow)
          .borderRadius(HMOS_RADIUS_CARD)
          .margin({ bottom: HMOS_GAP_CARD })
        }, (g: SettingGroup) => g.title)

        ListItem() {
          Row()
            .width('100%')
            .height(HMOS_GAP_SECTION)
        }
        // 纯留白占位：不该出现在无障碍焦点序列里
        .accessibilityLevel('no')
      }
      .layoutWeight(1)
      .width('100%')
      .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, top: HMOS_GAP_CARD })
      .scrollBar(BarState.Off)
      .sticky(StickyStyle.Header)
      .edgeEffect(EdgeEffect.Spring)
      .align(Alignment.Top)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.colors.background)
  }

  /** 分组标题（系统 ListItemGroup 的 header） */
  @Builder
  groupHeader(g: SettingGroup) {
    Text(g.title)
      .fontSize(HMOS_FONT_CAPTION_L)
      .fontColor(this.colors.onSurfaceVariant)
      .width('100%')
      .padding({ left: HMOS_GAP_CARD, top: 8, bottom: 6 })
      .backgroundColor(this.colors.background)
  }

  /** 单行：按 kind 分发 */
  @Builder
  itemRow(it: SettingItem) {
    Column() {
      Row() {
        Column() {
          Row() {
            Text(it.label)
              .fontSize(HMOS_FONT_BODY_M)
              .fontColor(it.implemented ? this.colors.onSurface
                : Md3ColorScheme.withAlpha(this.colors.onSurface, 0.38))
              .layoutWeight(1)
            if (!it.implemented) {
              Text('待实现')
                .fontSize(10)
                .fontColor(this.colors.onSurfaceVariant)
                .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                .borderRadius(4)
                .backgroundColor(Md3ColorScheme.withAlpha(this.colors.onSurface, 0.08))
            }
          }
          .width('100%')
          if (it.subtitle.length > 0) {
            Text(it.subtitle)
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
              .margin({ top: 2 })
          }
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        // 右侧控件
        if (it.kind === SettingKind.SWITCH) {
          // 待实现的项不给拨：拨了也不会生效，那才是假设置
          Toggle({ type: ToggleType.Switch, isOn: this.boolOf(it.key, it.defaultBool) })
            .selectedColor(switchSelectedColor(this.colors))
            .switchPointColor(switchPointColor(this.colors))
            .switchStyle(switchStyleFor(this.colors))
            .enabled(it.implemented)
            .onChange((v: boolean): void => {
              if (!it.implemented) {
                ToastHelper.short('该设置项尚未实现');
                return;
              }
              this.setBool(it.key, v, it.defaultBool);
            })
        } else if (it.kind === SettingKind.NAV) {
          HIcon({ name: 'chevron_right', iconSize: 18, color: this.colors.onSurfaceVariant })
        } else if (it.kind === SettingKind.INFO) {
          Text('—')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
        }
      }
      .width('100%')
      .constraintSize({ minHeight: HMOS_TOUCH_TARGET_MIN })
      .alignItems(VerticalAlign.Center)
      .padding({ top: 6, bottom: 6 })
      .onClick((): void => {
        if (it.kind === SettingKind.NAV && it.route.length > 0) {
          router.pushUrl({ url: it.route }).catch((e: Error) => {
            ToastHelper.short(`打开失败：${e.message}`);
          });
        }
      })
      .hoverEffect(HoverEffect.Highlight)

      // 文本输入独占一行
      if (it.kind === SettingKind.TEXT) {
        TextInput({ text: this.textOf(it.key, it.defaultValue), placeholder: it.placeholder })
          .enabled(it.implemented)
          .height(HMOS_TOUCH_TARGET_MIN)
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurface)
          .placeholderColor(this.colors.onSurfaceVariant)
          .backgroundColor(this.colors.surfaceContainer)
          .borderRadius(HMOS_RADIUS_BUTTON)
          .width('100%')
          .margin({ bottom: 8 })
          .onChange((v: string): void => {
            if (!it.implemented) {
              ToastHelper.short('该设置项尚未实现');
              return;
            }
            this.setText(it.key, v);
          })
      }

    }
    .width('100%')
  }
}
