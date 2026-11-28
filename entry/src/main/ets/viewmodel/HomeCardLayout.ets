/**
 * 首页组件布局（卡片显隐 + 排序）。
 *
 * 上游：ui/main/home 的「首页组件管理」—— 用户能隐藏不关心的卡片、调整卡片顺序，
 * 结果持久化，下次进首页按保存顺序渲染。
 *
 * 本工程卡片固定 4 块（最近阅读 / 阅读统计 / 今日目标 / 备份），
 * 布局用一条字符串存 preferences：`顺序|显隐`，例如 `0,2,1,3|1011`。
 *   · 顺序：卡片 id 的排列（逗号分隔）
 *   · 显隐：与**顺序同位**的 0/1 串（'1' = 显示）
 *
 * 解析一律做防御：非法/缺项/长度不符都回落到默认布局，不让脏数据把首页搞空。
 */
import { common } from '@kit.AbilityKit';
import { AppPrefs } from '../utils/AppPrefs';

/** 卡片 id（与 HomePage 的 @Builder 一一对应） */
export enum HomeCardId {
  /** 最近阅读 */
  RECENT = 0,
  /** 阅读统计（累计本数 / 时长） */
  STATS = 1,
  /** 今日阅读目标 */
  GOAL = 2,
  /** WebDAV 备份 */
  BACKUP = 3,
}

/** 卡片总数 */
export const HOME_CARD_COUNT: number = 4;

/** preferences key */
export const HOME_LAYOUT_KEY: string = 'homeCardLayout';

/** 卡片标题（管理面板显示） */
export const HOME_CARD_TITLES: string[] = ['最近阅读', '阅读统计', '今日目标', '备份'];

/** 默认布局：全显示、默认顺序 */
export function defaultHomeLayout(): HomeCardLayout {
  return new HomeCardLayout([0, 1, 2, 3], [true, true, true, true]);
}

export class HomeCardLayout {
  /** 卡片顺序 */
  order: number[] = [];
  /** 与 order 同位的显隐 */
  visible: boolean[] = [];

  constructor(order: number[] = [0, 1, 2, 3],
    visible: boolean[] = [true, true, true, true]) {
    this.order = order;
    this.visible = visible;
  }

  /** 序列化 */
  encode(): string {
    const flags: string[] = [];
    for (let i = 0; i < this.visible.length; i++) {
      flags.push(this.visible[i] ? '1' : '0');
    }
    return `${this.order.join(',')}|${flags.join('')}`;
  }

  /** 反序列化（脏数据回落默认） */
  static decode(text: string): HomeCardLayout {
    const fallback: HomeCardLayout = defaultHomeLayout();
    if (text.length === 0) {
      return fallback;
    }
    const parts: string[] = text.split('|');
    if (parts.length !== 2) {
      return fallback;
    }
    const order: number[] = [];
    const seen: Set<number> = new Set<number>();
    const rawOrder: string[] = parts[0].split(',');
    for (let i = 0; i < rawOrder.length; i++) {
      const n: number = Number(rawOrder[i]);
      if (!Number.isInteger(n) || n < 0 || n >= HOME_CARD_COUNT || seen.has(n)) {
        continue;
      }
      seen.add(n);
      order.push(n);
    }
    // 缺的卡片按默认顺序补齐（老版本加卡片时也不会丢）
    for (let id = 0; id < HOME_CARD_COUNT; id++) {
      if (!seen.has(id)) {
        order.push(id);
        seen.add(id);
      }
    }
    const flags: string = parts[1];
    const visible: boolean[] = [];
    for (let i = 0; i < order.length; i++) {
      visible.push(i < flags.length ? flags.charAt(i) !== '0' : true);
    }
    return new HomeCardLayout(order, visible);
  }

  /** 该卡片当前是否显示 */
  isVisible(id: number): boolean {
    for (let i = 0; i < this.order.length; i++) {
      if (this.order[i] === id) {
        return i < this.visible.length ? this.visible[i] : true;
      }
    }
    return true;
  }

  /** 设置显隐 */
  setVisible(id: number, value: boolean): void {
    for (let i = 0; i < this.order.length; i++) {
      if (this.order[i] === id) {
        this.visible[i] = value;
        return;
      }
    }
  }

  /** 上移一位（返回是否变化） */
  moveUp(id: number): boolean {
    const idx: number = this.order.indexOf(id);
    if (idx <= 0) {
      return false;
    }
    this.swap(idx, idx - 1);
    return true;
  }

  /** 下移一位 */
  moveDown(id: number): boolean {
    const idx: number = this.order.indexOf(id);
    if (idx < 0 || idx >= this.order.length - 1) {
      return false;
    }
    this.swap(idx, idx + 1);
    return true;
  }

  private swap(a: number, b: number): void {
    const o: number = this.order[a];
    this.order[a] = this.order[b];
    this.order[b] = o;
    const v: boolean = this.visible[a];
    this.visible[a] = this.visible[b];
    this.visible[b] = v;
  }

  /** 复制（面板里改草稿、确认才落盘） */
  clone(): HomeCardLayout {
    return new HomeCardLayout(this.order.slice(0), this.visible.slice(0));
  }
}

/** 读布局；失败回落默认 */
export async function loadHomeLayout(ctx: common.Context): Promise<HomeCardLayout> {
  try {
    const text: string = await AppPrefs.getString(ctx, HOME_LAYOUT_KEY, '');
    return HomeCardLayout.decode(text);
  } catch (e) {
    return defaultHomeLayout();
  }
}

/** 存布局；失败只记日志（不影响首页渲染） */
export async function saveHomeLayout(ctx: common.Context, layout: HomeCardLayout): Promise<boolean> {
  try {
    await AppPrefs.setString(ctx, HOME_LAYOUT_KEY, layout.encode());
    return true;
  } catch (e) {
    console.warn('[HomeCardLayout] 保存失败: ' + `${e}`);
    return false;
  }
}
