/**
 * 书架标签库 DAO
 *
 * 不新建表：书籍标签就存在 books.customTag（逗号分隔），配合 books.kind（书源分类）
 * 一起统计。上游 legado 也是这个口径 —— customTag 是用户自己的标签，kind 是书源给的，
 * 两者在分组规则里被一视同仁（见 core/BookGroupBits.splitTags）。
 *
 * 提供三件事：
 *  1. allTags()        —— 全库标签 + 每标签的书籍数（管理页列表）
 *  2. booksOfTag(tag)  —— 某标签下的书（点标签进入筛选）
 *  3. applyTag(urls, tag, add) —— 批量给书加/去掉一个标签（只动 customTag，不碰 kind）
 */
import { relationalStore } from '@kit.ArkData';
import { splitTags } from '../../core/BookGroupBits';
import { DbProvider } from '../db/DbProvider';

/** 一个标签及其书籍数 */
export class TagStat {
  name: string = '';
  count: number = 0;
  /** 来自书源分类（kind）而非用户自定义标签（customTag） */
  fromKind: boolean = false;

  constructor(name: string, count: number, fromKind: boolean) {
    this.name = name;
    this.count = count;
    this.fromKind = fromKind;
  }
}

export class TagLibDao {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  static async create(): Promise<TagLibDao> {
    return new TagLibDao(await DbProvider.getStore());
  }

  /** 全库标签统计：kind 与 customTag 分开标记，按数量降序、同名合并 */
  async allTags(): Promise<TagStat[]> {
    const rs = await this.store.querySql(
      `select kind, customTag from books`, []);
    const map: Map<string, TagStat> = new Map<string, TagStat>();
    try {
      while (rs.goToNextRow()) {
        const kind: string = rs.getString(rs.getColumnIndex('kind'));
        const custom: string = rs.getString(rs.getColumnIndex('customTag'));
        const fromKind: string[] = splitTags(kind, '');
        const fromCustom: string[] = splitTags('', custom);
        const bump = (name: string, isKind: boolean): void => {
          const old: TagStat | undefined = map.get(name);
          if (old === undefined) {
            map.set(name, new TagStat(name, 1, isKind));
          } else {
            old.count += 1;
            // 用户自定义优先：只要有一本把它当 customTag，就按自定义标签展示
            old.fromKind = old.fromKind && isKind;
          }
        };
        for (const t of fromKind) bump(t, true);
        for (const t of fromCustom) bump(t, false);
      }
    } finally {
      rs.close();
    }
    const out: TagStat[] = Array.from(map.values());
    out.sort((a: TagStat, b: TagStat): number => {
      if (b.count !== a.count) return b.count - a.count;
      return a.name.localeCompare(b.name);
    });
    return out;
  }

  /** 某标签下的书（模糊匹配 kind 或 customTag 的单个标签），返回 bookUrl 列表 */
  async booksOfTag(tag: string): Promise<string[]> {
    const rs = await this.store.querySql(
      `select bookUrl, kind, customTag from books`, []);
    const out: string[] = [];
    try {
      while (rs.goToNextRow()) {
        const url: string = rs.getString(rs.getColumnIndex('bookUrl'));
        const kind: string = rs.getString(rs.getColumnIndex('kind'));
        const custom: string = rs.getString(rs.getColumnIndex('customTag'));
        const tags: string[] = splitTags(kind, custom);
        if (tags.indexOf(tag) >= 0) {
          out.push(url);
        }
      }
    } finally {
      rs.close();
    }
    return out;
  }

  /**
   * 批量加/去掉一个自定义标签。只改 customTag：
   * 加 —— 按逗号分隔追加（已存在不动）；
   * 去掉 —— 从 customTag 里移除该标签（kind 里的同名项不动，那是书源给的）。
   */
  async applyTag(bookUrls: string[], tag: string, add: boolean): Promise<number> {
    if (bookUrls.length === 0 || tag.trim().length === 0) {
      return 0;
    }
    const clean: string = tag.trim().replace(/[,，\n\r]/g, '');
    let changed: number = 0;
    for (const url of bookUrls) {
      const rs = await this.store.querySql(
        `select customTag from books where bookUrl = ?`, [url]);
      let old: string = '';
      try {
        if (rs.goToNextRow()) {
          old = rs.getString(rs.getColumnIndex('customTag'));
        }
      } finally {
        rs.close();
      }
      const tags: string[] = old.length > 0
        ? old.split(/[,，\n\r]+/).filter((x: string): boolean => x.trim().length > 0)
        : [];
      const idx: number = tags.indexOf(clean);
      let next: string = old;
      if (add && idx < 0) {
        tags.push(clean);
        next = tags.join(',');
      } else if (!add && idx >= 0) {
        tags.splice(idx, 1);
        next = tags.join(',');
      }
      if (next !== old) {
        await this.store.executeSql(
          `update books set customTag = ? where bookUrl = ?`, [next, url]);
        changed++;
      }
    }
    return changed;
  }

  /** 清空指定书的 customTag（用于管理页的「批量清空」） */
  async clearTags(bookUrls: string[]): Promise<number> {
    if (bookUrls.length === 0) return 0;
    let changed: number = 0;
    for (const url of bookUrls) {
      const rs = await this.store.querySql(
        `select customTag from books where bookUrl = ?`, [url]);
      let old: string = '';
      try {
        if (rs.goToNextRow()) {
          old = rs.getString(rs.getColumnIndex('customTag'));
        }
      } finally {
        rs.close();
      }
      if (old.length > 0) {
        await this.store.executeSql(
          `update books set customTag = '' where bookUrl = ?`, [url]);
        changed++;
      }
    }
    return changed;
  }
}
