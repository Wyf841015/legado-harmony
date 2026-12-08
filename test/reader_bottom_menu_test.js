/**
 * 阅读器底部工具栏（悬浮胶囊）源码级断言。
 *
 * 为什么用源码断言而不是跑起来点：ReaderPage 只能从书架点书进入，
 * 而本机 hdc 的 uitest 注入点击后焦点会被别的应用抢走（应用退到后台），
 * 自动化点不到阅读器。这里退一步守住「结构没被改坏 + 6 个入口都在」。
 */
const fs = require('node:fs');
const path = require('node:path');

const ROOT = path.resolve(__dirname, '..');
const SRC = fs.readFileSync(
  path.join(ROOT, 'entry/src/main/ets/pages/ReaderPage.ets'), 'utf8');

let pass = 0;
let fail = 0;
function ok(cond, name) {
  if (cond) {
    pass++;
    console.log(`  ✓ ${name}`);
  } else {
    fail++;
    console.log(`  ✗ ${name}`);
  }
}

console.log('【1】7 个工具入口都在，且都用序号调用（@Builder 不能收函数）');
for (const id of ['TOOL_BACK', 'TOOL_TOC', 'TOOL_BOOKMARK', 'TOOL_SEARCH',
  'TOOL_FONT', 'TOOL_READALOUD', 'TOOL_SHARE']) {
  ok(SRC.includes(`const ${id}: number =`), `${id} 常量已定义`);
  ok(SRC.includes(`this.readerTool(${id})`), `${id} 有调用点`);
}
ok(!SRC.includes('TOOL_TRANSLATE'), '底栏不再有「翻译」序号（已换成分享）');
ok(!/readerTool\(\s*'/.test(SRC), '没有残留的旧签名调用（字符串 + 回调）');

// 2026-12-08：显示顺序由 readerTool 调用顺序决定（序号不代表位置）。
// 「分享」必须是最后一个动作按钮，紧跟其后才是「更多」。
const rowFrom = SRC.indexOf('this.readerTool(TOOL_BACK)');
const rowTo = SRC.indexOf('this.moreTool()', rowFrom);
const toolRow = SRC.slice(rowFrom, rowTo);
const callOrder = [...toolRow.matchAll(/this\.readerTool\((TOOL_\w+)\)/g)].map((m) => m[1]);
ok(rowFrom >= 0 && rowTo > rowFrom, '能定位到底栏动作行');
ok(callOrder.length === 7, `底栏共 7 个动作（实际 ${callOrder.length}）`);
ok(callOrder.join(',') === 'TOOL_BACK,TOOL_TOC,TOOL_BOOKMARK,TOOL_SEARCH,TOOL_FONT,TOOL_READALOUD,TOOL_SHARE',
  `顺序正确且分享在最后（实际 ${callOrder.join(',')}）`);
ok(callOrder.indexOf('TOOL_SHARE') === callOrder.length - 1, '分享是最后一个动作');

console.log('\n【2】分派完整性：每个序号都有 label / icon / 动作');
ok(/private toolLabel\(id: number\): string \{/.test(SRC), 'toolLabel 存在');
ok(/private toolIcon\(id: number\): string \{/.test(SRC), 'toolIcon 存在');
ok(/private onReaderTool\(id: number\): void \{/.test(SRC), 'onReaderTool 存在');
// GAP-P0-02 之后：label/icon/分派不再是四条平铺 if 链，改为
//   序号 → toolActionId() → 注册表（core/ReaderActions.ets）
// 因此这里改为断言「序号到动作 id 的映射完整」+「动作 id 到方法的调用完整」，
// 语义与原来等价（每个序号都必须有 label/icon/动作），但不再绑定实现形态。
const mapFn = SRC.slice(SRC.indexOf('private toolActionId'), SRC.indexOf('private actionOf'));
ok(mapFn.length > 0, 'toolActionId 映射函数存在');

const ID_MAP = [
  ['TOOL_BACK', 'back'], ['TOOL_TOC', 'toc'], ['TOOL_SHARE', 'share'],
  ['TOOL_BOOKMARK', 'bookmark'], ['TOOL_SEARCH', 'search'], ['TOOL_FONT', 'settings'],
];
for (const [tool, aid] of ID_MAP) {
  ok(new RegExp(`id === ${tool}[\\s\\S]{0,80}return '${aid}'`).test(mapFn),
    `${tool} → '${aid}'（序号映射到注册表 id）`);
}
ok(/return 'readaloud'/.test(mapFn), 'TOOL_READALOUD → readaloud（else 兜底）');

// label / icon 改为查注册表，不再各自维护 if 链
for (const fn of ['toolLabel', 'toolIcon']) {
  const body = SRC.slice(SRC.indexOf(`private ${fn}`), SRC.indexOf(`private ${fn}`) + 320);
  ok(/this\.actionOf\(/.test(body), `${fn} 走注册表（actionOf）`);
  ok(/=== undefined \? '' :/.test(body), `${fn} 有 undefined 兜底`);
}
ok(SRC.includes('private actionOf(toolId: number): ReaderAction | undefined'),
  'actionOf 返回 ReaderAction | undefined');

// 分派：按注册表 id 调对应方法
const actFn = SRC.slice(SRC.indexOf('private onReaderTool'), SRC.indexOf('private onReaderTool') + 2400);
for (const [aid, method] of [
  ['back', 'persistAndLeave'], ['toc', 'openToc'], ['share', 'shareChapter'],
  ['bookmark', 'addBookmarkHere'], ['search', 'openSearchContent'],
]) {
  ok(actFn.includes(`aid === '${aid}'`) && actFn.includes(`${method}(`), `'${aid}' → ${method}()`);
}
ok(/aid === 'settings'[\s\S]{0,60}this\.openSettings\(\)/.test(actFn), "'settings' → openSettings()");
ok(/else \{\s*this\.openReadAloud\(\);/.test(actFn), "'readaloud' → openReadAloud()（else 兜底）");

// 诚实边界：顶栏分派必须先拦未实现动作
ok(/if \(!a\.implemented\)[\s\S]{0,120}actionDisabledReason/.test(actFn),
  'onReaderTool 先拦未实现动作并给出原因');

console.log('\n【3】悬浮胶囊样式（与底部导航同一套标准）');
// 2026-12-06 复核：阅读器底栏在内容区，普通组件的 systemMaterial 不生效
// （Material inactive: out of scope），已摘除，不再按「必须接材质」来测。
ok(!SRC.includes('systemMaterial(ImmersiveMaterialConfig.materialFor(GlassScene.READER_BOTTOM_MENU))'),
  '不再给阅读器底栏挂无效的 systemMaterial（内容区不在生效范围）');
// 底色必须半透明，否则会把材质模糊盖住 —— 这个坑在底部导航已经踩过
ok(/backgroundColor\(Md3ColorScheme\.withAlpha\(this\.vm\.panelColor\(\),\s*0?\.\d+\)\)/.test(SRC),
  '底色是半透明（不是不透明 panelColor）');
ok(!/\.borderRadius\(\{\s*topLeft:\s*PANEL_RADIUS/.test(SRC), '不再是「贴底通栏 + 只上圆角」');
ok(SRC.includes('borderRadius(HMOS_RADIUS_BUTTON)'), '四角圆角');
ok(/margin\(\{\s*left:\s*16,\s*right:\s*16,\s*bottom:/.test(SRC), '左右留白 + 底部间距（悬浮）');
ok(SRC.includes('.border({ width: 1'), '有描边（白底/浅底上靠它立轮廓）');
ok(SRC.includes('private navInsetVp()'), '底部安全区有单独计算');
ok(/Math\.min\(h, 8\)/.test(SRC), '安全区上限压到 8vp（全额用会飘在半空）');

console.log('\n【4】工具栏每一项的规范约束');
ok(/\.layoutWeight\(1\)/.test(SRC.slice(SRC.indexOf('readerTool(id: number)'), SRC.indexOf('readerTool(id: number)') + 1200)),
  '等宽平分（layoutWeight 1）');
ok(SRC.includes('accessibilityDescription(this.toolLabel(id))'), '每项有无障碍描述');
ok(/stateStyles\(\{\s*pressed:\s*\{\s*opacity:\s*0?\.6\s*\}/.test(SRC), '有按压反馈');
ok(/\.height\(HMOS_TOUCH_TARGET_MIN\)/.test(SRC), '触控热区用 44vp token');

console.log('\n【4b】菜单默认收起，由点按手势唤出（已去掉独立悬浮按钮）');
ok(/@State menuVisible: boolean = false/.test(SRC), '菜单默认收起');
ok(/this\.menuVisible = !this\.menuVisible/.test(SRC), '点击是显式 toggle（双向）');

console.log('\n【4c】点屏幕中间也能弹出（TapGesture + PanGesture 并行）');
ok(/GestureGroup\(GestureMode\.Parallel,/.test(SRC), '用 GestureGroup 把 Tap 和 Pan 放同一组');
ok(/TapGesture\(\{ count: 1 \}\)/.test(SRC), '注册了单击 TapGesture');
ok(/TapGesture\(\{ count: 1 \}\)\s*\.onAction\(\(event: GestureEvent\) => \{[\s\S]{0,140}handleContentTap/.test(SRC),
  'TapGesture 回调里调 handleContentTap');
ok(/PanGesture\(\{ direction: PanDirection\.Horizontal, distance: 6 \}\)/.test(SRC), 'PanGesture 翻页仍在');

console.log('\n【4d】底栏信息行：章节/进度 · 书名 · 时间/电量');
ok(/import \{[^}]*batteryInfo[^}]*\} from '@kit\.BasicServicesKit'/.test(SRC), '引入 batteryInfo');
ok(/private refreshStatusInfo\(\): void/.test(SRC), 'refreshStatusInfo 存在');
ok(/batteryInfo\.batterySOC/.test(SRC), '读真实电量 batterySOC');
ok(/private statusInfoText\(\): string/.test(SRC), 'statusInfoText 存在');
ok(/this\.batteryPct >= 0 \? this\.clockText \+ ' · ' \+ this\.batteryPct \+ '%' : this\.clockText/.test(SRC),
  '拿不到电量时只显示时间（不显示 -1%）');
ok(/setInterval\(\(\) => \{[\s\S]{0,60}this\.refreshStatusInfo\(\)/.test(SRC), '时钟定时刷新');
ok(/clearInterval\(this\.clockTimer\)/.test(SRC), 'aboutToDisappear 清理定时器（不泄漏）');
ok(/this\.vm\.chapterPositionText\(\) \+ ' · ' \+ this\.vm\.bookPercentText\(\)/.test(SRC),
  '左侧是「章节 · 百分比」');
ok(/Text\(this\.vm\.bookName\)/.test(SRC), '中间是书名');
ok(/Text\(this\.statusInfoText\(\)\)/.test(SRC), '右侧是时间·电量');
ok(/maxWidth: '40%'/.test(SRC), '书名限宽，超长省略不挤掉两侧');

console.log('\n【5】没有为了改样式把原有功能弄丢');
for (const m of ['openToc()', 'openTranslate()', 'addBookmarkHere()', 'openSearchContent()', 'openSettings()', 'persistAndLeave()']) {
  const def = new RegExp(`private (async )?${m.replace('()', '\\(')}`).test(SRC)
    || new RegExp(`${m.replace('()', '\\(')}`).test(SRC);
  ok(def, `${m} 仍然存在`);
}
ok(SRC.includes('Progress({ value: this.progressValue()'), '章节进度条没动');
ok(SRC.includes('Slider({ value: this.progressValue()'), '进度滑块没动');
ok(SRC.includes("'上一章'") && SRC.includes("'下一章'"), '上/下一章没动');

console.log(`\n结果：${pass} 通过 / ${fail} 失败`);
if (fail > 0) {
  process.exit(1);
}
