/**
 * 阅读器「更多」菜单里原来标「尚未实现」的动作要真能用
 *
 * 运行：node test/reader_actions_wired_test.js
 *
 * ## 背景
 *
 * `core/ReaderActions.ets` 的动作表用 `implemented` 控制灰显。此前有 8 项标 false，
 * 其中 4 项的基础设施其实都在，只是没接线：
 *   · 沉浸模式   —— ReaderPage 已有 window API 用法（EntryAbility 注释也指到阅读页）
 *   · 屏幕常亮   —— `applyKeepScreenOn()` 早就在，缺的是用户当场切换的入口
 *   · 替换净化   —— 净化本身在 ReadBookViewModel 取正文时就做了，缺的是「是否生效」的出口
 *   · 换源       —— BookInfoViewModel 的换源链路完整
 *
 * 这套断言钉住：动作表标记、ReaderPage 里的实现方法、菜单分派、以及进/离页面的复位。
 */

'use strict';
const __ROOT = require('path').join(__dirname, '..');
const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');
const ETS = __ROOT + '/entry/src/main/ets';

function transpile(file) {
  const src = fs.readFileSync(file, 'utf8').replace(/^\s*@\w+(\([^)]*\))?\s*$/gm, '');
  return ts.transpileModule(src, {
    compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS },
  }).outputText;
}
const STUBS = {
  '@kit.ArkTS': { util: { TextDecoder: { create: () => ({ decodeToString: (u8) => Buffer.from(u8).toString('utf8') }) } } },
  '@kit.CryptoArchitectureKit': { cryptoFramework: {} },
  '@kit.ArkData': { relationalStore: {} },
  '@kit.NetworkKit': { http: { createHttp: () => ({ request: async () => ({ responseCode: 200, result: new ArrayBuffer(0), header: {} }), destroy() {} }) } },
  '@kit.ArkUI': { router: {} },
};
const cache = new Map();
function loadEts(file) {
  if (cache.has(file)) return cache.get(file).exports;
  const mod = { exports: {} };
  cache.set(file, mod);
  const req = (spec) => {
    if (!spec.startsWith('.')) {
      if (STUBS[spec] !== undefined) return STUBS[spec];
      try { return require(spec); } catch (e) { return {}; }
    }
    let target = path.resolve(path.dirname(file), spec);
    if (!target.endsWith('.ets')) target += '.ets';
    if (!fs.existsSync(target)) return {};
    return loadEts(target);
  };
  new Function('exports', 'module', 'require', transpile(file))(mod.exports, mod, req);
  return mod.exports;
}

let pass = 0;
let fail = 0;
const ok = (name, cond, detail) => {
  if (cond) { pass++; console.log(`  ✓ ${name}`); }
  else { fail++; console.log(`  ✗ ${name}${detail === undefined ? '' : ' → ' + detail}`); }
};

(async () => {
  const reader = fs.readFileSync(path.join(ETS, 'pages/ReaderPage.ets'), 'utf8');

  console.log('== 1. 动作表标记（implemented 必须与实现同步）==');
  {
    const mod = loadEts(path.join(ETS, 'core/ReaderActions.ets'));
    const byId = new Map();
    for (const a of mod.READER_ACTIONS) byId.set(a.id, a);

    const shouldBeOn = ['full_screen', 'keep_screen_on', 'replace_rule', 'change_source',
      'cache_chapter', 'cache_all'];
    for (const id of shouldBeOn) {
      const a = byId.get(id);
      ok(`${id} 存在且 implemented=true`, a !== undefined && a.implemented === true,
        a === undefined ? '动作不存在' : `implemented=${a.implemented}`);
      ok(`${id} 的说明不再写「尚未实现 / 未接入」`,
        a !== undefined && a.desc.indexOf('尚未实现') < 0 && a.desc.indexOf('未接入') < 0,
        a === undefined ? '' : a.desc);
    }

    // 2026-12-08：动作表里已经没有任何 implemented:false 的项。
    // 「分享」接官方 Share Kit 系统面板，「进度同步」从表里删除
    // （与整库备份重叠，且缺单书推/拉的封装）；「替换净化」正文净化链路一直在，
    // 只是说明行残留过一句「阅读器未接入」，现已改成「已在正文生效」。
    // 以后新增未做动作要如实标 false，下面这条会立刻把它抓出来。
    ok('进度同步已从动作表移除', byId.get('progress_sync') === undefined);
    const shareAct = byId.get('share');
    ok('分享已接入系统面板且 implemented=true',
      shareAct !== undefined && shareAct.implemented === true && shareAct.label === '分享',
      shareAct === undefined ? '动作不存在' : `implemented=${shareAct.implemented}, label=${shareAct.label}`);
    ok('替换净化说明写明已生效', byId.get('replace_rule').desc.indexOf('已在正文生效') > 0);
    ok('动作表里没有谎报未实现的项', [...byId.values()].every((a) => a.implemented === true));
  }

  console.log('\n== 2. ReaderPage 真的实现了这些方法 ==');
  {
    const checks = [
      ['沉浸切换', /private toggleImmersive\(\): void \{/],
      ['沉浸恢复', /private applyImmersive\(\): void \{/],
      ['常亮切换', /private toggleKeepScreenOn\(\): void \{/],
      ['替换净化入口', /private openReplaceRules\(\): void \{/],
      ['换源入口', /private openChangeSource\(\): void \{/],
      ['缓存本章', /private cacheCurrentChapter\(\): void \{/],
      ['缓存全本', /private cacheWholeBook\(\): void \{/],
      ['分享系统面板', /private shareChapter\(\): void \{/],
    ];
    for (const [label, re] of checks) ok(label, re.test(reader));

    ok('分享走官方 ShareKit（systemShare + UniformDataType.TEXT）',
      /import \{ systemShare \} from '@kit\.ShareKit'/.test(reader) &&
      /utd\.UniformDataType\.TEXT/.test(reader) &&
      /new systemShare\.ShareController\(/.test(reader));

    ok('沉浸用 setWindowLayoutFullScreen', /setWindowLayoutFullScreen/.test(reader));
    ok('常亮用 setWindowKeepScreenOn', /setWindowKeepScreenOn/.test(reader));
    ok('两处设置都写回 AppPrefs',
      reader.indexOf("'reader.immersive.b'") >= 0 &&
      reader.indexOf("'setting.other.keepScreenOn.b'") >= 0);
  }

  console.log('\n== 3. 菜单分派已接（点了有反应）==');
  {
    for (const id of ['full_screen', 'keep_screen_on', 'replace_rule', 'change_source',
      'cache_chapter', 'cache_all']) {
      ok(`onMoreAction 分派含 ${id}`, reader.indexOf(`id === '${id}'`) >= 0);
    }
  }

  console.log('\n== 4. 进页面恢复 / 离页面复位（否则会影响别的页面）==');
  {
    ok('进页面调用 applyImmersive()', /this\.applyImmersive\(\);/.test(reader));
    ok('离页面把沉浸关掉',
      /setWindowLayoutFullScreen\(false\)/.test(reader),
      '不关的话其他页面会顶到状态栏底下');
    ok('离页面关常亮（原有行为保持）', /setWindowKeepScreenOn\(false\)/.test(reader));
  }

  console.log('\n== 5. 换源入口不会凭空造 bookUrl ==');
  {
    ok('bookUrl 为空时明确提示',
      /还没有打开的书，无法换源/.test(reader));
    ok('换源跳详情页（复用已有换源链路）',
      /pages\/BookInfoPage/.test(reader));
  }

  console.log('\n== 6. 缓存走 sharedDownloader（否则下载页看不到进度）==');
  {
    ok('引入 sharedDownloader 单例', reader.indexOf("sharedDownloader") >= 0);
    ok('用的是 sharedDownloader().start(',
      /sharedDownloader\(\)\.start\(/.test(reader),
      '自己 new 一个 BookDownloader 会让下载页监控不到');
    ok('缓存本章只提交当前这一章',
      /const one: ChapterRef\[\] = \[\{ index: ch\.index/.test(reader));
    ok('缓存全本先跳过没有正文地址的章节',
      /if \(chapters\[i\]\.url\.length > 0\)/.test(reader));
    ok('两种缓存都会跳到下载页看进度',
      (reader.match(/pages\/DownloadPage/g) || []).length >= 2);
    ok('书/目录为空时给明确提示而不是静默失败',
      reader.indexOf('目录还没加载，先刷新目录') >= 0 &&
      reader.indexOf('还没有打开的书，无法缓存') >= 0);
  }

  console.log('\n== 7. 三个接线动作必须读 vm.bookUrl（不是空的预留字段）==');
  {
    // 真机踩坑：页面自身的 bookUrl 是 @Entry 预留字段，恒为 ''；
    // 真正打开的书在 vm.bookUrl。用错字段会让换源/缓存全部走「还没有打开的书」。
    for (const name of ['cacheCurrentChapter', 'cacheWholeBook', 'openChangeSource']) {
      const start = reader.indexOf(`private ${name}(`);
      ok(`${name} 存在`, start >= 0);
      if (start < 0) continue;
      const next = reader.indexOf('\n  private ', start + 10);
      const body = reader.slice(start, next < 0 ? reader.length : next);
      ok(`${name} 不读空的 this.bookUrl`,
        !/this\.bookUrl\b/.test(body),
        '页面预留字段恒为空，读了就永远提示「还没有打开的书」');
      ok(`${name} 用 this.vm.bookUrl`, /this\.vm\.bookUrl/.test(body));
    }
  }

  console.log('\n' + '═'.repeat(56));
  console.log(`断言：${pass} 通过 / ${fail} 失败`);
  if (fail === 0) console.log('✓ 全部通过');
  process.exit(fail === 0 ? 0 : 1);
})().catch((e) => {
  console.error('未捕获异常：', e);
  process.exit(1);
});
