/**
 * 发现页开页/交互耗时的量化对比与回归断言。
 *
 * 对照原项目 legado-ref：
 *   · 原版：`ExploreRepository.getExploreSources()` → `BookSourcePart`（轻量实体）+ Flow
 *   · 本工程改前：`dao.allEnabledExplore()` → `select *` + readBookSource（44 列，
 *     含 ruleSearch/ruleExplore/ruleBookInfo/ruleToc/ruleContent 等大 JSON）
 *   · 本工程改后：`dao.explorePartRows()` → 8 列
 *
 * 本脚本用**真实 ExploreViewModel + 真实 parseKinds**跑，量两件事：
 *   ① 分类解析的缓存收益（rebuildVisible 会因搜索/切分组/展开而反复执行）
 *   ② 无变更时是否真的跳过了全量查询（版本号判据）
 *
 * 运行：node test/explore_speed_bench.js
 */
'use strict';
const __ROOT = require('path').join(__dirname, '..');
const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';

let pass = 0, fail = 0;
function ok(cond, label, extra) {
  if (cond) { pass++; } else {
    fail++;
    console.log('  FAIL: ' + label + (extra === undefined ? '' : ' -> ' + JSON.stringify(extra)));
  }
}

/* ── 桩 ── */
const storage = new Map();
const AppStorageStub = {
  get: (k) => storage.get(k),
  set: (k, v) => { storage.set(k, v); },
};
const DCB_STUB = {
  DataChangeDomain: { SOURCES: 'sources' },
  DataChangeBus: {
    bump: (d) => { storage.set('dcb:' + d, (storage.get('dcb:' + d) || 0) + 1); },
    version: (d) => storage.get('dcb:' + d) || 0,
    bumpTabRevisible: () => {},
  },
};

const cache = new Map();
function loadEts(file) {
  if (cache.has(file)) return cache.get(file).exports;
  const mod = { exports: {} };
  cache.set(file, mod);
  const req = (spec) => {
    if (typeof spec === 'string' && spec.startsWith('.')) {
      const abs = path.resolve(path.dirname(file), spec);
      const target = abs.endsWith('.ets') ? abs : abs + '.ets';
      return loadEts(target);
    }
    return {};
  };
  const js = ts.transpileModule(fs.readFileSync(file, 'utf8'), {
    compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS },
  }).outputText;
  new Function('exports', 'module', 'require', js)(mod.exports, mod, req);
  return mod.exports;
}

// ExploreViewModel 依赖：DAO（用假实现）、BookSource、DataChangeBus（用桩）
const EXPLORE_FILE = path.join(ETS, 'viewmodel/ExploreViewModel.ets');
const STUBS = {
  [path.join(ETS, 'core/DataChangeBus.ets')]: () => DCB_STUB,
  [path.join(ETS, 'core/BookSource.ets')]: () => ({ BookSource: class { constructor() { this.bookSourceUrl = ''; this.loginUrl = ''; } } }),
};

const cache2 = new Map();
// @Observed 是 ArkTS 装饰器，Node 里没有，给个空实现（VM 逻辑不依赖它）
globalThis.Observed = () => {};
globalThis.Trace = () => {};

function loadExplore() {
  const file = EXPLORE_FILE;
  if (cache2.has(file)) return cache2.get(file).exports;
  const mod = { exports: {} };
  cache2.set(file, mod);
  const req = (spec) => {
    if (typeof spec === 'string' && spec.startsWith('.')) {
      const abs = path.resolve(path.dirname(file), spec);
      const target = abs.endsWith('.ets') ? abs : abs + '.ets';
      if (STUBS[target]) return STUBS[target]();
      return loadEts(target);
    }
    return {};
  };
  const js = ts.transpileModule(fs.readFileSync(file, 'utf8'), {
    compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS },
  }).outputText;
  new Function('exports', 'module', 'require', js)(mod.exports, mod, req);
  return mod.exports;
}

/* ── 造数据：一个源 ≈ 40 个分类的文本分类表（库里很常见） ── */
function kindsText(n) {
  const lines = [];
  for (let i = 0; i < n; i++) {
    lines.push(`分类${i}::https://example.com/list/${i}/{{page}}`);
  }
  return lines.join('\n');
}

function makeSources(count, kindsPer) {
  const text = kindsText(kindsPer);
  const out = [];
  for (let i = 0; i < count; i++) {
    out.push({
      bookSourceUrl: `https://source${i}.example.com`,
      bookSourceName: `书源${i}`,
      bookSourceGroup: i % 3 === 0 ? '小说' : '综合',
      customOrder: i,
      enabled: true,
      enabledExplore: true,
      hasLoginUrl: i % 5 === 0,
      exploreUrl: text,
    });
  }
  return out;
}

async function main() {
  const M = loadExplore();
  const VM = M.ExploreViewModel;

  console.log('\n[1] 分类解析：缓存 vs 每次重解析');
  {
    const vm = new VM();
    const SOURCES = 200;
    vm.sources = makeSources(SOURCES, 40);

    // 改前行为：每次都 parseKinds（rebuildVisible 里直接调）
    const t0 = process.hrtime.bigint();
    for (let i = 0; i < 5; i++) {
      vm.sources.forEach((s) => vm.parseKinds(s.exploreUrl));
    }
    const beforeMs = Number(process.hrtime.bigint() - t0) / 1e6;

    // 改后行为：rebuildVisible 内部走 kindsCache
    vm.rebuildVisible(); // 预热缓存
    const t1 = process.hrtime.bigint();
    for (let i = 0; i < 5; i++) {
      vm.rebuildVisible();
    }
    const afterMs = Number(process.hrtime.bigint() - t1) / 1e6;

    console.log(`    ${SOURCES} 源 × 40 分类，重建 5 次：改前 ${beforeMs.toFixed(1)}ms → 改后 ${afterMs.toFixed(1)}ms`);
    ok(afterMs < beforeMs, '缓存后比每次重解析快', { beforeMs, afterMs });
    ok(vm.rows.length === SOURCES, '可见行数正确', vm.rows.length);
    ok(vm.rows[0].kinds.length === 40, '分类解析结果没丢', vm.rows[0].kinds.length);
    ok(vm.rows[0].status === M.ExploreKindStatus.PARSED, '状态为 PARSED', vm.rows[0].status);
  }

  console.log('\n[2] 无变更时不重复全量查询');
  {
    let queries = 0;
    // 假 DAO：只统计查询次数
    const fakeDao = {
      explorePartRows: async () => { queries++; return makeSources(50, 5); },
      allEnabledExplore: async () => { throw new Error('不该再走 select * 全量查询'); },
      updateOrder: async () => {},
    };
    const vm = new VM(fakeDao);   // 构造注入 DAO

    await vm.loadSources();
    ok(queries === 1, '首次加载查一次', queries);
    await vm.loadSources();
    ok(queries === 1, '再次调用（未变更）不查库', queries);
    await vm.refresh();
    ok(queries === 1, 'onPageShow 触发的 refresh（未变更）不查库', queries);

    // 书源结构变化 → 版本号 bump → 必须重查
    storage.set('dcb:sources', (storage.get('dcb:sources') || 0) + 1);
    await vm.refresh();
    ok(queries === 2, '书源变更后重新查库', queries);
    ok(vm.rows.length === 50, '重查后行数刷新', vm.rows.length);

    await vm.refresh(true);
    ok(queries === 3, 'force 强制重查', queries);
  }

  console.log('\n[3] 查询列数（SQL 静态核对）');
  {
    const dao = fs.readFileSync(path.join(ETS, 'data/dao/BookSourceDao.ets'), 'utf8');
    ok(dao.indexOf('async explorePartRows(') > 0, 'DAO 有轻量查询');
    const i = dao.indexOf('async explorePartRows(');
    const body = dao.slice(i, i + 700);
    ok(body.indexOf('select bookSourceUrl, bookSourceName, bookSourceGroup, customOrder') >= 0,
      '只取列表需要的列');
    ok(body.indexOf('select *') < 0, '不再 select *');
    ok(body.indexOf('ruleSearch') < 0 && body.indexOf('ruleToc') < 0,
      '不取规则大 JSON 列');
    // 发现页只显示**启用**的书源：禁用的源（含体检自动禁用的）不能出现在这里
    ok(/where enabled = 1 and enabledExplore = 1/.test(body),
      '发现页查询要求 enabled = 1（禁用源不显示）');
    ok(!/where enabledExplore = 1\s+order by/.test(body),
      '不能只按 enabledExplore 过滤');
    // 其余 explore 专用查询也要一致
    const exploreOnly = dao.match(/where enabledExplore = 1/g) || [];
    ok(exploreOnly.length === 0, 'DAO 里不再有「只看 enabledExplore」的查询',
      `仍有 ${exploreOnly.length} 处`);
    const vmSrc = fs.readFileSync(EXPLORE_FILE, 'utf8');
    ok(!/dao\.allEnabledExplore\s*\(/.test(vmSrc), '发现页不再调用全量查询',
      (vmSrc.match(/.*allEnabledExplore.*/g) || []).join(' | '));
  }

  console.log(`\n═════ ${pass} 通过 / ${fail} 失败 ═════`);
  process.exit(fail === 0 ? 0 : 1);
}

main().then(() => {}, (e) => {
  console.log('脚本异常: ' + (e && e.stack ? e.stack : e));
  process.exit(2);
});
