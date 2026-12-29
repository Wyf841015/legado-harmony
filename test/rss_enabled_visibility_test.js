/**
 * 订阅页「隐藏禁用源 + 启用/禁用自动刷新」守卫测试
 *
 * 运行：node test/rss_enabled_visibility_test.js
 *
 * 用户诉求：
 *   1. 订阅页不再显示被禁用的订阅源；
 *   2. 禁用/启用订阅源时，订阅页自动刷新，确保使用最新数据。
 *
 * 落地链路：
 *   · RssSourceDao.setEnabled 写库成功后 DataChangeBus.bump(DataChangeDomain.RSS)
 *   · RssPage @StorageLink('dcb:rss') @Watch('onRssSourceChanged') → vm.refresh()
 *   · RssViewModel.enabledRows() / enabledGroupOptions() 只取启用源；
 *     rows / groupOptions 保持全量，订阅源管理页的「禁用」筛选不受影响
 */
'use strict';

const fs = require('fs');
const path = require('path');
const ts = require(path.join(__dirname, '..', '.compiler/node_modules/ohos-typescript'));
const { ok, report } = require('./rule_test_util');

const ETS = path.join(__dirname, '..', 'entry/src/main/ets');
const cache = new Map();

function makeSystemStub() {
  return new Proxy({}, {
    get(t, k) {
      if (k === '__esModule') return true;
      return function () { return undefined; };
    }
  });
}

function transpile(file) {
  const src = fs.readFileSync(file, 'utf8');
  return ts.transpileModule(src, {
    compilerOptions: {
      target: ts.ScriptTarget.ES2020,
      module: ts.ModuleKind.CommonJS,
      experimentalDecorators: true,
    },
  }).outputText;
}

function loadEts(file) {
  if (cache.has(file)) {
    return cache.get(file).exports;
  }
  const mod = { exports: {} };
  cache.set(file, mod);
  const fn = new Function('exports', 'module', 'require', transpile(file));
  const req = (spec) => {
    if (spec.startsWith('@')) return makeSystemStub();
    if (!spec.startsWith('.')) {
      try { return require(spec); } catch (e) { return {}; }
    }
    const abs = path.resolve(path.dirname(file), spec);
    const target = abs.endsWith('.ets') ? abs : abs + '.ets';
    if (!fs.existsSync(target)) {
      throw new Error('找不到模块: ' + spec + ' (from ' + file + ')');
    }
    return loadEts(target);
  };
  fn(mod.exports, mod, req);
  return mod.exports;
}

globalThis.Observed = (target) => target;
const appStorageMap = new Map();
globalThis.AppStorage = {
  get: (k) => appStorageMap.get(k),
  setOrCreate: (k, v) => { appStorageMap.set(k, v); return true; },
};

const read = (rel) => fs.readFileSync(path.join(ETS, rel), 'utf8').replace(/\r\n/g, '\n');
const daoSrc = read('data/dao/RssSourceDao.ets');
const pageSrc = read('pages/RssPage.ets');
const vmSrc = read('viewmodel/RssViewModel.ets');
const busSrc = read('core/DataChangeBus.ets');

/* ── 1. DAO 在启用/禁用写库成功后广播 RSS 域 ── */
ok(daoSrc.includes("import { DataChangeBus, DataChangeDomain } from '../../core/DataChangeBus';"),
  'RssSourceDao 引入 DataChangeBus / DataChangeDomain');
const setEnabledIdx = daoSrc.indexOf('async setEnabled(url: string, enabled: boolean)');
ok(setEnabledIdx >= 0, 'RssSourceDao 存在 setEnabled');
const setEnabledBody = setEnabledIdx >= 0
  ? daoSrc.slice(setEnabledIdx, daoSrc.indexOf('\n  /**', setEnabledIdx + 1)) : '';
const execIdx = setEnabledBody.indexOf('await this.exec(');
const bumpIdx = setEnabledBody.indexOf('DataChangeBus.bump(DataChangeDomain.RSS)');
ok(execIdx >= 0 && bumpIdx > execIdx, 'setEnabled 在写库成功之后广播 DataChangeDomain.RSS');
ok(busSrc.includes("static readonly RSS: string = 'rss';"), 'DataChangeBus.RSS 域 = rss');
ok(busSrc.includes('return DataChangeBus.PREFIX + domain;'), 'keyOf 拼出 dcb: 前缀键名');

/* ── 2. 订阅页监听 RSS 域并自动刷新 ── */
ok(pageSrc.includes("@StorageLink('dcb:rss') @Watch('onRssSourceChanged')"),
  'RssPage 监听 dcb:rss 并触发 onRssSourceChanged');
const watchIdx = pageSrc.indexOf('private onRssSourceChanged(): void');
const watchBody = watchIdx >= 0
  ? pageSrc.slice(watchIdx, pageSrc.indexOf('\n  /** 「重新可见」', watchIdx)) : '';
ok(watchBody.includes('this.vm.refresh()'), 'onRssSourceChanged 调 vm.refresh() 重查最新数据');
ok(watchBody.includes('this.isActive'), 'onRssSourceChanged 仅在订阅页激活时刷新，避免后台无谓查库');
ok(watchBody.includes('this.selfMutating'), '本页自触发的启用/禁用不重复查库（避免重复 toast）');
ok(pageSrc.includes('this.selfMutating = true;')
  && pageSrc.includes('this.selfMutating = false;'),
  '本页菜单 toggle 正确置位/复位 selfMutating');

/* ── 3. 订阅页只渲染启用源；管理页仍用 rows 全量 ── */
ok(pageSrc.includes('ForEach(this.vm.enabledRows()'), '订阅页网格绑定 enabledRows()');
ok(pageSrc.includes('this.vm.enabledRows().length === 0'), '订阅页空态按启用源判定');
ok(pageSrc.includes('this.vm.enabledGroupOptions()'), '订阅页分组选项按启用源计数');
ok(!pageSrc.includes('.opacity(row.enabled ? 1 : 0.45)'), '订阅页不再用半透明显示禁用源');
ok(!pageSrc.includes('该订阅源已禁用'), '订阅页不再保留禁用源点击提示');
ok(vmSrc.includes('enabledRows(): RssSourceRow[]'), 'RssViewModel 提供 enabledRows()');
ok(vmSrc.includes('enabledGroupOptions(): RssGroupOption[]'), 'RssViewModel 提供 enabledGroupOptions()');
ok(vmSrc.includes('rebuildGroupOptions(): void') && vmSrc.includes('groupOptionsOf(this.sources)'),
  'RssViewModel.groupOptions 保持全量（管理页「禁用」筛选不受影响）');

/* ── 4. 真逻辑验证：enabledRows / enabledGroupOptions 行为 ── */
const VM = loadEts(path.join(ETS, 'viewmodel/RssViewModel.ets')).RssViewModel;
const vm = new VM(null);
const src = (url, name, group, enabled, customOrder) => ({
  sourceUrl: url, sourceName: name, sourceIcon: '', sourceGroup: group,
  enabled: enabled, customOrder: customOrder, loginUrl: '',
  singleUrl: false, sortUrl: '', startHtml: ''
});
vm.applyLoaded([
  src('https://a/rss', 'A', '科技,新闻', true, 2),
  src('https://b/rss', 'B', '科技', false, 3),
  src('https://c/rss', 'C', '新闻', true, 1),
]);
ok(vm.rows.length === 3, 'rows 保留全部 3 条（管理页可筛选禁用源）');
ok(vm.enabledRows().length === 2, 'enabledRows 过滤掉禁用源，剩 2 条');
ok(vm.enabledRows().every((r) => r.enabled), 'enabledRows 全部为启用态');
ok(vm.enabledRows().map((r) => r.url).join(',') === 'https://a/rss,https://c/rss',
  'enabledRows 保持置顶优先顺序（A 在 C 前）');
ok(vm.groupOptions.length === 3 && vm.groupOptions[0].count === 3,
  '管理页 groupOptions 仍统计全部 3 条（含「全部」+ 2 个分组）');
const eOpts = vm.enabledGroupOptions();
ok(eOpts.length === 3 && eOpts[0].count === 2,
  '订阅页分组「全部」只统计启用源 2 条');
const tech = eOpts.find((o) => o.group === '科技');
const news = eOpts.find((o) => o.group === '新闻');
ok(tech !== undefined && tech.count === 1, '订阅页「科技」分组只算启用源 A（禁用源 B 不计）');
ok(news !== undefined && news.count === 2, '订阅页「新闻」分组算 A+C 共 2 条');
vm.setGroup('科技');
ok(vm.rows.length === 2 && vm.enabledRows().length === 1 && vm.enabledRows()[0].url === 'https://a/rss',
  '分组筛选与启用过滤叠加后仍只显示启用源');

/* ── 5. 真广播验证：setEnabled 触发总线版本递增 ── */
const BusModule = loadEts(path.join(ETS, 'core/DataChangeBus.ets'));
const Bus = BusModule.DataChangeBus;
const Domain = BusModule.DataChangeDomain;
const v0 = Bus.version(Domain.RSS);
Bus.bump(Domain.RSS);
ok(Bus.version(Domain.RSS) === v0 + 1, 'DataChangeBus.bump(DataChangeDomain.RSS) 使 dcb:rss 版本自增');

report();
