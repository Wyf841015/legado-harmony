/**
 * 分组私密开关单测（GroupManager.ets 的数据链路）。
 *
 * 背景：真机 V-7 验收时发现「书架 → 分组管理」页（GroupManagePage）的自定义分组
 * 只有「改名/删除」，没有私密开关，导致无法造私密分组数据、V-7 的「已在书架」
 * 角标口径无法验证。修复给 GroupRow/list()/setPrivate() 补上 isPrivate 链路。
 *
 * 这里钉死四点：
 *   1. GroupRow 默认值
 *   2. setPrivate 的 SQL 形状与内置组守卫
 *   3. list() 合并私密标记，且主查询 SQL 不含 isPrivate（解耦，不重蹈连锁故障）
 *   4. 私密标记查询失败/老库无列时降级为「全部公开」，绝不让分组列表挂掉
 */
'use strict';
const __ROOT = require("path").join(__dirname, "..");
const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';

function transpile(file) {
  return ts.transpileModule(fs.readFileSync(file, 'utf8'), {
    compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS },
  }).outputText;
}

const sqlCalls = [];
// 列索引表；老库场景会临时移除 isPrivate 以模拟「该列不存在」
let columnMap = { groupId: 0, groupName: 1, order: 2, isPrivate: 3 };
let listRows = [];          // 主查询（3 列）
let privateRows = [];       // 私密标记查询（groupId / isPrivate）
let privateQueryThrows = false;

const mockStore = {
  executeSql: async (sql, args) => { sqlCalls.push({ sql, args }); },
  querySql: async (sql, args) => {
    sqlCalls.push({ sql, args, query: true });
    const isPrivateQuery = /isPrivate/.test(sql);
    if (isPrivateQuery && privateQueryThrows) {
      throw new Error('no such column: isPrivate');
    }
    const rows = isPrivateQuery ? privateRows : listRows;
    let i = -1;
    return {
      goToNextRow: () => { i++; return i < rows.length; },
      getColumnIndex: (name) => (columnMap[name] !== undefined ? columnMap[name] : -1),
      getLong: (idx) => {
        const cur = rows[i];
        const v = cur ? cur[idx] : undefined;
        return v !== undefined ? v : 0;
      },
      getString: (idx) => {
        const cur = rows[i];
        const v = cur ? cur[idx] : undefined;
        return v !== undefined ? String(v) : '';
      },
      close: () => {},
    };
  },
};

const cache = new Map();
function loadEts(file) {
  if (cache.has(file)) return cache.get(file).exports;
  const mod = { exports: {} };
  cache.set(file, mod);
  new Function('exports', 'module', 'require', transpile(file))(mod.exports, mod, (spec) => {
    if (spec === '@kit.ArkData') return { relationalStore: {} };
    if (spec === '../data/db/Schema') return { TABLE_BOOK_GROUP: 'book_groups' };
    if (!spec.startsWith('.')) return {};
    let p = path.resolve(path.dirname(file), spec);
    if (!p.endsWith('.ets')) p += '.ets';
    return loadEts(p);
  });
  return mod.exports;
}

const { GroupRow, GroupManager } = loadEts(path.join(ETS, 'viewmodel/GroupManager.ets'));

let pass = 0, fail = 0;
const ok = (n, c, x) => {
  if (c) { pass++; console.log(`  ✓ ${n}`); }
  else { fail++; console.log(`  ✗ ${n}${x !== undefined ? ' → ' + x : ''}`); }
};

async function main() {
  console.log('\n== 1. GroupRow.isPrivate 默认值 ==');
  {
    ok('默认 false（公开）', new GroupRow(1, 'A', 1, false).isPrivate === false);
    ok('构造可传 true', new GroupRow(2, 'B', 2, false, true).isPrivate === true);
    ok('内置组默认也是 false', new GroupRow(-1, '在读', 0, true).isPrivate === false);
  }

  console.log('\n== 2. setPrivate SQL 与守卫 ==');
  {
    const mgr = new GroupManager(mockStore);
    sqlCalls.length = 0;
    await mgr.setPrivate(5, true);
    ok('写 isPrivate 列', sqlCalls.length === 1 && /update book_groups set isPrivate = \?/.test(sqlCalls[0].sql),
      sqlCalls[0] && sqlCalls[0].sql);
    ok('参数为 [1, 5]', JSON.stringify(sqlCalls[0].args) === '[1,5]', JSON.stringify(sqlCalls[0].args));

    sqlCalls.length = 0;
    await mgr.setPrivate(5, false);
    ok('取消私密写 0', JSON.stringify(sqlCalls[0].args) === '[0,5]', JSON.stringify(sqlCalls[0].args));

    sqlCalls.length = 0;
    let threw = false;
    try { await mgr.setPrivate(-1, true); } catch (e) { threw = true; }
    ok('内置组(id<0)被拒绝', threw && sqlCalls.length === 0);
  }

  console.log('\n== 3. list() 合并私密标记 ==');
  {
    const mgr = new GroupManager(mockStore);
    columnMap = { groupId: 0, groupName: 1, order: 2, isPrivate: 3 };
    privateQueryThrows = false;
    sqlCalls.length = 0;
    // 内置「在读」+ 自定义「V7fix」（私密）
    listRows = [{ 0: -1, 1: '在读', 2: 0 }, { 0: 5, 1: 'V7fix', 2: 1 }];
    privateRows = [{ 0: -1, 3: 0 }, { 0: 5, 3: 1 }];

    const rows = await mgr.list();
    const mainSql = sqlCalls.filter((c) => c.query && !/isPrivate/.test(c.sql))[0];
    ok('主查询 SQL 不含 isPrivate（解耦）', mainSql !== undefined && !/isPrivate/.test(mainSql.sql),
      mainSql && mainSql.sql);
    ok('列出 2 个分组', rows.length === 2, rows.length);
    ok('内置组按公开', rows[0] !== undefined && rows[0].isPrivate === false);
    ok('自定义组读到私密', rows[1] !== undefined && rows[1].isPrivate === true);
    ok('isBuiltIn 仍按 groupId<0 判定', rows[0].isBuiltIn === true && rows[1].isBuiltIn === false);
  }

  console.log('\n== 4. 私密标记查询失败 → 降级公开，不阻断列表 ==');
  {
    const mgr = new GroupManager(mockStore);
    privateQueryThrows = true;
    listRows = [{ 0: -1, 1: '在读', 2: 0 }, { 0: 5, 1: 'V7fix', 2: 1 }];

    let rows = null;
    let threw = false;
    try { rows = await mgr.list(); } catch (e) { threw = true; }
    ok('list() 不抛错', !threw);
    ok('分组仍完整返回', rows !== null && rows.length === 2, rows && rows.length);
    ok('私密降级为公开', rows !== null && rows[1].isPrivate === false);
    privateQueryThrows = false;
  }

  console.log('\n== 5. 老库无 isPrivate 列 → 降级公开 ==');
  {
    const mgr = new GroupManager(mockStore);
    columnMap = { groupId: 0, groupName: 1, order: 2 }; // 无 isPrivate
    listRows = [{ 0: 5, 1: 'V7fix', 2: 1 }];
    privateRows = [{ 0: 5, 3: 1 }];

    const rows = await mgr.list();
    ok('分组仍返回', rows.length === 1, rows.length);
    ok('无列时按公开', rows[0] !== undefined && rows[0].isPrivate === false);
    columnMap = { groupId: 0, groupName: 1, order: 2, isPrivate: 3 };
  }

  console.log('\n== 6. 改名编辑态判定（-1 撞「全部」分组的回归） ==');
  {
    const builtInAll = new GroupRow(-1, '全部', -10, true); // Schema 里「全部」就是 -1
    const custom = new GroupRow(1, 'V7fix', 1, false);

    ok('哨兵 0 时不进编辑态', GroupManager.isEditingRow(0, custom) === false);
    ok('哨兵 -1 不会误判「全部」为编辑态', GroupManager.isEditingRow(-1, builtInAll) === false);
    ok('editingId=-1 也不会误伤其它自定义组', GroupManager.isEditingRow(-1, custom) === false);
    ok('正在改名时进入编辑态', GroupManager.isEditingRow(1, custom) === true);
    ok('editingId 指向别的组时不进编辑态', GroupManager.isEditingRow(2, custom) === false);
  }

  console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
  if (fail > 0) process.exitCode = 1;
}

main().catch((e) => { console.error(e); process.exitCode = 1; });
