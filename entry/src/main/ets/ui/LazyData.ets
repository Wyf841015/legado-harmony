/**
 * 通用 LazyForEach 数据源。
 *
 * 为什么需要：`ForEach` 会把集合里每一项**一次性**建成节点，几百上千条时首帧卡、
 * 内存高（官方 List 规范要求长列表用 LazyForEach，只建可视区 + 少量缓冲）。
 *
 * 用这个而不是每页各写一个 DataSource：项目里已有 `ShelfBookDataSource` 和
 * `SearchResultDataSource` 两套几乎一样的实现，再复制十几个只会越来越难维护。
 *
 * 用法：
 *   private source: ArrayDataSource<SourceRow> = new ArrayDataSource<SourceRow>();
 *   // 数据变化后（排序/过滤/刷新）：
 *   this.source.setItems(this.vm.rows);
 *   // 列表里：
 *   LazyForEach(this.source, (row: SourceRow) => { ListItem() { ... } }, (row: SourceRow) => row.id)
 *
 * 注意事项（都踩过）：
 *   · **key 生成函数必须稳定**：用数组下标当 key 会让滚动中复用错节点
 *   · 数据收缩的同一帧，框架可能仍按旧索引来取 → `getData` 越界要返回空对象而不是 undefined
 *   · `setItems` 会整体重载；只想改一行用 `notifyItemChanged(index)`（避免整表重建丢滚动位置）
 */

/** LazyForEach 需要的监听器形状（与 ArkUI IDataSource 的结构一致） */
export interface ArrayDataChangeListener {
  onDataReloaded(): void;

  onDataAdd(index: number): void;

  onDataMove(from: number, to: number): void;

  onDataDelete(index: number): void;

  onDataChange(index: number): void;
}

/** 数据源需要满足的形状（结构匹配 ArkUI 的 IDataSource） */
export interface ArrayIDataSource<T> {
  totalCount(): number;

  getData(index: number): T;

  registerDataChangeListener(listener: ArrayDataChangeListener): void;

  unregisterDataChangeListener(listener: ArrayDataChangeListener): void;
}

/**
 * 包住一个数组的通用数据源。
 *
 * @typeParam T 列表项类型；`empty()` 用于越界兜底，必须能安全构造
 */
export class ArrayDataSource<T> implements ArrayIDataSource<T> {
  private items: T[] = [];
  private listeners: ArrayDataChangeListener[] = [];
  /** 越界时返回的占位对象工厂（不传则返回 undefined，页面需自行判空） */
  private fallback: (() => T) | null = null;

  constructor(items: T[] = [], fallback: (() => T) | null = null) {
    this.items = items;
    this.fallback = fallback;
  }

  /** 设置越界兜底工厂（页面在 aboutToAppear 里给，避免 getData 返回 undefined） */
  setFallback(factory: () => T): void {
    this.fallback = factory;
  }

  totalCount(): number {
    return this.items.length;
  }

  getData(index: number): T {
    if (index >= 0 && index < this.items.length) {
      return this.items[index];
    }
    if (this.fallback !== null) {
      return this.fallback();
    }
    return this.items[this.items.length - 1];
  }

  registerDataChangeListener(listener: ArrayDataChangeListener): void {
    if (this.listeners.indexOf(listener) >= 0) {
      return;
    }
    this.listeners.push(listener);
  }

  unregisterDataChangeListener(listener: ArrayDataChangeListener): void {
    const index: number = this.listeners.indexOf(listener);
    if (index >= 0) {
      this.listeners.splice(index, 1);
    }
  }

  /** 当前监听器数量（测试用：确认页面卸载后不泄漏） */
  listenerCount(): number {
    return this.listeners.length;
  }

  /** 只读快照 */
  snapshot(): T[] {
    return this.items.slice();
  }

  /**
   * 整体替换（排序 / 过滤 / 刷新后走这条）。
   * 内部先比长度与逐项引用，完全一致时**不派发**，避免定时刷新把滚动位置冲掉。
   */
  setItems(items: T[]): void {
    if (this.sameAs(items)) {
      return;
    }
    this.items = items;
    for (const listener of this.listeners) {
      listener.onDataReloaded();
    }
  }

  /** 强制重载（内容变了但引用数组被原地改动过时用） */
  reload(): void {
    for (const listener of this.listeners) {
      listener.onDataReloaded();
    }
  }

  /**
   * 替换单行数据并刷新（勾选/开关/权重这类「原地改一格」的场景）。
   *
   * 必须走这个而不是「改 vm 里的对象 + notifyItemChanged」：数据源内部存的是
   * 数组引用，VM 换掉数组元素后 rowSource.items[index] 仍是旧对象，
   * onDataChange 触发后 LazyForEach 的 getData 拿到的还是旧值 —— 界面看着没反应。
   */
  replaceItem(index: number, item: T): void {
    if (index < 0 || index >= this.items.length) {
      return;
    }
    const next: T[] = this.items.slice();
    next[index] = item;
    this.items = next;
    for (const listener of this.listeners) {
      listener.onDataChange(index);
    }
  }

  /** 单行刷新（仅当 items 内部对象已被原地修改过时才够用；一般应用 replaceItem） */
  notifyItemChanged(index: number): void {
    if (index < 0 || index >= this.items.length) {
      return;
    }
    for (const listener of this.listeners) {
      listener.onDataChange(index);
    }
  }

  private sameAs(items: T[]): boolean {
    if (items.length !== this.items.length) {
      return false;
    }
    for (let i = 0; i < items.length; i++) {
      if (items[i] !== this.items[i]) {
        return false;
      }
    }
    return true;
  }
}
