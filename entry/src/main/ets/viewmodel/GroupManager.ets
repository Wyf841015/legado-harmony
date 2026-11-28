/**
 * 分组管理逻辑（书架 → 分组管理页）。纯 relationalStore 读写，不放 UI 逻辑。
 * 上游：BookGroup.kt / BookshelfOverlay.GroupManageSheet（GPL-3.0）。
 *
 * 约定：groupId < 0 是内置虚拟分组（只读）；自定义分组 groupId >= 1，
 * 新建时取现有最大值 + 1。删除分组只删 book_groups 行，不删书籍。
 */
import { relationalStore } from '@kit.ArkData';
import { TABLE_BOOK_GROUP } from '../data/db/Schema';

/** 页面展示用分组行 */
export class GroupRow {
  groupId: number = 0;
  groupName: string = '';
  order: number = 0;
  isBuiltIn: boolean = false;

  constructor(groupId: number, groupName: string, order: number, isBuiltIn: boolean) {
    this.groupId = groupId;
    this.groupName = groupName;
    this.order = order;
    this.isBuiltIn = isBuiltIn;
  }
}

export class GroupManager {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  private static reasonOf(raw: ESObject): string {
    if (raw !== null && raw !== undefined && raw.message !== undefined) {
      return String(raw.message);
    }
    return String(raw);
  }

  /** 列出全部分组，内置在前（按 order），自定义在后 */
  async list(): Promise<GroupRow[]> {
    const predicates: relationalStore.RdbPredicates =
      new relationalStore.RdbPredicates(TABLE_BOOK_GROUP);
    predicates.orderByAsc('`order`');
    const cursor: relationalStore.ResultSet = await this.store.query(predicates,
      ['groupId', 'groupName', 'order']);
    const builtIn: GroupRow[] = [];
    const custom: GroupRow[] = [];
    try {
      while (cursor.goToNextRow()) {
        const id: number = cursor.getLong(cursor.getColumnIndex('groupId'));
        const name: string = cursor.getString(cursor.getColumnIndex('groupName'));
        const orderIdx: number = cursor.getColumnIndex('order');
        const order: number = orderIdx >= 0 ? cursor.getLong(orderIdx) : 0;
        const row: GroupRow = new GroupRow(id, name, order, id < 0);
        if (id < 0) {
          builtIn.push(row);
        } else {
          custom.push(row);
        }
      }
    } finally {
      cursor.close();
    }
    return builtIn.concat(custom);
  }

  /** 新建自定义分组：groupId = max(现有自定义 id) + 1 */
  async add(name: string): Promise<number> {
    const trimmed: string = name.trim();
    if (trimmed.length === 0) {
      throw new Error('分组名不能为空');
    }
    const rows: GroupRow[] = await this.list();
    let maxId: number = 0;
    for (let i = 0; i < rows.length; i++) {
      if (!rows[i].isBuiltIn && rows[i].groupId > maxId) {
        maxId = rows[i].groupId;
      }
    }
    const newId: number = maxId + 1;
    const values: relationalStore.ValuesBucket = {
      'groupId': newId,
      'groupName': trimmed,
      'order': newId,
      'enableRefresh': 1,
      'show': 1,
      'bookSort': -1
    };
    try {
      await this.store.insert(TABLE_BOOK_GROUP, values);
    } catch (e) {
      throw new Error('新建分组失败：' + GroupManager.reasonOf(e as ESObject));
    }
    return newId;
  }

  /** 重命名（仅自定义分组） */
  async rename(id: number, name: string): Promise<void> {
    if (id < 0) {
      throw new Error('内置分组不可改名');
    }
    const trimmed: string = name.trim();
    if (trimmed.length === 0) {
      throw new Error('分组名不能为空');
    }
    const values: relationalStore.ValuesBucket = { 'groupName': trimmed };
    const predicates: relationalStore.RdbPredicates =
      new relationalStore.RdbPredicates(TABLE_BOOK_GROUP).equalTo('groupId', id);
    try {
      await this.store.update(values, predicates);
    } catch (e) {
      throw new Error('重命名失败：' + GroupManager.reasonOf(e as ESObject));
    }
  }

  /** 删除（仅自定义分组；书籍不动） */
  async remove(id: number): Promise<void> {
    if (id < 0) {
      throw new Error('内置分组不可删除');
    }
    const predicates: relationalStore.RdbPredicates =
      new relationalStore.RdbPredicates(TABLE_BOOK_GROUP).equalTo('groupId', id);
    try {
      await this.store.delete(predicates);
    } catch (e) {
      throw new Error('删除分组失败：' + GroupManager.reasonOf(e as ESObject));
    }
  }

  /** 纯函数：计算下一个 groupId（供测试，不碰 DB） */
  static nextIdOf(rows: GroupRow[]): number {
    let maxId: number = 0;
    for (let i = 0; i < rows.length; i++) {
      if (!rows[i].isBuiltIn && rows[i].groupId > maxId) {
        maxId = rows[i].groupId;
      }
    }
    return maxId + 1;
  }
}
