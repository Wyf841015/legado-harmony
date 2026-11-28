/**
 * 分组管理逻辑（书架 → 分组管理页）。纯 relationalStore 读写，不放 UI 逻辑。
 * 上游：BookGroup.kt / BookshelfOverlay.GroupManageSheet（GPL-3.0）。
 *
 * 约定：groupId < 0 是内置虚拟分组（只读）；自定义分组 groupId >= 1，
 * 新建时取现有最大值 + 1。删除分组只删 book_groups 行，不删书籍。
 *
 * ⚠️ 全部用 executeSql/querySql 原生 SQL（工程标准，见 SmallRuleDaos）：
 * `order` 是 SQL 保留字，必须带反引号；ValuesBucket/RdbPredicates 方式会
 * 「SQLite: Generic error: Insert failed」（真机实测新建分组失败）。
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
    // 用 CASE 把内置（groupId<0）排前面，再按 order；反引号包 order
    const sql: string = `select groupId, groupName, \`order\` from ${TABLE_BOOK_GROUP} ` +
      `order by case when groupId < 0 then 0 else 1 end, \`order\` asc`;
    const cursor: relationalStore.ResultSet = await this.store.querySql(sql, []);
    const out: GroupRow[] = [];
    try {
      while (cursor.goToNextRow()) {
        const id: number = cursor.getLong(cursor.getColumnIndex('groupId'));
        const name: string = cursor.getString(cursor.getColumnIndex('groupName'));
        const orderIdx: number = cursor.getColumnIndex('order');
        const order: number = orderIdx >= 0 ? cursor.getLong(orderIdx) : 0;
        out.push(new GroupRow(id, name, order, id < 0));
      }
    } finally {
      cursor.close();
    }
    return out;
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
    // 原生 SQL + ? 占位符；所有 NOT NULL 列显式给值
    const sql: string = `insert into ${TABLE_BOOK_GROUP} ` +
      `(groupId, groupName, cover, \`order\`, enableRefresh, \`show\`, bookSort, isPrivate) ` +
      `values (?, ?, ?, ?, ?, ?, ?, ?)`;
    const args: Array<relationalStore.ValueType> =
      [newId, trimmed, '', newId, 1, 1, -1, 0];
    try {
      await this.store.executeSql(sql, args);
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
    const sql: string = `update ${TABLE_BOOK_GROUP} set groupName = ? where groupId = ?`;
    try {
      await this.store.executeSql(sql, [trimmed, id]);
    } catch (e) {
      throw new Error('重命名失败：' + GroupManager.reasonOf(e as ESObject));
    }
  }

  /** 删除（仅自定义分组；书籍不动） */
  async remove(id: number): Promise<void> {
    if (id < 0) {
      throw new Error('内置分组不可删除');
    }
    const sql: string = `delete from ${TABLE_BOOK_GROUP} where groupId = ?`;
    try {
      await this.store.executeSql(sql, [id]);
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
