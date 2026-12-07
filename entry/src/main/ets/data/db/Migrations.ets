/**
 * 数据库版本迁移骨架 —— 从 v1 起自己演进，不重建 legado 的历史迁移
 *
 * 迁移自 legado: app/src/main/java/io/legado/app/data/DatabaseMigrations.kt
 * 差异：
 *   · legado 的 AppDatabase 版本号已经走到 137（43→137 全是 Room AutoMigration +
 *     几条手工迁移），那些演进史属于「安卓私有数据库的历史包袱」——
 *     鸿蒙工程的 v1 直接就是 legado v137 的最终形状（见 Schema.ets），
 *     所以这里从 v1 干净起步，只需要往后加。
 *   · Room AutoMigration 靠 schema JSON 推导 DDL；relationalStore 没有这套，
 *     加列/加表/搬数据都得把 SQL 明明白白写进 DbMigration.statements。
 *   · Room 的 DROP COLUMN 依赖 SQLite 3.35+（minSdk 26 不保证），legado 在
 *     125 那次是整表重建；这边同样——真要删列就新建表、搬数据、换名。
 *
 * 怎么加一次迁移（以后加表/加列就照这个来）：
 *   1. 改 Schema.ets 的建表 DDL（新库直接拿到最新形状）
 *   2. 在下面 MIGRATIONS 里 push 一条 { version: 2, ... }
 *   3. 别改 DB_VERSION —— 它是 MIGRATIONS_LATEST_VERSION 算出来的
 *
 *   MIGRATIONS.push({
 *     version: 2,
 *     description: 'books 新增 isPrivate 列',
 *     statements: ['ALTER TABLE `books` ADD COLUMN `isPrivate` INTEGER NOT NULL DEFAULT 0']
 *   });
 */

import { relationalStore } from '@kit.ArkData';
import { BusinessError } from '@kit.BasicServicesKit';

/** 基线版本：Schema.ets 里那套全量建表 DDL 对应的版本号 */
export const BASE_DB_VERSION: number = 1;

/**
 * 一次版本升级。
 *   version     —— 迁移的目标版本（执行完后 store.version 就是这个值）
 *   description —— 人话说明，出错时打进日志，排查历史迁移问题时靠它
 *   statements  —— 按顺序执行的 SQL，DDL/DML 都行，不要带 BEGIN/COMMIT（事务由调用方控）
 */
export interface DbMigration {
  version: number;
  description: string;
  statements: string[];
}

/**
 * 迁移列表，按 version 升序。
 *
 * v1 = 基线（Schema.ets 的 ALL_CREATE_TABLE_SQL），所以这里现在是空的。
 * 以后加表：Schema 里补 SQL_CREATE_XXX 并 push 进 ALL_CREATE_TABLE_SQL，
 * 同时在这里 push 一条 `CREATE TABLE ...`，让老库也能长出新表。
 */
export const MIGRATIONS: DbMigration[] = [
  {
    version: 2,
    description: '封面相册：新增 cover_albums / cover_album_images 两张表',
    statements: [
      'CREATE TABLE IF NOT EXISTS `cover_albums` (' +
      '  `id` TEXT NOT NULL PRIMARY KEY,' +
      '  `name` TEXT NOT NULL,' +
      '  `sortNumber` INTEGER NOT NULL DEFAULT 0,' +
      '  `createdAt` INTEGER NOT NULL,' +
      '  `updatedAt` INTEGER NOT NULL' +
      ')',
      'CREATE TABLE IF NOT EXISTS `cover_album_images` (' +
      '  `id` TEXT NOT NULL PRIMARY KEY,' +
      '  `albumId` TEXT NOT NULL,' +
      '  `fileName` TEXT NOT NULL,' +
      '  `path` TEXT NOT NULL,' +
      '  `dark` INTEGER NOT NULL DEFAULT 0,' +
      '  `sortNumber` INTEGER NOT NULL DEFAULT 0,' +
      '  `createdAt` INTEGER NOT NULL' +
      ')',
      'CREATE INDEX IF NOT EXISTS `index_coverAlbumImages_albumId` ' +
      'ON `cover_album_images`(`albumId`)'
    ]
  },
  {
    version: 3,
    description: '豆瓣元数据缓存：新增 douban_meta_cache（首页累计阅读价格）',
    statements: [
      'CREATE TABLE IF NOT EXISTS `douban_meta_cache` (' +
      '  `query` TEXT NOT NULL PRIMARY KEY,' +
      '  `title` TEXT NOT NULL DEFAULT \'\',' +
      '  `author` TEXT NOT NULL DEFAULT \'\',' +
      '  `price` TEXT NOT NULL DEFAULT \'\',' +
      '  `priceValue` REAL NOT NULL DEFAULT 0,' +
      '  `fetchedAt` INTEGER NOT NULL DEFAULT 0,' +
      '  `failed` INTEGER NOT NULL DEFAULT 0' +
      ')'
    ]
  }
];

/** 迁移列表里最大的版本号；空列表时就是基线版本 */
function computeLatestVersion(list: DbMigration[]): number {
  let latest: number = BASE_DB_VERSION;
  for (const m of list) {
    if (m.version > latest) {
      latest = m.version;
    }
  }
  return latest;
}

/** 当前代码期望的数据库版本（DbProvider.DB_VERSION 直接取这个值） */
export const MIGRATIONS_LATEST_VERSION: number = computeLatestVersion(MIGRATIONS);

/** 迁移执行结果，返回给 DbProvider 打日志 */
export interface MigrationResult {
  fromVersion: number;
  toVersion: number;
  /** 实际执行过的迁移（空数组 = 不需要升级） */
  applied: number[];
}

/**
 * 迁移执行器。
 *
 * 只依赖 relationalStore.RdbStore 的 executeSql 与 version，不 import DbProvider，
 * 避免和 DbProvider 互相 import（DbProvider 反过来要 import 本文件拿迁移列表）。
 */
export class MigrationRunner {

  /**
   * 把库从 fromVersion 升到 toVersion。
   *
   * 逐条迁移执行、逐条提交版本号：中途失败时，已经跑完的迁移不会重跑
   * （store.version 已经推进），失败那一条下次启动会从它的第一条语句重来。
   * 所以每条迁移的语句要写成「可重入」的 —— 建表用 IF NOT EXISTS，
   * 加列前先看 PRAGMA table_info，搬数据用 INSERT OR REPLACE。
   */
  static async migrate(store: relationalStore.RdbStore, fromVersion: number,
    toVersion: number): Promise<MigrationResult> {
    const result: MigrationResult = {
      fromVersion: fromVersion,
      toVersion: fromVersion,
      applied: []
    };
    if (fromVersion >= toVersion) {
      return result;
    }
    const pending: DbMigration[] = MigrationRunner.pendingMigrations(fromVersion, toVersion);
    if (pending.length === 0) {
      // 版本号落后但没有对应的迁移：说明代码里的 MIGRATIONS 少了一条，
      // 硬把 version 推上去只会让表结构对不上，宁可报错。
      throw new Error(`MIGRATION_MISSING: 库版本 ${fromVersion} 升到 ${toVersion} 缺迁移定义`);
    }
    for (const m of pending) {
      console.info(`[DbMigrate] v${m.version} ${m.description}`);
      for (const sql of m.statements) {
        try {
          await store.executeSql(sql);
        } catch (raw) {
          const err = raw as BusinessError;
          console.error(`[DbMigrate] v${m.version} 执行失败: ${sql}`);
          throw new Error(`MIGRATION_FAILED: v${m.version} ${m.description} `
            + `(code=${err.code} ${err.message}) 语句: ${sql}`);
        }
      }
      store.version = m.version;
      result.toVersion = m.version;
      result.applied.push(m.version);
    }
    return result;
  }

  /** 挑出 (fromVersion, toVersion] 区间的迁移，按 version 升序 */
  static pendingMigrations(fromVersion: number, toVersion: number): DbMigration[] {
    const picked: DbMigration[] = [];
    for (const m of MIGRATIONS) {
      if (m.version > fromVersion && m.version <= toVersion) {
        picked.push(m);
      }
    }
    picked.sort((a: DbMigration, b: DbMigration): number => a.version - b.version);
    return picked;
  }
}
