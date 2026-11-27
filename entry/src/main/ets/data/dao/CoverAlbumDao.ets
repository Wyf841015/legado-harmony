/**
 * 封面相册 DAO（对应上游 CoverAlbumRepository）。
 *
 * 迁移来源（GPL-3.0，legado 上游 HapeLee/legado-with-MD3）：
 *   data/repository/CoverAlbumRepository.kt
 *   domain/usecase/CoverAlbumUseCase.kt
 *
 * 两张表：cover_albums / cover_album_images（Schema + Migrations v2 已建）
 *
 * 文件与记录的一致性（重要）：删除记录**不自动删文件**，删除文件**必须删记录**。
 *   原因：图片文件在沙箱里，删了无法恢复；而记录没了只是少一条索引。
 *   所以 deleteImage 只删记录，物理文件由调用方在确认后删（页面上先删文件再删记录）。
 *   deleteAlbum 会连带删该相册下所有图片记录。
 */
import { relationalStore } from '@kit.ArkData';
import { CoverAlbum, CoverAlbumImage } from '../../core/CoverAlbum';
import { TABLE_COVER_ALBUM, TABLE_COVER_ALBUM_IMAGE } from '../db/Schema';

function colIndex(rs: relationalStore.ResultSet): Map<string, number> {
  const names: Array<string> = rs.getColumnNames();
  const m = new Map<string, number>();
  for (let i = 0; i < names.length; i++) {
    m.set(names[i], i);
  }
  return m;
}

function str(rs: relationalStore.ResultSet, idx: Map<string, number>, n: string): string {
  const i = idx.get(n);
  return (i === undefined || rs.isColumnNull(i)) ? '' : rs.getString(i);
}

function num(rs: relationalStore.ResultSet, idx: Map<string, number>, n: string): number {
  const i = idx.get(n);
  return (i === undefined || rs.isColumnNull(i)) ? 0 : rs.getLong(i);
}

export class CoverAlbumDao {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  /* ── 相册 ── */

  async albums(): Promise<CoverAlbum[]> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_COVER_ALBUM} order by sortNumber asc, name asc`, []);
    const out: CoverAlbum[] = [];
    try {
      const idx = colIndex(rs);
      while (rs.goToNextRow()) {
        const a = new CoverAlbum();
        a.id = str(rs, idx, 'id');
        a.name = str(rs, idx, 'name');
        a.sortNumber = num(rs, idx, 'sortNumber');
        a.createdAt = num(rs, idx, 'createdAt');
        a.updatedAt = num(rs, idx, 'updatedAt');
        out.push(a);
      }
    } finally {
      rs.close();
    }
    return out;
  }

  async upsertAlbum(a: CoverAlbum): Promise<void> {
    await this.store.executeSql(
      `insert or replace into ${TABLE_COVER_ALBUM}` +
      `(id, name, sortNumber, createdAt, updatedAt) values(?, ?, ?, ?, ?)`,
      [a.id, a.name, a.sortNumber, a.createdAt, a.updatedAt]);
  }

  async renameAlbum(id: string, name: string): Promise<void> {
    await this.store.executeSql(
      `update ${TABLE_COVER_ALBUM} set name = ?, updatedAt = ? where id = ?`,
      [name, Date.now(), id]);
  }

  /** 删相册 + 其下所有图片记录（物理文件由调用方处理） */
  async deleteAlbum(id: string): Promise<void> {
    await this.store.executeSql(
      `delete from ${TABLE_COVER_ALBUM_IMAGE} where albumId = ?`, [id]);
    await this.store.executeSql(`delete from ${TABLE_COVER_ALBUM} where id = ?`, [id]);
  }

  /* ── 图片 ── */

  /** 某相册下的图片；dark 传 null 表示深浅都要 */
  async images(albumId: string, dark: boolean | null): Promise<CoverAlbumImage[]> {
    const useDark: boolean = dark !== null;
    const rs: relationalStore.ResultSet = useDark
      ? await this.store.querySql(
        `select * from ${TABLE_COVER_ALBUM_IMAGE} where albumId = ? and dark = ? ` +
        `order by sortNumber asc, createdAt asc`,
        [albumId, (dark as boolean) ? 1 : 0])
      : await this.store.querySql(
        `select * from ${TABLE_COVER_ALBUM_IMAGE} where albumId = ? ` +
        `order by dark asc, sortNumber asc, createdAt asc`, [albumId]);
    const out: CoverAlbumImage[] = [];
    try {
      const idx = colIndex(rs);
      while (rs.goToNextRow()) {
        const im = new CoverAlbumImage();
        im.id = str(rs, idx, 'id');
        im.albumId = str(rs, idx, 'albumId');
        im.fileName = str(rs, idx, 'fileName');
        im.path = str(rs, idx, 'path');
        im.dark = num(rs, idx, 'dark') !== 0;
        im.sortNumber = num(rs, idx, 'sortNumber');
        im.createdAt = num(rs, idx, 'createdAt');
        out.push(im);
      }
    } finally {
      rs.close();
    }
    return out;
  }

  async countImages(albumId: string): Promise<number> {
    const rs = await this.store.querySql(
      `select count(*) from ${TABLE_COVER_ALBUM_IMAGE} where albumId = ?`, [albumId]);
    try {
      if (!rs.goToFirstRow() || rs.isColumnNull(0)) {
        return 0;
      }
      return rs.getLong(0);
    } finally {
      rs.close();
    }
  }

  async insertImage(im: CoverAlbumImage): Promise<void> {
    await this.store.executeSql(
      `insert or replace into ${TABLE_COVER_ALBUM_IMAGE}` +
      `(id, albumId, fileName, path, dark, sortNumber, createdAt) values(?, ?, ?, ?, ?, ?, ?)`,
      [im.id, im.albumId, im.fileName, im.path, im.dark ? 1 : 0, im.sortNumber, im.createdAt]);
  }

  /** 只删记录，不删物理文件（见文件头的一致性说明） */
  async deleteImage(id: string): Promise<void> {
    await this.store.executeSql(`delete from ${TABLE_COVER_ALBUM_IMAGE} where id = ?`, [id]);
  }
}
