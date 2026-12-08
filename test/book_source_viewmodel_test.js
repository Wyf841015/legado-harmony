/**
 * BookSourceViewModel 断言测试 —— 用 ohos-typescript 把 .ets 转成 CommonJS 后真的跑一遍
 *
 * 运行：
 *   node test/book_source_viewmodel_test.js
 *
 * 为什么这样测（见 docs/UI-layer-verification-limits.md）：
 *   `.compiler` 会清空 build() 体，UI 树零类型检查；但 ViewModel 是普通 class，
 *   既能被 .compiler 真检查，也能像这样转译后在 Node 里跑断言。
 *
 * 依赖处理：
 *   · core/BookSource、utils/StringUtils、backup/BookSourceIO、backup/BookSourceChecker、
 *     viewmodel/BookSourceViewModel 全部用**真实源码**转译 —— 分组切分、导入去重计划、
 *     体检规则这些必须测真的，不能 stub；
 *   · 只有真机专属的几样用 stub 顶：relationalStore / BookSourceDao / BookSourceRepository /
 *     FileUtils（沙箱读写）。BookSourceRepository 换成**内存假仓储**，
 *     这样「开关就地更新不重拉全量」「批量启用」「导入落库」「删除」都能端到端跑通。
 */
'use strict';
const __ROOT = require("path").join(__dirname, "..");


const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';

/* ═══════════ 1. 迷你模块加载器（.ets → CommonJS） ═══════════ */

const cache = new Map();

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

function resolveEts(fromFile, spec) {
  if (!spec.startsWith('.')) {
    return null;
  }
  const abs = path.resolve(path.dirname(fromFile), spec);
  return abs.endsWith('.ets') ? abs : abs + '.ets';
}

function loadEts(file) {
  if (cache.has(file)) {
    return cache.get(file).exports;
  }
  const mod = { exports: {} };
  cache.set(file, mod);
  const code = transpile(file);
  const fn = new Function('exports', 'module', 'require', code);
  const req = (spec) => {
    const target = resolveEts(file, spec);
    if (target === null) {
      // VM 新增在线体检服务后，import 链会触到 @kit.* / libentry.so。
      // 这些只在线体检运行时用，VM 单测不调用，给空对象即可。
      if (typeof spec === 'string' && (spec.startsWith('@kit.') || spec.endsWith('.so'))) {
        return {};
      }
      // 系统库/native 模块（@kit.*、libentry.so）在 Node 里加载不到：
      // 给空对象，让被测模块能加载（用到具体 API 时由它自己的 try/catch 兜住）
      try {
        return require(spec);
      } catch (e) {
        return {};
      }
    }
    if (STUBS[target] !== undefined) {
      return STUBS[target];
    }
    if (!fs.existsSync(target)) {
      throw new Error('找不到模块: ' + spec + ' (from ' + file + ')');
    }
    return loadEts(target);
  };
  fn(mod.exports, mod, req);
  return mod.exports;
}

/* ═══════════ 2. 真机专属依赖的 stub ═══════════ */

/**
 * 内存假仓储：只实现 ViewModel 真正调到的那批方法，语义与 BookSourceRepository 对齐
 * （分组加/删用 core/BookSource 的 addGroup/removeGroup，避免两套口径）。
 */
function makeFakeRepository(initialSources) {
  const store = new Map();
  for (const source of initialSources) {
    store.set(source.bookSourceUrl, source);
  }
  const calls = {
    getAllSources: 0,
    setSourceEnabled: 0,
    setSourcesEnabled: 0,
    setSourceWeight: 0,
    updateSourceOrders: 0,
    updateSourceGroups: 0,
    updateSources: 0,
    addSource: 0,
    deleteSource: 0,
    deleteSources: 0,
    addSourceGroup: 0,
    removeSourceGroup: 0,
    renameGroup: 0,
    cleanInvalidGroups: 0,
  };
  const repo = {
    calls,
    store,
    async getAllSources() {
      calls.getAllSources += 1;
      return Array.from(store.values());
    },
    async getSourceCount() {
      return store.size;
    },
    async setSourceEnabled(url, enabled) {
      calls.setSourceEnabled += 1;
      const source = store.get(url);
      if (source) {
        source.enabled = enabled;
      }
    },
    async setExploreEnabled(url, enabled) {
      const source = store.get(url);
      if (source) {
        source.enabledExplore = enabled;
      }
    },
    async setSourcesEnabled(enabled, parts) {
      calls.setSourcesEnabled += 1;
      for (const part of parts) {
        const source = store.get(part.bookSourceUrl);
        if (source) {
          source.enabled = enabled;
        }
      }
    },
    async setSourceWeight(url, weight) {
      calls.setSourceWeight += 1;
      const source = store.get(url);
      if (!source) {
        return null;
      }
      source.weight = weight;
      return source;
    },
    async updateSourceOrders(parts) {
      calls.updateSourceOrders += 1;
      for (const part of parts) {
        const source = store.get(part.bookSourceUrl);
        if (source) {
          source.customOrder = part.customOrder;
        }
      }
    },
    async updateSourceOrder(url, order) {
      const source = store.get(url);
      if (source) {
        source.customOrder = order;
      }
    },
    async moveSourceToTop(url) {
      const source = store.get(url);
      if (!source) {
        return null;
      }
      let min = Infinity;
      for (const one of store.values()) {
        if (one.customOrder < min) {
          min = one.customOrder;
        }
      }
      source.customOrder = min - 1;
      return source.customOrder;
    },
    async moveSourceToBottom(url) {
      const source = store.get(url);
      if (!source) {
        return null;
      }
      let max = -Infinity;
      for (const one of store.values()) {
        if (one.customOrder > max) {
          max = one.customOrder;
        }
      }
      source.customOrder = max + 1;
      return source.customOrder;
    },
    async addSourceGroup(url, group) {
      calls.addSourceGroup += 1;
      const source = store.get(url);
      if (!source) {
        return null;
      }
      source.addGroup(group);
      return source;
    },
    async removeSourceGroup(url, group) {
      calls.removeSourceGroup += 1;
      const source = store.get(url);
      if (!source) {
        return null;
      }
      source.removeGroup(group);
      return source;
    },
    async updateSourceGroups(parts) {
      calls.updateSourceGroups += 1;
      for (const part of parts) {
        const source = store.get(part.bookSourceUrl);
        if (source) {
          source.bookSourceGroup = part.bookSourceGroup;
        }
      }
    },
    async renameGroup(from, to) {
      calls.renameGroup += 1;
      let changed = 0;
      for (const source of store.values()) {
        if (!source.hasGroup(from)) {
          continue;
        }
        const names = [];
        for (const name of source.bookSourceGroup.split(/[,，;；]/)) {
          const one = name.trim();
          if (one.length === 0) {
            continue;
          }
          const next = one === from ? to : one;
          if (names.indexOf(next) < 0) {
            names.push(next);
          }
        }
        source.bookSourceGroup = names.join(',');
        changed += 1;
      }
      return changed;
    },
    async cleanInvalidGroups(sources) {
      calls.cleanInvalidGroups += 1;
      let changed = 0;
      for (const source of sources) {
        const before = source.bookSourceGroup;
        source.removeInvalidGroups();
        if (source.bookSourceGroup !== before) {
          changed += 1;
        }
      }
      return changed;
    },
    async updateSources(sources) {
      calls.updateSources += 1;
      for (const source of sources) {
        store.set(source.bookSourceUrl, source);
      }
    },
    async updateSource(source) {
      store.set(source.bookSourceUrl, source);
    },
    async addSource(source) {
      calls.addSource += 1;
      store.set(source.bookSourceUrl, source);
      return source;
    },
    async deleteSource(url) {
      calls.deleteSource += 1;
      store.delete(url);
    },
    async deleteSources(sources) {
      calls.deleteSources += 1;
      for (const source of sources) {
        store.delete(source.bookSourceUrl);
      }
      return sources.length;
    },
    async deleteSourceParts(parts) {
      for (const part of parts) {
        store.delete(part.bookSourceUrl);
      }
      return parts.length;
    },
    async getSourceGroups() {
      const names = new Set();
      for (const source of store.values()) {
        for (const name of source.bookSourceGroup.split(/[,，;；]/)) {
          if (name.trim().length > 0) {
            names.add(name.trim());
          }
        }
      }
      return Array.from(names);
    },
  };
  return repo;
}

/** FileUtils stub：把「读文件 / 写文件」换成内存字符串 */
class FakeFileUtils {
  static isInited() {
    return FakeFileUtils.inited;
  }

  static filesDir() {
    return '/data/storage/el2/base/files';
  }

  static getPath(root, subPaths) {
    const parts = [root];
    for (const one of subPaths) {
      if (one !== undefined && one !== null && one.length > 0) {
        parts.push(one);
      }
    }
    return parts.join('/').replace(/\/+/g, '/');
  }

  static async exist(target) {
    return FakeFileUtils.files.has(target);
  }

  static async readTextAuto(target) {
    const text = FakeFileUtils.files.get(target);
    return text === undefined ? '' : text;
  }

  static async writeTextAtomic(target, text, charset) {
    if (!FakeFileUtils.writeOk) {
      return false;
    }
    FakeFileUtils.written = { path: target, text, charset };
    FakeFileUtils.files.set(target, text);
    return true;
  }
}
FakeFileUtils.inited = true;
FakeFileUtils.files = new Map();
FakeFileUtils.written = null;
FakeFileUtils.writeOk = true;

/** data/dao/BookSourceDao.ets stub：只提供数据结构 */
const daoStub = (() => {
  class BookSourcePartRow {
    constructor() {
      this.bookSourceUrl = '';
      this.bookSourceName = '';
      this.bookSourceGroup = '';
      this.customOrder = 0;
      this.enabled = true;
      this.enabledExplore = true;
      this.hasLoginUrl = false;
      this.lastUpdateTime = 0;
      this.respondTime = 180000;
      this.weight = 0;
      this.hasExploreUrl = false;
    }

    getDisPlayNameGroup() {
      if (this.bookSourceGroup.trim().length === 0) {
        return this.bookSourceName;
      }
      return `${this.bookSourceName} (${this.bookSourceGroup})`;
    }
  }

  return { BookSourcePartRow, BookSourceDao: class BookSourceDao {} };
})();

const STUBS = {
  '@kit.ArkData': { relationalStore: {} },
  '@kit.CoreFileKit': { fileIo: {} },
  '@kit.AbilityKit': { common: {} },
  [path.join(ETS, 'utils/FileUtils.ets')]: { FileUtils: FakeFileUtils },
  [path.join(ETS, 'net/HttpClient.ets')]: {
    HttpClient: {
      getText: async (url) => {
        throw new Error('STUB: 测试请给 importBookSourcesFromInput 传 fetcher');
      }
    }
  },
  [path.join(ETS, 'data/dao/BookSourceDao.ets')]: daoStub,
  [path.join(ETS, 'data/repository/BookSourceRepository.ets')]: {
    BookSourceRepository: class BookSourceRepository {
      constructor() {
        throw new Error('STUB: 测试请直接用 makeFakeRepository() 造的内存仓储');
      }
    },
  },
};

/* ═══════════ 3. ArkUI 全局（@Observed 转译后是普通函数调用） ═══════════ */

globalThis.Observed = (target) => target;
globalThis.AppStorage = { get: () => undefined, set: () => true };

/* ═══════════ 4. 断言框架 ═══════════ */

let pass = 0;
let fail = 0;

function ok(cond, label, extra) {
  if (cond) {
    pass++;
  } else {
    fail++;
    console.log('  FAIL: ' + label + (extra === undefined ? '' : ' -> ' +
      (typeof extra === 'string' ? extra : JSON.stringify(extra))));
  }
}

function eq(actual, expected, label) {
  ok(actual === expected, label, `期望 ${JSON.stringify(expected)}，实际 ${JSON.stringify(actual)}`);
}

function eqArray(actual, expected, label) {
  eq(JSON.stringify(actual), JSON.stringify(expected), label);
}

async function main() {

/* ═══════════ 5. 载入被测模块 ═══════════ */

const vmMod = loadEts(path.join(ETS, 'viewmodel/BookSourceViewModel.ets'));
const ioMod = loadEts(path.join(ETS, 'backup/BookSourceIO.ets'));
const checkerMod = loadEts(path.join(ETS, 'backup/BookSourceChecker.ets'));
const coreMod = loadEts(path.join(ETS, 'core/BookSource.ets'));

const {
  BookSourceViewModel, SourceRow, SourceImportOutcome, SourceExportOutcome,
  SourceGroupCleanOutcome, SourceGroupOption, SourceIssueLine,
  SourceSortMode, SourceStateFilter, SourceGroupDialogAction,
  SOURCE_GROUP_FILTER_ALL, SOURCE_GROUP_FILTER_UNGROUPED, SOURCE_GROUP_NONE_TEXT,
  SOURCE_WEIGHT_MIN, SOURCE_WEIGHT_MAX, SOURCE_EMPTY_TEXT, SOURCE_EMPTY_SEARCH_TEXT,
  SOURCE_EMPTY_FILTER_TEXT, SOURCE_UNNAMED_TEXT, SOURCE_CHECK_MAX_LINES,
  SOURCE_STATE_FILTER_LABELS, SOURCE_JSON_FILE_NAME, SOURCE_JSON_DIR_NAME,
  SOURCE_IMPORT_DETAIL_MAX,
} = vmMod;
const { BookSource, BOOK_SOURCE_TYPE_AUDIO, BOOK_SOURCE_TYPE_TEXT } = coreMod;
const { BookSourceMergeMode, planMerge, exportBookSources } = ioMod;
const { BookSourceChecker, BookSourceIssueLevel } = checkerMod;
const { StringUtils } = loadEts(path.join(ETS, 'utils/StringUtils.ets'));

/* ═══════════ 6. 造数据的工具 ═══════════ */

/** 造一条书源（默认字段填满，避免体检噪声） */
function src(url, name, group, weight, order, enabled) {
  const source = new BookSource();
  source.bookSourceUrl = url;
  source.bookSourceName = name;
  source.bookSourceGroup = group === undefined ? '' : group;
  source.weight = weight === undefined ? 0 : weight;
  source.customOrder = order === undefined ? 0 : order;
  source.enabled = enabled === undefined ? true : enabled;
  source.searchUrl = 'https://x.test/search?q={{key}}';
  source.ruleSearch.bookList = '.list';
  source.ruleSearch.bookUrl = '.url';
  source.ruleSearch.name = '.name';
  source.ruleSearch.author = '.author';
  source.ruleToc.chapterList = '.chapters';
  source.ruleToc.chapterName = '.title';
  source.ruleToc.chapterUrl = '.link';
  source.ruleContent.content = '.content';
  return source;
}

/** 造一条「哪都缺」的书源（体检必报 ERROR） */
function badSrc(url, name) {
  const source = new BookSource();
  source.bookSourceUrl = url;
  source.bookSourceName = name;
  return source;
}

/** 造一个可被 parseBookSources 读入的 legado 风格 JSON 文本 */
function importJson(items) {
  return JSON.stringify(items);
}

function importItem(url, name, group) {
  return {
    bookSourceUrl: url,
    bookSourceName: name,
    bookSourceGroup: group === undefined ? '' : group,
    bookSourceType: 0,
    enabled: true,
    weight: 0,
    searchUrl: 'https://y.test/s?q={{key}}',
    exploreUrl: '',
    ruleSearch: { bookList: '.list', bookUrl: '.url', name: '.name', author: '.author' },
    ruleToc: { chapterList: '.chapters', chapterName: '.title', chapterUrl: '.link' },
    ruleContent: { content: '.content' },
  };
}

/** 从行列表里取 url 序列 */
function urlsOf(rows) {
  return rows.map((row) => row.bookSourceUrl);
}

function namesOf(rows) {
  return rows.map((row) => row.name);
}

/* ═══════════ 7. 分组：切分 / 展示 / 归一 / 改名 / 移除 ═══════════ */
console.log('\n[1] 分组切分 / 展示 / 归一');
{
  const source = src('u://1', '源A', '玄幻, 都市;科幻，玄幻');
  eqArray(BookSourceViewModel.groupNamesOf(source), ['玄幻', '都市', '科幻', '玄幻'],
    '按 , ， ; ； 四种分隔符切分（保序、含重复）');
  eq(BookSourceViewModel.groupTextOf(source), '玄幻 · 都市 · 科幻 · 玄幻', '分组展示文案用 · 连接');
  eqArray(BookSourceViewModel.groupNamesOf(src('u://2', '源B', '   ')), [], '全空白的组串 → 空数组');
  eq(BookSourceViewModel.groupTextOf(src('u://2', '源B', '')), SOURCE_GROUP_NONE_TEXT, '无分组 → 未分组');
  eq(SOURCE_GROUP_NONE_TEXT, '未分组', '未分组文案字面');

  eq(BookSourceViewModel.normalizeGroupText(' A ,, B ;A'), 'A,B', '归一：去空白 / 去空项 / 去重');
  eq(BookSourceViewModel.normalizeGroupText(''), '', '空串归一还是空串');
  eq(BookSourceViewModel.normalizeGroupText('，；,A'), 'A', '只有分隔符 → 只剩有效名');
  ok(BookSourceViewModel.isGroupTextClean('A,B'), '已是干净格式');
  ok(!BookSourceViewModel.isGroupTextClean(' A ,, B ;A'), '带多余空白/空项/重复 → 不干净');

  eq(BookSourceViewModel.renameInGroupText('玄幻,都市', '玄幻', '仙侠'), '仙侠,都市', '分组改名');
  eq(BookSourceViewModel.renameInGroupText('玄幻,仙侠', '玄幻', '仙侠'), '仙侠', '改名撞车 → 去重');
  eq(BookSourceViewModel.removeFromGroupText('玄幻,都市', '玄幻'), '都市', '摘掉一个分组');
  eq(BookSourceViewModel.removeFromGroupText('玄幻', '玄幻'), '', '摘掉唯一分组 → 空串');

  const counts = BookSourceViewModel.groupCountMap([
    src('u://1', 'A', '玄幻'), src('u://2', 'B', '玄幻,都市'), src('u://3', 'C', ''),
  ]);
  eq(counts.get('玄幻'), 2, '分组计数：玄幻 2');
  eq(counts.get('都市'), 1, '分组计数：都市 1');
  eq(counts.size, 2, '未分组不计入分组计数');
  eq(BookSourceViewModel.countDirtyGroups([
    src('u://1', 'A', ' A ,, B '), src('u://2', 'B', '干净组'), src('u://3', 'C', '失效源'),
  ]), 2, '脏分组计数：格式脏 + 含失效标记');
}

/* ═══════════ 8. 过滤：分组 / 状态 / 关键字 ═══════════ */
console.log('\n[2] 过滤：分组 / 启用状态 / 关键字');
{
  const all = [
    src('u://1', '玄幻书源', '玄幻', 5, 1, true),
    src('u://2', '都市书源', '都市,玄幻', 0, 2, false),
    src('u://3', '未分组源', '', 0, 3, true),
  ];
  eq(BookSourceViewModel.filterSources(all, SOURCE_GROUP_FILTER_ALL, '',
    SourceStateFilter.ALL).length, 3, '全部 = 3');
  eqArray(urlsOf(BookSourceViewModel.filterSources(all, '玄幻', '', SourceStateFilter.ALL)),
    ['u://1', 'u://2'], '按分组过滤（一个源可属于多个分组）');
  eqArray(urlsOf(BookSourceViewModel.filterSources(all, SOURCE_GROUP_FILTER_UNGROUPED, '',
    SourceStateFilter.ALL)), ['u://3'], '仅未分组');
  eqArray(urlsOf(BookSourceViewModel.filterSources(all, SOURCE_GROUP_FILTER_ALL, '',
    SourceStateFilter.ENABLED)), ['u://1', 'u://3'], '仅启用');
  eqArray(urlsOf(BookSourceViewModel.filterSources(all, SOURCE_GROUP_FILTER_ALL, '',
    SourceStateFilter.DISABLED)), ['u://2'], '仅禁用');
  eqArray(urlsOf(BookSourceViewModel.filterSources(all, '玄幻', '',
    SourceStateFilter.ENABLED)), ['u://1'], '分组 + 状态 交叉过滤');
  eqArray(urlsOf(BookSourceViewModel.filterSources(all, SOURCE_GROUP_FILTER_ALL, '都市',
    SourceStateFilter.ALL)), ['u://2'], '关键字命中名称/分组');
  eqArray(urlsOf(BookSourceViewModel.filterSources(all, SOURCE_GROUP_FILTER_ALL, 'U://3',
    SourceStateFilter.ALL)), ['u://3'], '关键字命中地址（忽略大小写）');
  eq(BookSourceViewModel.filterSources(all, SOURCE_GROUP_FILTER_ALL, '不存在的词',
    SourceStateFilter.ALL).length, 0, '关键字无命中');
  eq(BookSourceViewModel.matchGroup(all[2], SOURCE_GROUP_FILTER_UNGROUPED), true, 'matchGroup 未分组');
  eq(BookSourceViewModel.matchGroup(all[0], SOURCE_GROUP_FILTER_ALL), true, 'matchGroup 全部');
}

/* ═══════════ 9. 排序：五种方式 + 稳定性 ═══════════ */
console.log('\n[3] 排序：权重 / 手动顺序 / 名称 / 响应时间');
{
  const list = [
    src('u://a', '丙源', '', 0, 3, true),
    src('u://b', '甲源', '', 9, 2, true),
    src('u://c', '乙源', '', 5, 1, true),
    src('u://d', '丁源', '', 5, 4, true),
  ];
  eqArray(urlsOf(BookSourceViewModel.sortSources(list, SourceSortMode.WEIGHT_DESC)),
    ['u://b', 'u://c', 'u://d', 'u://a'], '权重降序；同权重按 customOrder 升序');
  eqArray(urlsOf(BookSourceViewModel.sortSources(list, SourceSortMode.WEIGHT_ASC)),
    ['u://a', 'u://c', 'u://d', 'u://b'], '权重升序；同权重按 customOrder');
  eqArray(urlsOf(BookSourceViewModel.sortSources(list, SourceSortMode.CUSTOM_ORDER)),
    ['u://c', 'u://b', 'u://a', 'u://d'], '手动顺序升序');
  // StringUtils.cnCompare：汉字按拼音（不是 UTF-16 码位）—— 丙(bing) < 丁(ding) < 甲(jia) < 乙(yi)
  eqArray(urlsOf(BookSourceViewModel.sortSources(list, SourceSortMode.NAME)),
    ['u://a', 'u://d', 'u://b', 'u://c'], '名称按拼音序：丙 丁 甲 乙');
  // 不改入参
  eqArray(urlsOf(list), ['u://a', 'u://b', 'u://c', 'u://d'], 'sortSources 不改入参');

  const respond = [
    src('u://x', 'X', '', 0, 1, true),
    src('u://y', 'Y', '', 0, 2, true),
    src('u://z', 'Z', '', 0, 3, true),
  ];
  respond[0].respondTime = 900;
  respond[1].respondTime = 0;          // 没测过
  respond[2].respondTime = 300;
  eqArray(urlsOf(BookSourceViewModel.sortSources(respond, SourceSortMode.RESPOND_TIME)),
    ['u://z', 'u://x', 'u://y'], '响应时间升序；没测过的排最后');
  eq(BookSourceViewModel.respondRank(0) > 1000000, true, 'respondRank 把 0 排到最后');

  eq(BookSourceViewModel.sortLabel(SourceSortMode.WEIGHT_DESC), '权重从高到低', '排序文案 1');
  eq(BookSourceViewModel.sortLabel(SourceSortMode.CUSTOM_ORDER), '手动顺序', '排序文案 2');
  eq(BookSourceViewModel.sortLabel(SourceSortMode.RESPOND_TIME), '响应最快', '排序文案 3');
}

/* ═══════════ 10. 行投影 / 权重夹取 / 类型名 ═══════════ */
console.log('\n[4] 行投影 / 权重夹取 / 类型名');
{
  const source = src('u://1', '', '玄幻', 7, 2, false);
  source.bookSourceType = BOOK_SOURCE_TYPE_AUDIO;
  source.respondTime = 500;
  const row = BookSourceViewModel.rowOf(source, true, 3);
  eq(row.name, SOURCE_UNNAMED_TEXT, '空名兜底「未命名书源」');
  eq(row.groupText, '玄幻', '行分组文案');
  eq(row.groupNames.length, 1, '行分组数组');
  eq(row.enabled, false, '行启用态');
  eq(row.weight, 7, '行权重');
  eq(row.isSelected, true, '行选中态');
  eq(row.isUngrouped, false, '有分组 → 不是未分组');
  eq(row.index, 3, '行序号');
  eq(row.typeName, '音频', '类型名：音频');
  eq(row.metaText, '音频 · 权重 7 · 500 ms', '副标题：类型 · 权重 · 响应');
  eq(BookSourceViewModel.typeNameOf(BOOK_SOURCE_TYPE_TEXT), '文本', '类型名：文本');
  eq(BookSourceViewModel.typeNameOf(9), '类型 9', '未知类型兜底');

  const copy = row.copy();
  copy.weight = 100;
  eq(row.weight, 7, 'copy() 是深拷贝（改副本不影响原行）');
  eqArray(copy.groupNames, row.groupNames, 'copy() 分组数组内容一致');

  eq(BookSourceViewModel.clampWeight(1000), SOURCE_WEIGHT_MAX, '权重上限夹取');
  eq(BookSourceViewModel.clampWeight(-1000), SOURCE_WEIGHT_MIN, '权重下限夹取');
  eq(BookSourceViewModel.clampWeight(3.7), 4, '权重取整');
  eq(BookSourceViewModel.clampWeight(NaN), 0, 'NaN 权重归 0');

  const part = BookSourceViewModel.partRowOf(source);
  eq(part.bookSourceUrl, 'u://1', 'partRow 地址');
  eq(part.weight, 7, 'partRow 权重');
  eq(part.enabled, false, 'partRow 启用态');
  eq(part.bookSourceGroup, '玄幻', 'partRow 分组');
}

/* ═══════════ 11. 列表加载 / 分组下拉 / 空态 ═══════════ */
console.log('\n[5] 加载 / 分组下拉 / 空态文案');
{
  const repo = makeFakeRepository([
    src('u://1', 'A源', '玄幻', 3, 1, true),
    src('u://2', 'B源', '都市', 1, 2, false),
    src('u://3', 'C源', '', 0, 3, true),
  ]);
  const vm = new BookSourceViewModel(repo);
  await vm.loadSources();
  eq(vm.loadedOnce, true, '加载过');
  eq(vm.totalCount, 3, '全量 3');
  eq(vm.visibleCount, 3, '可见 3');
  eq(vm.enabledCount, 2, '启用 2');
  eq(vm.disabledCount, 1, '禁用 1');
  eq(vm.isEmpty, false, '非空');
  eq(vm.headerSubtitle(), '启用 2 / 共 3', '副标题：启用 / 共');
  eq(vm.headerTitle(), '全部书源', '标题：全部书源');
  const titles = vm.groupOptions.map((o) => o.title);
  ok(titles[0] === '全部书源' && titles[titles.length - 1] === '未分组',
    '分组下拉结构：全部在最前、未分组在最后', JSON.stringify(titles));
  const middles = titles.slice(1, titles.length - 1);
  let sortedOk = true;
  for (let i = 1; i < middles.length; i++) {
    if (StringUtils.cnCompare(middles[i - 1], middles[i]) > 0) {
      sortedOk = false;
    }
  }
  ok(sortedOk, '中间的分组按 cnCompare 升序', JSON.stringify(middles));
  eq(middles.length, 2, '两个自定义分组都进了下拉');
  eq(vm.groupOptions[0].count, 3, '「全部」计数 3');
  eq(vm.groupOptions[1].count, 1, '「都市」计数 1');
  eq(vm.groupOptions[3].count, 1, '「未分组」计数 1');
  eq(vm.dirtyGroupTotal, 0, '没有脏分组');

  vm.setGroupFilter('玄幻');
  eq(vm.visibleCount, 1, '按分组过滤后可见 1');
  eq(vm.headerTitle(), '玄幻', '标题跟随分组');
  vm.setGroupFilter(SOURCE_GROUP_FILTER_UNGROUPED);
  eq(vm.visibleCount, 1, '未分组过滤后可见 1');
  eq(vm.headerTitle(), SOURCE_GROUP_NONE_TEXT, '标题：未分组');
  vm.setGroupFilter(SOURCE_GROUP_FILTER_ALL);

  vm.setStateFilter(SourceStateFilter.ENABLED);
  eq(vm.visibleCount, 2, '仅启用 → 2');
  vm.setStateFilter(SourceStateFilter.DISABLED);
  eq(vm.visibleCount, 1, '仅禁用 → 1');
  eq(vm.stateFilterIndex(), 2, '分段下标与筛选同步');
  vm.setStateFilter(SourceStateFilter.ALL);

  vm.setKeyword('B源');
  eq(vm.visibleCount, 1, '关键字过滤');
  eq(vm.rows[0].bookSourceUrl, 'u://2', '命中的是 B源');
  vm.setKeyword('没有这个');
  eq(vm.isEmpty, true, '无命中 → 空');
  eq(vm.emptyText, SOURCE_EMPTY_SEARCH_TEXT, '空态文案：搜索无结果');
  eq(vm.shouldShowEmpty(), true, '空态该画');
  vm.clearKeyword();
  eq(vm.emptyText, SOURCE_EMPTY_TEXT, '空态文案回到「还没有书源」');

  vm.setStateFilter(SourceStateFilter.DISABLED);
  vm.setKeyword('不存在');
  eq(vm.emptyText, SOURCE_EMPTY_SEARCH_TEXT, '搜索优先于筛选文案');
  vm.setKeyword('');
  eq(vm.emptyText, SOURCE_EMPTY_FILTER_TEXT, '只有筛选 → 筛选空态文案');
  vm.setStateFilter(SourceStateFilter.ALL);

  // 没有注入仓储时动作必须显式失败，不能静默
  const bare = new BookSourceViewModel(null);
  eq(bare.hasRepository(), false, '无仓储 hasRepository=false');
  let threw = false;
  try {
    await bare.loadSources();
  } catch (e) {
    threw = true;
  }
  ok(threw === false, 'loadSources 内部吞掉仓储错误（写进 loadError）');
  eq(bare.loadError.length > 0, true, 'loadError 有内容');
}

/* ═══════════ 12. 单条开关：就地更新，不重拉全量 ═══════════ */
console.log('\n[6] 单条开关：就地更新（不重拉全量）');
{
  const repo = makeFakeRepository([
    src('u://1', 'A源', '玄幻', 3, 1, true),
    src('u://2', 'B源', '', 1, 2, true),
  ]);
  const vm = new BookSourceViewModel(repo);
  await vm.loadSources();
  const before = repo.calls.getAllSources;
  const untouchedRow = vm.rows[1];

  await vm.setEnabled('u://1', false);
  eq(repo.calls.setSourceEnabled, 1, '写库一次 setSourceEnabled');
  eq(repo.calls.getAllSources, before, '**没有**重拉全量');
  eq(vm.rows[0].enabled, false, '行立即变成禁用');
  eq(vm.findSource('u://1').enabled, false, '实体内存已同步');
  eq(vm.rows[1], untouchedRow, '其它行对象没被替换（局部刷新）');
  eq(vm.enabledCount, 1, '启用计数同步');
  eq(vm.rows[0].metaText, '文本 · 权重 3 · 180000 ms', '行的副标题跟着重建');

  await vm.toggleEnabled('u://1');
  eq(vm.rows[0].enabled, true, 'toggle 回来');
  const same = await vm.setEnabled('u://1', true);
  eq(same, true, '幂等：本来就是启用');
  eq(repo.calls.setSourceEnabled, 2, '幂等时不重复写库');

  // 状态筛选把该行屏蔽掉时必须重建（行要消失）
  vm.setStateFilter(SourceStateFilter.ENABLED);
  await vm.setEnabled('u://2', false);
  eq(vm.visibleCount, 1, '仅启用视图下禁用一条后只剩 1 行');
  eq(vm.rows[0].bookSourceUrl, 'u://1', '留下的是仍启用的那条');
  vm.setStateFilter(SourceStateFilter.ALL);

  eq(await vm.setEnabled('u://不存在', true), false, '不存在的 url 返回 false');
  eq(await vm.toggleEnabled('u://不存在'), false, 'toggle 不存在也返回 false');
}

/* ═══════════ 13. 权重调整 ═══════════ */
console.log('\n[7] 权重：设权重 / 上移下移 / 排序联动');
{
  const repo = makeFakeRepository([
    src('u://1', 'A源', '', 0, 1, true),
    src('u://2', 'B源', '', 0, 2, true),
  ]);
  const vm = new BookSourceViewModel(repo);
  await vm.loadSources();
  eq(vm.sortMode, SourceSortMode.WEIGHT_DESC, '默认权重降序');

  eq(await vm.increaseWeight('u://1'), 1, '权重 +1');
  eq(vm.rows[0].bookSourceUrl, 'u://1', '权重排序下 +1 后跑到最前');
  eq(vm.rows[0].weight, 1, '行权重已更新');
  eq(await vm.decreaseWeight('u://1'), 0, '权重 -1 回到 0');
  eq(await vm.setWeight('u://2', 999), SOURCE_WEIGHT_MAX, '超上限被夹到 MAX');
  eq(await vm.setWeight('u://2', -999), SOURCE_WEIGHT_MIN, '超下限被夹到 MIN');
  eq(await vm.setWeight('u://2', 5), 5, '设权重 5');
  eq(repo.store.get('u://2').weight, 5, '写库落到假仓储');
  eq(vm.rows[0].bookSourceUrl, 'u://2', '权重 5 排到最前');

  // 非权重排序时只换一行，不整表重排
  vm.setSortMode(SourceSortMode.NAME);
  const snapshot = vm.rows.slice();
  await vm.setWeight('u://2', 0);
  eq(vm.rows.length, snapshot.length, '行数不变');
  eq(vm.rows[0].bookSourceUrl, snapshot[0].bookSourceUrl, '名称排序下顺序不变');
  eq(vm.rows[0].weight, 0, '但权重字段已刷新');

  // 手动顺序上下移
  vm.setSortMode(SourceSortMode.CUSTOM_ORDER);
  eqArray(urlsOf(vm.rows), ['u://1', 'u://2'], '手动顺序初始');
  eq(await vm.moveSourceBy('u://1', true), false, '第一条上移 → false（到顶）');
  eq(await vm.moveSourceBy('u://2', false), false, '最后一条下移 → false（到底）');
  eq(await vm.moveSourceBy('u://2', true), true, '第二条上移 → true');
  eqArray(urlsOf(vm.rows), ['u://2', 'u://1'], '上移后顺序交换');
  eq(repo.store.get('u://2').customOrder, 1, 'customOrder 交换落库');
  eq(repo.store.get('u://1').customOrder, 2, '另一半也交换落库');
  eq(await vm.moveSourceBy('u://不存在', true), false, '不存在的 url → false');

  // 同序兜底：两条 customOrder 相同也能换
  repo.store.get('u://1').customOrder = 7;
  repo.store.get('u://2').customOrder = 7;
  vm.rebuildVisible();
  eq(await vm.moveSourceBy('u://1', false), true, '同序也能下移（整体重编号）');
  eq(repo.store.get('u://1').customOrder, 2, '重编号后 A 在第 2 位');
  eq(repo.store.get('u://2').customOrder, 1, '重编号后 B 在第 1 位');

  eq(await vm.moveToEdge('u://1', true), true, '置顶');
  vm.setSortMode(SourceSortMode.CUSTOM_ORDER);
  eq(vm.rows[0].bookSourceUrl, 'u://1', '置顶后排第一');
  eq(await vm.moveToEdge('u://1', false), true, '置底');
  eq(vm.rows[vm.rows.length - 1].bookSourceUrl, 'u://1', '置底后排最后');
}

/* ═══════════ 13b. 拖拽排序：任意位置移动 ═══════════ */
console.log('\n[7b] 拖拽排序：moveSourceTo');
{
  const repo = makeFakeRepository([
    src('u://1', 'A源', '', 0, 1, true),
    src('u://2', 'B源', '', 0, 2, true),
    src('u://3', 'C源', '', 0, 3, true),
    src('u://4', 'D源', '', 0, 4, true),
  ]);
  const vm = new BookSourceViewModel(repo);
  await vm.loadSources();
  vm.setSortMode(SourceSortMode.CUSTOM_ORDER);
  eqArray(urlsOf(vm.rows), ['u://1', 'u://2', 'u://3', 'u://4'], '初始手动顺序');

  eq(await vm.moveSourceTo('u://4', 'u://1'), true, '末行拖到首行 → true');
  eqArray(urlsOf(vm.rows), ['u://4', 'u://1', 'u://2', 'u://3'], '拖拽后顺序');
  eq(repo.store.get('u://4').customOrder, 1, '被拖行 customOrder=1');
  eq(repo.store.get('u://3').customOrder, 4, '顺延行 customOrder=4');
  eq(repo.calls.updateSourceOrders, 1, '整批只落库一次');

  eq(await vm.moveSourceTo('u://2', 'u://3'), true, '中间两行互换');
  eqArray(urlsOf(vm.rows), ['u://4', 'u://1', 'u://3', 'u://2'], '再次拖拽顺序');
  eq(repo.calls.updateSourceOrders, 2, '第二次拖拽也落库一次');

  eq(await vm.moveSourceTo('u://1', 'u://1'), false, '拖到自己 → false');
  eq(await vm.moveSourceTo('u://不存在', 'u://1'), false, '源不存在 → false');
  eq(await vm.moveSourceTo('u://1', 'u://不存在'), false, '目标不存在 → false');
}

/* ═══════════ 14. 多选：全选 / 反选 / 裁剪 / 批量 ═══════════ */
console.log('\n[8] 多选：全选 / 反选 / 裁剪 / 批量启停 / 批量删除');
{
  const repo = makeFakeRepository([
    src('u://1', 'A源', '玄幻', 0, 1, true),
    src('u://2', 'B源', '玄幻', 0, 2, true),
    src('u://3', 'C源', '都市', 0, 3, true),
  ]);
  const vm = new BookSourceViewModel(repo);
  await vm.loadSources();
  vm.setSortMode(SourceSortMode.CUSTOM_ORDER);

  eq(vm.isEditMode, false, '初始不是多选态');
  vm.toggleSelect('u://1');
  eq(vm.selectedCount, 1, '选中 1');
  eq(vm.isSelected('u://1'), true, 'isSelected');
  eq(vm.rows[0].isSelected, true, '行标记同步');
  vm.toggleSelect('u://1');
  eq(vm.selectedCount, 0, '再点一次取消选中');

  vm.enterEditMode();
  eq(vm.isEditMode, true, '进入多选');
  eq(vm.headerTitle(), '选择书源', '多选空标题');
  vm.toggleSelect('u://2');
  eq(vm.headerTitle(), '已选 1 项', '多选标题显示数量');

  vm.selectAll();
  eq(vm.selectedCount, 3, '全选 3');
  eq(vm.isAllSelected, true, 'isAllSelected');
  vm.invertSelection();
  eq(vm.selectedCount, 0, '反选全不选');
  vm.toggleSelect('u://1');
  vm.invertSelection();
  eqArray(vm.selectedUrls.slice().sort(), ['u://2', 'u://3'], '反选 = 除已选之外的全部');

  // 切分组会清空选中（与书架页一致：换视图不带着不可见的选中项走）
  vm.setGroupFilter('玄幻');
  eq(vm.selectedCount, 0, '切分组会清空选中');
  eq(vm.visibleCount, 2, '玄幻分组下可见 2 条');
  vm.setGroupFilter(SOURCE_GROUP_FILTER_ALL);

  // 绕过 setter 直接改筛选条件时，rebuildVisible 的裁剪逻辑生效
  vm.selectedUrls = ['u://2', 'u://3'];
  vm.groupFilter = '玄幻';
  vm.rebuildVisible();
  eqArray(vm.selectedUrls.slice().sort(), ['u://2'], 'rebuildVisible 把不可见的选中项裁掉');
  eq(vm.selectedCount, 1, '裁剪后选中数同步');
  vm.groupFilter = SOURCE_GROUP_FILTER_ALL;
  vm.rebuildVisible();

  // 批量启用/禁用
  vm.selectAll();
  eq(await vm.setSelectedEnabled(false), 3, '批量禁用 3 条');
  eq(repo.calls.setSourcesEnabled, 1, '批量接口只调一次');
  eq(vm.enabledCount, 0, '全部禁用');
  eq(vm.isEditMode, false, '批量结束后退出多选');
  eq(vm.selectedCount, 0, '选中清空');

  // 批量删除
  vm.enterEditMode();
  vm.toggleSelect('u://1');
  vm.toggleSelect('u://3');
  eq(await vm.deleteSelected(), 2, '批量删除 2 条');
  eq(vm.totalCount, 1, '删完只剩 1');
  eqArray(urlsOf(vm.rows), ['u://2'], '剩下的就是没选的那条');
  eq(repo.store.size, 1, '假仓储里也只剩 1');
  eq(vm.isEditMode, false, '删除后退出多选');

  // 空选中批量操作是 0，不碰 DB
  const before = repo.calls.setSourcesEnabled;
  eq(await vm.setSelectedEnabled(true), 0, '空选中批量启用 → 0');
  eq(await vm.deleteSelected(), 0, '空选中批量删除 → 0');
  eq(repo.calls.setSourcesEnabled, before, '空选中不调批量接口');
}

/* ═══════════ 14b. 在线体检自动禁用 ═══════════ */
console.log('\n[8b] 在线体检：不通过的源自动禁用');
{
  const repo = makeFakeRepository([
    src('u://ok', '可用源', '玄幻', 1, 1, true),
    src('u://bad1', '坏源1', '玄幻', 1, 2, true),
    src('u://bad2', '坏源2', '都市', 1, 3, true),
    src('u://off', '本来就禁用的', '都市', 1, 4, false),
  ]);
  const vm = new BookSourceViewModel(repo);
  await vm.loadSources();

  // 体检汇总：bad1 搜索失败、bad2 正文失败、ok 全通过、off 未参与
  const summary = {
    total: 3,
    rows: [
      { sourceUrl: 'u://ok', sourceName: '可用源', items: [{ key: 'search', status: 'pass' }] },
      { sourceUrl: 'u://bad1', sourceName: '坏源1', items: [{ key: 'search', status: 'fail' }] },
      { sourceUrl: 'u://bad2', sourceName: '坏源2',
        items: [{ key: 'search', status: 'pass' }, { key: 'content', status: 'fail' }] },
    ],
  };
  const before = repo.calls.setSourcesEnabled;
  eq(await vm.applyAutoDisable(summary), 2, '禁用 2 个不可用源');
  eq(repo.calls.setSourcesEnabled, before + 1, '走一次批量接口（不是逐条写）');
  eq(repo.store.get('u://bad1').enabled, false, '坏源1 已写库禁用');
  eq(repo.store.get('u://bad2').enabled, false, '坏源2 已写库禁用');
  eq(repo.store.get('u://ok').enabled, true, '可用源不受影响');
  eq(vm.enabledCount, 1, '启用计数同步（只剩 1 个）');
  eq(vm.lastMessage, '已自动禁用 2 个不可用书源', '状态栏提示');

  // 幂等：同一份汇总再跑一次，已经禁用的不再重复计入
  eq(await vm.applyAutoDisable(summary), 0, '重复体检不会重复禁用');
  // 没有不可用源 → 一次也不写库
  const before2 = repo.calls.setSourcesEnabled;
  eq(await vm.applyAutoDisable({ total: 1, rows: [
    { sourceUrl: 'u://ok', sourceName: '可用源', items: [{ key: 'search', status: 'pass' }] },
  ] }), 0, '全部通过 → 禁用 0 个');
  eq(repo.calls.setSourcesEnabled, before2, '全部通过时不碰批量接口');
}

/* ═══════════ 14c. 在线体检结果面板：行数上限 + 批量刷新（防 OOM） ═══════════ */
console.log('\n[8c] 在线体检：结果行批量刷新与上限');
{
  const repo = makeFakeRepository([src('u://1', 'A源', '', 1, 1, true)]);
  const vm = new BookSourceViewModel(repo);

  // 批量刷新：攒够 20 条才提交一次，不逐条触发 ArkUI 重建
  gm: {
    for (let i = 0; i < 19; i++) {
      vm.pushOnlineLine(`line-${i}`);
    }
    eq(vm.onlineCheckLines.length, 0, '未攒满一批不提交');
    vm.pushOnlineLine('line-19');
    eq(vm.onlineCheckLines.length, 20, '攒满 20 条提交一次');
  }

  // 手动 flush 会把剩余缓冲补上
  vm.pushOnlineLine('tail-1');
  vm.pushOnlineLine('tail-2');
  vm.flushOnlineLines();
  eq(vm.onlineCheckLines.length, 22, 'flush 补上剩余 2 条');

  // 上限：全扫几千源时只保留最近 300 行
  for (let i = 0; i < 1000; i++) {
    vm.pushOnlineLine(`bulk-${i}`);
  }
  vm.flushOnlineLines();
  eq(vm.onlineCheckLines.length, BookSourceViewModel.ONLINE_CHECK_MAX_LINES,
    `结果行上限 ${BookSourceViewModel.ONLINE_CHECK_MAX_LINES}（否则 UI 会被撑爆）`);
  ok(vm.onlineCheckLines[vm.onlineCheckLines.length - 1].indexOf('bulk-999') >= 0,
    '保留的是最近的（末尾是最新一行）');

  // 单行文本也要截断，失败详情可能很长
  const longLine = 'x'.repeat(500);
  vm.pushOnlineLine(longLine);
  vm.flushOnlineLines();
  const last = vm.onlineCheckLines[vm.onlineCheckLines.length - 1];
  eq(last.length, BookSourceViewModel.ONLINE_LINE_MAX_CHARS + 1, '单行截断到上限 + 省略号');
  ok(last.endsWith('…'), '截断后带省略号');

  // flush 空缓冲是 no-op
  const beforeLen = vm.onlineCheckLines.length;
  vm.flushOnlineLines();
  eq(vm.onlineCheckLines.length, beforeLen, '空缓冲 flush 不改状态');
}

/* ═══════════ 15. 分组操作：加 / 移除 / 改 / 改名 / 删除 / 清理 ═══════════ */
console.log('\n[9] 分组：加 / 移除 / 批量改 / 改名 / 删除 / 脏清理');
{
  const repo = makeFakeRepository([
    src('u://1', 'A源', '玄幻', 0, 1, true),
    src('u://2', 'B源', ' A ,, 玄幻 ', 0, 2, true),
    src('u://3', 'C源', '', 0, 3, true),
  ]);
  const vm = new BookSourceViewModel(repo);
  await vm.loadSources();

  // 加分组（选中）
  vm.enterEditMode();
  vm.toggleSelect('u://3');
  eq(await vm.addGroupToSelected('都市'), 1, '给 1 条加分组');
  eq(vm.findSource('u://3').bookSourceGroup, '都市', '分组已写入');
  eq(vm.isEditMode, false, '加完退出多选');
  ok(vm.groupOptions.map((o) => o.name).indexOf('都市') >= 0, '下拉里出现新分组');

  // 已是该分组 → 不重复加
  eq(await vm.addGroupToUrls(['u://3'], '都市'), 0, '已有该分组 → 0 条改动');
  // 没有选中 → 只登记临时分组名
  const before = vm.groupOptions.length;
  eq(await vm.addGroupToUrls([], '科幻'), 0, '无书源时不改动数据');
  eq(vm.groupOptions.length, before + 1, '只在下拉里登记临时分组');

  // 移除分组
  eq(await vm.removeGroupFromUrls(['u://1'], '玄幻'), 1, '从玄幻移除 1 条');
  eq(vm.findSource('u://1').bookSourceGroup, '', '移除干净 → 空串');

  // 批量改分组（替换语义）
  eq(await vm.setGroupForUrls(['u://1', 'u://3'], '历史'), 2, '批量改到「历史」');
  eq(vm.findSource('u://1').bookSourceGroup, '历史', '替换而不是追加');
  eq(vm.findSource('u://3').bookSourceGroup, '历史', '第二条也改了');
  eq(repo.calls.updateSourceGroups >= 1, true, '批量写分组走 updateSourceGroups');

  // 分组改名（整库）
  const renamed = await vm.renameGroup('历史', '史书');
  eq(renamed, 2, '改名影响 2 条');
  eq(vm.findSource('u://1').bookSourceGroup, '史书', '内存镜像也改名了');
  eq(vm.findSource('u://3').bookSourceGroup, '史书', '第二条同步改名');
  eq(await vm.renameGroup('史书', ''), 0, '新名为空 → 拒绝');
  eq(await vm.renameGroup('史书', '史书'), 0, '同名 → 拒绝');

  // 脏分组清理：先把 B源 弄脏
  repo.store.get('u://2').bookSourceGroup = ' A ,, 玄幻 ;失效 ';
  vm.rebuildVisible();
  ok(vm.dirtyGroupTotal > 0, '有脏分组待清理');
  const outcome = await vm.cleanDirtyGroups();
  ok(outcome.normalized >= 1, '归一至少 1 条');
  eq(vm.findSource('u://2').bookSourceGroup, 'A,玄幻', '归一 + 摘掉「失效」分组');
  eq(vm.dirtyGroupTotal, 0, '清理完不再脏');
  eq(outcome.summaryText().length > 0, true, '清理结果有文案');
  ok(repo.calls.updateSources >= 1, '归一写库走 updateSources');
  eq(repo.calls.cleanInvalidGroups, 1, '失效分组走 Repository.cleanInvalidGroups');

  // 删除分组：把所有书源里的该分组摘掉
  eq(await vm.deleteGroup('史书'), 2, '删除分组影响 2 条');
  eq(vm.findSource('u://1').bookSourceGroup, '', '分组名已从源上摘掉');
  ok(vm.groupOptions.map((o) => o.name).indexOf('史书') < 0, '删掉的分组不再出现在下拉里');
  eq(await vm.deleteGroup(''), 0, '空分组名 → 0');

  // 分组弹窗分派
  vm.enterEditMode();
  vm.toggleSelect('u://1');
  vm.openGroupDialog(SourceGroupDialogAction.SET_GROUP, '');
  eq(vm.groupDialogVisible, true, '弹窗打开');
  ok(vm.groupDialogTitle.indexOf('改分组') >= 0, '弹窗标题：改分组');
  vm.setGroupDialogInput('推理');
  eq(await vm.confirmGroupDialog(), 1, '弹窗确认改到「推理」');
  eq(vm.groupDialogVisible, false, '确认后弹窗关闭');
  eq(vm.findSource('u://1').bookSourceGroup, '推理', '弹窗改分组生效');

  vm.openGroupDialogForSource(SourceGroupDialogAction.ADD_GROUP, '', 'u://2');
  vm.setGroupDialogInput('推理');
  eq(await vm.confirmGroupDialog(), 1, '单条「加入分组」');
  eq(vm.findSource('u://2').bookSourceGroup, 'A,玄幻,推理', '追加到已有分组之后');

  vm.openGroupDialog(SourceGroupDialogAction.RENAME, '推理');
  eq(vm.groupDialogInput, '推理', '重命名弹窗预填旧名');
  vm.setGroupDialogInput('悬疑');
  eq(await vm.confirmGroupDialog(), 2, '重命名影响 2 条');
  eq(vm.findSource('u://1').bookSourceGroup, '悬疑', '重命名生效 1');
  eq(vm.findSource('u://2').bookSourceGroup, 'A,玄幻,悬疑', '重命名生效 2');

  vm.openGroupDialogForSource(SourceGroupDialogAction.REMOVE_GROUP, '悬疑', 'u://1');
  eq(await vm.confirmGroupDialog(), 1, '单条从分组移除');
  eq(vm.findSource('u://1').bookSourceGroup, '', '移除后为空');
}

/* ═══════════ 16. 导入：三种去重模式 + 结果汇总 ═══════════ */
console.log('\n[10] 导入：OVERWRITE / SKIP / DUPLICATE + 结果汇总');
{
  /** 造一次导入（同一个文件，三种模式各跑一遍） */
  async function runImport(mode) {
    const repo = makeFakeRepository([
      src('u://1', '旧源一', '玄幻', 0, 1, true),
      src('u://2', '旧源二', '', 0, 2, true),
    ]);
    const vm = new BookSourceViewModel(repo);
    await vm.loadSources();
    const text = importJson([
      importItem('u://1', '新源一', '玄幻'),
      importItem('u://2', '新源二', '都市'),
      importItem('u://3', '新源三', ''),
      importItem('u://4', '新源四', '玄幻'),
      importItem('u://5', '新源五', ''),
    ]);
    const file = `/data/bookSource/${mode}.json`;
    FakeFileUtils.files.set(file, text);
    const outcome = await vm.importFromFile(file, mode);
    return { repo, vm, outcome };
  }

  // ① 覆盖
  {
    const { vm, outcome } = await runImport(BookSourceMergeMode.OVERWRITE);
    eq(outcome.inserted, 3, '覆盖模式：新增 3');
    eq(outcome.updated, 2, '覆盖模式：更新 2');
    eq(outcome.skipped, 0, '覆盖模式：跳过 0');
    eq(outcome.duplicated, 0, '覆盖模式：副本 0');
    eq(outcome.failed, 0, '覆盖模式：失败 0');
    eq(outcome.total, 5, '覆盖模式：总数 5');
    eq(outcome.hasChanges(), true, '覆盖模式有改动');
    eq(outcome.summaryText(),
      '覆盖同源：共 5 条，新增 3，更新 2，跳过 0，副本 0，失败 0', '覆盖模式摘要文案');
    eq(vm.totalCount, 5, '导入后列表 5 条');
    eq(vm.findSource('u://1').bookSourceName, '新源一', '覆盖模式把旧名换了');
    eq(outcome.updatedNames.indexOf('新源一') >= 0, true, '明细里有更新项');
    eq(outcome.insertedNames.indexOf('新源三') >= 0, true, '明细里有新增项');
    ok(outcome.detailLines().length > 0, '明细行非空');
  }

  // ② 跳过
  {
    const { vm, outcome } = await runImport(BookSourceMergeMode.SKIP);
    eq(outcome.inserted, 3, '跳过模式：新增 3');
    eq(outcome.updated, 0, '跳过模式：更新 0');
    eq(outcome.skipped, 2, '跳过模式：跳过 2');
    eq(outcome.total, 5, '跳过模式：总数 5');
    eq(vm.findSource('u://1').bookSourceName, '旧源一', '跳过模式保留旧数据');
    eq(outcome.skippedNames.length, 2, '跳过明细 2 条');
    ok(outcome.skippedNames[0].indexOf('库里已有') >= 0, '跳过原因：库里已有');
    eq(vm.totalCount, 5, '跳过模式最终 5 条');
  }

  // ③ 新建副本
  {
    const { repo, vm, outcome } = await runImport(BookSourceMergeMode.DUPLICATE);
    eq(outcome.inserted, 3, '副本模式：新增 3');
    eq(outcome.duplicated, 2, '副本模式：副本 2');
    eq(outcome.skipped, 0, '副本模式：跳过 0');
    eq(vm.totalCount, 7, '副本模式最终 7 条（原 2 + 新 3 + 副本 2）');
    eq(repo.store.size, 7, '假仓储也是 7 条');
    eq(vm.findSource('u://1').bookSourceName, '旧源一', '原书源不受影响');
    const copyUrls = Array.from(repo.store.keys()).filter((url) => url.indexOf('#legado-copy-') >= 0);
    eq(copyUrls.length, 2, '副本 url 带 #legado-copy-');
    ok(outcome.duplicatedNames[0].indexOf('(副本)') >= 0, '副本名称带 (副本)');
  }

  // ④ 文件内自身重复 + 解析失败
  {
    const repo = makeFakeRepository([src('u://1', '旧源一', '', 0, 1, true)]);
    const vm = new BookSourceViewModel(repo);
    await vm.loadSources();
    const text = importJson([
      importItem('u://9', '重复甲', ''),
      importItem('u://9', '重复乙', ''),
      { bookSourceUrl: '', bookSourceName: '没有URL' },
      { nope: 1 },
    ]);
    const file = '/data/book_source/dup.json';
    FakeFileUtils.files.set(file, text);
    const outcome = await vm.importFromFile(file, BookSourceMergeMode.OVERWRITE);
    eq(outcome.inserted, 1, '批内重复只入 1 条');
    eq(outcome.skipped, 1, '批内重复记 1 条跳过');
    eq(outcome.failed, 2, '缺 url / 非对象各记 1 条失败');
    eq(outcome.total, 4, '总数 = 新增1 + 跳过1 + 失败2');
    ok(outcome.skippedNames.join('|').indexOf('文件内重复') >= 0, '跳过原因：文件内重复');
    ok(outcome.failures.length >= 2, '失败明细有 2 条');
    ok(outcome.detailLines().some((line) => line.indexOf('失败') >= 0), '明细里有「失败」小节');
  }

  // ⑤ 读不到文件 / 空路径 / 空内容
  {
    const repo = makeFakeRepository([]);
    const vm = new BookSourceViewModel(repo);
    const miss = await vm.importFromFile('/data/nope.json', BookSourceMergeMode.OVERWRITE);
    eq(miss.error.length > 0, true, '文件不存在 → error 有内容');
    eq(miss.inserted + miss.updated, 0, '文件不存在 → 什么都没写');
    ok(miss.error.indexOf('文件不存在') >= 0, '报错文案说明文件不存在');

    const blank = await vm.importFromFile('   ', BookSourceMergeMode.OVERWRITE);
    ok(blank.error.length > 0, '空路径 → error');

    FakeFileUtils.files.set('/data/empty.json', '[]');
    const empty = await vm.importFromFile('/data/empty.json', BookSourceMergeMode.OVERWRITE);
    ok(empty.error.length > 0, '空数组 → error');

    FakeFileUtils.files.set('/data/broken.json', '{ this is not json');
    const broken = await vm.importFromFile('/data/broken.json', BookSourceMergeMode.OVERWRITE);
    ok(broken.error.length > 0, '坏 JSON → error');
  }

  // ⑥ fromPlan 纯函数口径
  {
    const existing = [src('u://1', '甲', '', 0, 1, true), src('u://2', '乙', '', 0, 2, true)];
    const incoming = [src('u://1', '甲新', '', 0, 1, true), src('u://3', '丙', '', 0, 3, true)];
    const plan = planMerge(existing, incoming, BookSourceMergeMode.OVERWRITE);
    const outcome = SourceImportOutcome.fromPlan(plan, ['坏条目 1'], BookSourceMergeMode.OVERWRITE);
    eq(outcome.inserted, 1, 'fromPlan：inserted');
    eq(outcome.updated, 1, 'fromPlan：updated');
    eq(outcome.failed, 1, 'fromPlan：failed');
    eq(outcome.total, 3, 'fromPlan：total = 各项之和');
    eq(SourceImportOutcome.modeName(BookSourceMergeMode.SKIP), '跳过同源', '模式名 1');
    eq(SourceImportOutcome.modeName(BookSourceMergeMode.DUPLICATE), '新建副本', '模式名 2');
    eq(SourceImportOutcome.modeName(BookSourceMergeMode.OVERWRITE), '覆盖同源', '模式名 3');
    // 明细截断：超过 SOURCE_IMPORT_DETAIL_MAX 条只留前 N 条，其余折成「另有 n 条」
    const manyIncoming = [];
    for (let i = 0; i < SOURCE_IMPORT_DETAIL_MAX + 5; i++) {
      manyIncoming.push(src(`u://many${i}`, `批量源${i}`, '', 0, i, true));
    }
    const manyPlan = planMerge([], manyIncoming, BookSourceMergeMode.OVERWRITE);
    const manyOutcome = SourceImportOutcome.fromPlan(manyPlan, [], BookSourceMergeMode.OVERWRITE);
    eq(manyOutcome.inserted, SOURCE_IMPORT_DETAIL_MAX + 5, '截断不影响计数');
    eq(manyOutcome.insertedNames.length, SOURCE_IMPORT_DETAIL_MAX, '明细名字截断到 MAX');
    ok(manyOutcome.detailLines().some((line) => line.indexOf('另有') > 0), '截断后有「另有 n 条」提示');

    const failed = SourceImportOutcome.failure('读文件失败');
    eq(failed.summaryText(), '读文件失败', 'failure() 摘要就是错误文案');
    eq(failed.hasChanges(), false, 'failure() 没有改动');
  }
}

/* ═══════════ 17. 体检：issue 按 level 分级 ═══════════ */
console.log('\n[11] 体检：issue 按 level 分组 / 折叠 / 摘要');
{
  const repo = makeFakeRepository([
    src('https://good.test', '健康源', '玄幻', 0, 1, true),
    badSrc('u://bad', '残缺源'),
    src('https://info.test', '未分组源', '', 0, 3, true),
  ]);
  const vm = new BookSourceViewModel(repo);
  await vm.loadSources();
  eq(vm.checkRan, false, '没体检过');
  eq(vm.showCheckPanel(), undefined, '没体检过时 showCheckPanel 不打开面板');
  eq(vm.checkPanelVisible, false, '面板仍关闭');

  await vm.runCheck(false);
  eq(vm.checkRan, true, '体检过');
  eq(vm.checkPanelVisible, true, '面板自动打开');
  eq(vm.checkTotalCount, 3, '体检查了 3 条');
  ok(vm.checkErrorCount > 0, '残缺源必有 ERROR');
  ok(vm.checkErrorLines.length === vm.checkErrorCount, '错误行数 = 错误条数（未截断时）');
  eq(vm.checkCleanCount, 1, '健康源零问题 → clean 1');
  ok(vm.checkWarningCount > 0, '残缺源必有 WARNING');
  ok(vm.checkInfoCount > 0, '未分组会出 INFO');

  // 分级归属正确
  let badLevelOk = true;
  for (const line of vm.checkErrorLines) {
    if (line.level !== BookSourceIssueLevel.ERROR) {
      badLevelOk = false;
    }
    if (line.levelName !== '错误') {
      badLevelOk = false;
    }
  }
  ok(badLevelOk, 'error 面板里全是 ERROR 级、级别名是「错误」');
  let warnLevelOk = true;
  for (const line of vm.checkWarningLines) {
    if (line.level !== BookSourceIssueLevel.WARNING || line.levelName !== '警告') {
      warnLevelOk = false;
    }
  }
  ok(warnLevelOk, 'warning 面板里全是 WARNING 级、级别名是「警告」');
  let infoLevelOk = true;
  for (const line of vm.checkInfoLines) {
    if (line.level !== BookSourceIssueLevel.INFO || line.levelName !== '提示') {
      infoLevelOk = false;
    }
  }
  ok(infoLevelOk, 'info 面板里全是 INFO 级、级别名是「提示」');

  // 具体问题落在预期字段上
  const errorFields = vm.checkErrorLines.map((line) => line.field);
  ok(errorFields.indexOf('ruleToc.chapterList') >= 0, 'ERROR 命中 ruleToc.chapterList');
  ok(errorFields.indexOf('searchUrl') >= 0, 'ERROR 命中 searchUrl');
  ok(vm.checkErrorLines.some((line) => line.sourceName === '残缺源'), '错误行带着书源名');
  ok(vm.checkWarningLines.some((line) => line.field === 'ruleToc.chapterName'),
    'WARNING 命中 ruleToc.chapterName');
  ok(vm.checkWarningLines.some((line) => line.field === 'bookSourceUrl'),
    'WARNING 命中非 http(s) 地址');
  ok(vm.checkInfoLines.some((line) => line.field === 'bookSourceGroup'), 'INFO 命中未分组');
  ok(vm.checkInfoLines.some((line) => line.sourceName === '未分组源'), 'INFO 行带着书源名');

  // 折叠状态：默认只展开有问题的最高级别
  eq(vm.checkErrorExpanded, true, '有 ERROR → 错误区默认展开');
  eq(vm.checkWarningExpanded, false, '错误区展开时警告区收起');
  eq(vm.checkInfoExpanded, false, '提示区也收起');
  vm.toggleCheckGroup(1);
  eq(vm.checkWarningExpanded, true, '点警告标题 → 展开');
  vm.toggleCheckGroup(1);
  eq(vm.checkWarningExpanded, false, '再点 → 收起');
  vm.toggleCheckGroup(0);
  vm.toggleCheckGroup(2);
  eq(vm.checkErrorExpanded, false, '错误区可收起');
  eq(vm.checkInfoExpanded, true, '提示区可展开');

  // 摘要文案
  ok(vm.checkSummaryText.indexOf('3 个书源') >= 0, '摘要有书源总数');
  ok(vm.checkSummaryText.indexOf('错误') >= 0, '摘要有错误数');

  // 行内文案
  const line = vm.checkErrorLines[0];
  eq(line.text.indexOf('：') > 0, true, '问题的 text 是「字段：说明」');
  ok(line.text.indexOf(line.message) > 0, 'text 里带着 message');

  // 只体检选中项（健康源）
  vm.enterEditMode();
  vm.toggleSelect('https://good.test');
  await vm.runCheck(true);
  eq(vm.checkTotalCount, 1, '只体检选中的 1 条');
  eq(vm.checkSelectedOnly, true, '记录体检范围');
  eq(vm.checkErrorCount, 0, '健康源没有 ERROR');
  eq(vm.checkWarningCount, 0, '健康源没有 WARNING');
  eq(vm.checkInfoCount, 0, '健康源没有 INFO（有分组）');
  eq(vm.checkCleanCount, 1, '健康源被算作 clean');
  eq(vm.checkErrorExpanded, false, '没错误时不展开错误区');
  eq(vm.checkWarningExpanded, false, '没警告时不展开警告区');
  eq(vm.checkInfoExpanded, false, '没提示时不展开提示区');
  vm.exitEditMode();

  // 只体检选中项（未分组源）→ 只有 INFO，自动展开提示区
  vm.enterEditMode();
  vm.toggleSelect('https://info.test');
  await vm.runCheck(true);
  eq(vm.checkInfoCount, 1, '未分组源恰有 1 条 INFO');
  eq(vm.checkErrorExpanded, false, '仍然不展开错误区');
  eq(vm.checkWarningExpanded, false, '仍然不展开警告区');
  eq(vm.checkInfoExpanded, true, '只有 INFO 时展开提示区');
  vm.exitEditMode();

  // 关闭 / 重开
  vm.hideCheckPanel();
  eq(vm.checkPanelVisible, false, '关闭面板');
  vm.showCheckPanel();
  eq(vm.checkPanelVisible, true, '重新打开仍是上次结果');
  eq(vm.checkTotalCount, 1, '结果没被清掉');

  // 空库体检
  const emptyVm = new BookSourceViewModel(makeFakeRepository([]));
  await emptyVm.loadSources();
  await emptyVm.runCheck(false);
  eq(emptyVm.checkTotalCount, 0, '空库体检 0 条');
  eq(BookSourceViewModel.checkSummaryOf({
    total: 0, clean: 0, withError: 0, withWarningOnly: 0,
    errorCount: 0, warningCount: 0, infoCount: 0,
  }), '没有可体检的书源', '空库摘要文案');

  // 纯函数：级别过滤 / 截断
  const reports = BookSourceChecker.checkAll([badSrc('u://x', 'X'), badSrc('u://y', 'Y')]);
  const errLines = BookSourceViewModel.issueLinesOf(reports, BookSourceIssueLevel.ERROR);
  const allErrors = reports.reduce((sum, r) => sum + r.errorCount(), 0);
  eq(errLines.length, Math.min(allErrors, SOURCE_CHECK_MAX_LINES), 'issueLinesOf 只取该级别并截断');
  eq(BookSourceViewModel.issueLinesOf(reports, BookSourceIssueLevel.INFO).length > 0, true,
    'INFO 行也能单独取');
}

/* ═══════════ 18. 导出：JSON 文本 + 写文件 ═══════════ */
console.log('\n[12] 导出：选中 → JSON → 写文件');
{
  const repo = makeFakeRepository([
    src('u://1', 'A源', '玄幻', 0, 1, true),
    src('u://2', 'B源', '', 0, 2, true),
    src('u://3', 'C源', '', 0, 3, false),
  ]);
  const vm = new BookSourceViewModel(repo);
  await vm.loadSources();

  // 无选中 → 导出当前可见全部
  eq(vm.exportTargets().length, 3, '无选中时导出可见全部');
  const allJson = vm.exportJsonText();
  const parsed = JSON.parse(allJson);
  eq(Array.isArray(parsed), true, '导出是裸数组（legado bookSource.json 格式）');
  eq(parsed.length, 3, '数组里 3 条');
  eq(parsed[0].bookSourceUrl, 'u://1', '第一条 url');
  eq(parsed[0].bookSourceName, 'A源', '第一条名字');
  eq(typeof parsed[0].ruleSearch, 'object', '规则是嵌套对象');
  eq(parsed[0].ruleSearch.content === undefined, true, 'ruleSearch 里没有串味的 ruleContent 字段');

  // 选中 2 条 → 只导出这 2 条
  vm.enterEditMode();
  vm.toggleSelect('u://1');
  vm.toggleSelect('u://3');
  eq(vm.exportTargets().length, 2, '选中 2 条时只导出这 2 条');
  const twoJson = vm.exportJsonText();
  const two = JSON.parse(twoJson);
  eq(two.length, 2, '导出 2 条');
  eq(two.map((item) => item.bookSourceUrl).sort().join(','), 'u://1,u://3', '导出的正是选中的两条');
  vm.exitEditMode();

  // 写文件
  FakeFileUtils.written = null;
  FakeFileUtils.writeOk = true;
  const path1 = '/data/out/my.json';
  const okOut = await vm.exportToFile(path1);
  eq(okOut.ok, true, '写文件成功');
  eq(okOut.count, 3, '导出条数 3');
  eq(okOut.path, path1, '结果里带路径');
  eq(okOut.charCount > 0, true, '结果里带字符数');
  ok(okOut.summaryText().indexOf('已导出 3 个书源') === 0, '导出摘要文案');
  eq(FakeFileUtils.written.path, path1, 'FileUtils 收到目标路径');
  eq(FakeFileUtils.written.charset, 'utf-8', '写文件用 utf-8');
  eq(FakeFileUtils.written.text, allJson, '写进去的就是 exportJsonText 的内容');
  eq(JSON.parse(FakeFileUtils.files.get(path1)).length, 3, '写出的文件能被 JSON.parse 读回');

  // 写失败 → ok=false + 文案
  FakeFileUtils.writeOk = false;
  const failOut = await vm.exportToFile('/data/out/deny.json');
  eq(failOut.ok, false, '写失败 ok=false');
  ok(failOut.error.indexOf('写文件失败') >= 0, '写失败文案');
  FakeFileUtils.writeOk = true;

  // 空路径 / 空库
  const noPath = await vm.exportToFile('  ');
  eq(noPath.ok, false, '空路径 → 失败');
  ok(noPath.error.indexOf('导出路径为空') >= 0, '空路径文案');

  const emptyVm = new BookSourceViewModel(makeFakeRepository([]));
  await emptyVm.loadSources();
  const emptyOut = await emptyVm.exportToFile('/data/out/e.json');
  eq(emptyOut.ok, false, '空库导出失败');
  ok(emptyOut.error.indexOf('没有可导出的书源') >= 0, '空库导出文案');
  eq(new SourceExportOutcome().summaryText(), '导出失败', '空结果的兜底文案');

  // importBookSourcesFromFile（IO 层）与导出格式可互导
  FakeFileUtils.files.set('/data/out/roundtrip.json', allJson);
  const reimport = await ioMod.importBookSourcesFromFile('/data/out/roundtrip.json');
  eq(reimport.sources.length, 3, '导出的 JSON 能被 IO 层的导入读回（格式互操作）');
  eq(reimport.failures.length, 0, '读回没有失败条目');
  eq(exportBookSources(reimport.sources, true).length > 0, true, '再导一次仍有内容');

  // 默认路径
  FakeFileUtils.inited = true;
  eq(vm.defaultJsonPath(), `/data/storage/el2/base/files/${SOURCE_JSON_DIR_NAME}/${SOURCE_JSON_FILE_NAME}`,
    '默认导出路径 = filesDir/bookSource/bookSource.json');
  FakeFileUtils.inited = false;
  eq(vm.defaultJsonPath(), SOURCE_JSON_FILE_NAME, '未注入目录时退回相对文件名');
  FakeFileUtils.inited = true;
}

/* ═══════════ 19. 面板开关 / 提示文案 / 杂项 ═══════════ */
console.log('\n[13] 面板开关 / 提示文案 / 杂项');
{
  const repo = makeFakeRepository([src('u://1', 'A源', '玄幻', 0, 1, true)]);
  const vm = new BookSourceViewModel(repo);
  await vm.loadSources();

  vm.openImportPanel();
  eq(vm.importVisible, true, '导入弹窗打开');
  eq(vm.importPath, vm.defaultJsonPath(), '导入路径预填默认位置');
  vm.setImportMode(BookSourceMergeMode.SKIP);
  eq(vm.importMode, BookSourceMergeMode.SKIP, '导入模式可切换');
  vm.closeImportPanel();
  eq(vm.importVisible, false, '导入弹窗关闭');

  vm.openExportPanel();
  eq(vm.exportVisible, true, '导出弹窗打开');
  vm.setExportPath('/tmp/x.json');
  eq(vm.exportPath, '/tmp/x.json', '导出路径可改');
  vm.closeExportPanel();
  eq(vm.exportVisible, false, '导出弹窗关闭');

  // 权重弹窗
  vm.openWeightDialog('u://1');
  eq(vm.weightDialogVisible, true, '权重弹窗打开');
  eq(vm.weightDialogName, 'A源', '权重弹窗带书源名');
  eq(vm.weightDialogInput, '0', '权重弹窗预填当前值');
  vm.setWeightDialogInput('12');
  eq(await vm.confirmWeightDialog(), 12, '弹窗设权重 12');
  eq(vm.weightDialogVisible, false, '确认后关闭');
  eq(vm.findSource('u://1').weight, 12, '权重已写库');
  vm.openWeightDialog('u://1');
  vm.setWeightDialogInput('abc');
  eq(await vm.confirmWeightDialog(), 12, '非法输入保持原值');
  vm.openWeightDialog('u://1');
  vm.setWeightDialogInput('-7');
  eq(await vm.confirmWeightDialog(), -7, '允许负权重（前导 -）');
  eq(vm.findSource('u://1').weight, -7, '负权重已写库');
  eq(BookSourceViewModel.parseWeightInput('+8'), 8, 'parseWeightInput 允许前导 +');
  eq(BookSourceViewModel.parseWeightInput(' 12 '), 12, 'parseWeightInput 去首尾空白');
  ok(Number.isNaN(BookSourceViewModel.parseWeightInput('1.5')), 'parseWeightInput 拒绝小数');
  ok(Number.isNaN(BookSourceViewModel.parseWeightInput('-')), 'parseWeightInput 拒绝只有一个符号');
  ok(Number.isNaN(BookSourceViewModel.parseWeightInput('')), 'parseWeightInput 拒绝空串');
  ok(Number.isNaN(BookSourceViewModel.parseWeightInput('12a')), 'parseWeightInput 拒绝字母');
  vm.openWeightDialog('u://不存在');
  eq(vm.weightDialogVisible, false, '不存在的源不打开弹窗');

  // 单条删除
  eq(await vm.deleteSource('u://1'), 1, '删单条');
  eq(vm.totalCount, 0, '删完为空');
  eq(await vm.deleteSource('u://1'), 0, '再删返回 0');

  // 排序循环
  const vm2 = new BookSourceViewModel(makeFakeRepository([]));
  eq(vm2.sortMode, SourceSortMode.WEIGHT_DESC, '初始排序');
  vm2.cycleSortMode();
  eq(vm2.sortMode, SourceSortMode.WEIGHT_ASC, '循环 → 权重升序');
  vm2.cycleSortMode();
  eq(vm2.sortMode, SourceSortMode.CUSTOM_ORDER, '循环 → 手动顺序');
  vm2.cycleSortMode();
  eq(vm2.sortMode, SourceSortMode.NAME, '循环 → 名称');
  vm2.cycleSortMode();
  eq(vm2.sortMode, SourceSortMode.RESPOND_TIME, '循环 → 响应时间');
  vm2.cycleSortMode();
  eq(vm2.sortMode, SourceSortMode.WEIGHT_DESC, '循环回到起点');
  eq(vm2.sortLabelText(), '权重从高到低', '排序文案跟随');

  // 分段下标 ↔ 筛选
  eq(SOURCE_STATE_FILTER_LABELS.length, 3, '分段有 3 段');
  eq(SOURCE_STATE_FILTER_LABELS[0], '全部', '分段文案 0');
  const vm3 = new BookSourceViewModel(makeFakeRepository([]));
  vm3.setStateFilterIndex(1);
  eq(vm3.stateFilter, SourceStateFilter.ENABLED, '下标 1 → 仅启用');
  vm3.setStateFilterIndex(2);
  eq(vm3.stateFilter, SourceStateFilter.DISABLED, '下标 2 → 仅禁用');
  vm3.setStateFilterIndex(0);
  eq(vm3.stateFilter, SourceStateFilter.ALL, '下标 0 → 全部');

  // 依赖注入
  eq(vm3.hasRepository(), true, 'hasRepository');
  vm3.attachRepository(makeFakeRepository([]));
  eq(vm3.hasRepository(), true, 'attachRepository 可反复调用');

  // 分组弹窗标题
  eq(BookSourceViewModel.groupDialogTitleOf(SourceGroupDialogAction.RENAME, '玄幻', 1),
    '重命名分组「玄幻」', '弹窗标题：重命名');
  eq(BookSourceViewModel.groupDialogTitleOf(SourceGroupDialogAction.SET_GROUP, '', 3),
    '改分组（3 个书源）', '弹窗标题：改分组带数量');

  // 清理结果对象
  const clean = new SourceGroupCleanOutcome();
  eq(clean.changed(), 0, '空清理 0');
  eq(clean.summaryText(), '分组已经是干净的', '空清理文案');
  clean.normalized = 2;
  clean.invalidRemoved = 1;
  eq(clean.changed(), 3, '清理计数相加');
  ok(clean.summaryText().indexOf('3') > 0, '清理文案带数量');

  // 行序号 / rowIndexOf
  const repo4 = makeFakeRepository([
    src('u://1', 'A', '', 0, 1, true),
    src('u://2', 'B', '', 0, 2, true),
  ]);
  const vm4 = new BookSourceViewModel(repo4);
  await vm4.loadSources();
  eq(vm4.rows[0].index, 1, '行序号从 1 开始');
  eq(vm4.rows[1].index, 2, '第二行序号 2');
  eq(vm4.rowIndexOf('u://2'), 1, 'rowIndexOf');
  eq(vm4.rowIndexOf('u://x'), -1, 'rowIndexOf 未找到 -1');
  eq(vm4.findSource('u://x'), null, 'findSource 未找到 null');
  eq(BookSourceViewModel.partRowOf(vm4.findSource('u://1')).customOrder, 1,
    'partRowOf 带 customOrder');
  eq(BookSourceViewModel.groupNameExists(vm4.sources, ''), false,
    'groupNameExists 空名不匹配任何源（hasGroup 语义）');
  eq(BookSourceViewModel.groupNameExists(vm4.sources, '玄幻'), false, '没这个分组 → false');
  eq(BookSourceViewModel.matchesKeyword(vm4.findSource('u://1'), ''), true, '空关键字全命中');
  eq(BookSourceViewModel.rowOf(vm4.findSource('u://1'), false, 1).isSelected, false, 'rowOf 未选中');
}

  // ── 导入三路入口（URL / 裸 JSON / 本地文件）—— F-001 回归测试 ──
  console.log('\n[14] 导入三路入口：URL / 文本 / 文件');
  {
    const oneJson = JSON.stringify([{
      bookSourceUrl: 'https://import.example',
      bookSourceName: '导入测试源',
      searchUrl: 'https://import.example/search?q={{key}}',
      ruleSearch: { bookList: '.item', name: 'a@text' }
    }]);
    // ① 裸 JSON 文本
    const r1 = await ioMod.importBookSourcesFromInput(oneJson);
    eq(r1.sources.length, 1, '裸 JSON 文本直接解析出 1 个源');
    eq(r1.sources[0].bookSourceName, '导入测试源', '文本导入源名正确');
    // ② URL（注入 fetcher，免联网）
    let fetchedUrl = '';
    const r2 = await ioMod.importBookSourcesFromInput(
      'https://legado.aoaostar.com/sources/test.json',
      async (url) => { fetchedUrl = url; return oneJson; });
    eq(fetchedUrl, 'https://legado.aoaostar.com/sources/test.json', 'URL 被 fetcher 收到');
    eq(r2.sources.length, 1, 'URL 导入解析出 1 个源');
    // ③ fetcher 抛错 → failures 有明确信息，不抛出
    const r3 = await ioMod.importBookSourcesFromInput(
      'https://bad.example/x.json',
      async () => { throw new Error('HTTP 404'); });
    eq(r3.sources.length, 0, '网络失败返回 0 个源');
    ok(r3.failures[0].message.indexOf('HTTP 404') >= 0, '失败信息含 HTTP 404');
    // ④ 空输入
    const r4 = await ioMod.importBookSourcesFromInput('   ');
    eq(r4.sources.length, 0, '空输入 0 个源');
    // ⑤ 本地文件路径仍走 FileUtils（回归）
    FakeFileUtils.files.set('/data/local/check.json', oneJson);
    const r5 = await ioMod.importBookSourcesFromInput('/data/local/check.json');
    eq(r5.sources.length, 1, '本地路径仍可导入（回归）');
  }

  // ── 导入结果明细：失败详情必须置顶（真机 3907 条书源导入暴露） ──
  console.log('\n[15] 导入结果明细：失败详情置顶');
  {
    const existing = [src('u://1', '甲', '', 0, 1, true)];
    const incoming = [src('u://2', '新增源A', '', 0, 2, true), src('u://3', '新增源B', '', 0, 3, true)];
    const plan = planMerge(existing, incoming, BookSourceMergeMode.OVERWRITE);
    const outcome = SourceImportOutcome.fromPlan(plan, ['某源解析失败：JSON 格式错误'],
      BookSourceMergeMode.OVERWRITE);
    const lines = outcome.detailLines();
    ok(lines[0].indexOf('失败') >= 0, '失败小节排在明细第一行');
    ok(lines[1].indexOf('JSON 格式错误') >= 0, '失败原因紧跟其后可见');
  }

}

main().then(() => {
  console.log(`\n═════ ${pass} 通过 / ${fail} 失败 ═════`);
  process.exit(fail === 0 ? 0 : 1);
}, (err) => {
  console.log('\n测试脚本自身异常: ' + (err && err.stack ? err.stack : err));
  process.exit(2);
});
