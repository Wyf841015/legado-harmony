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

console.log('【1】6 个工具入口都在，且都用序号调用（@Builder 不能收函数）');
for (const id of ['TOOL_BACK', 'TOOL_TOC', 'TOOL_TRANSLATE', 'TOOL_BOOKMARK', 'TOOL_SEARCH', 'TOOL_FONT']) {
  ok(SRC.includes(`const ${id}: number =`), `${id} 常量已定义`);
  ok(SRC.includes(`this.readerTool(${id})`), `${id} 有调用点`);
}
ok(!/readerTool\(\s*'/.test(SRC), '没有残留的旧签名调用（字符串 + 回调）');

console.log('\n【2】分派完整性：每个序号都有 label / icon / 动作');
ok(/private toolLabel\(id: number\): string \{/.test(SRC), 'toolLabel 存在');
ok(/private toolIcon\(id: number\): string \{/.test(SRC), 'toolIcon 存在');
ok(/private onReaderTool\(id: number\): void \{/.test(SRC), 'onReaderTool 存在');
const labelFn = SRC.slice(SRC.indexOf('private toolLabel'), SRC.indexOf('private toolIcon'));
const iconFn = SRC.slice(SRC.indexOf('private toolIcon'), SRC.indexOf('private toolAccent'));
const actFn = SRC.slice(SRC.indexOf('private onReaderTool'), SRC.indexOf('private onReaderTool') + 1200);
for (const id of ['TOOL_BACK', 'TOOL_TOC', 'TOOL_TRANSLATE', 'TOOL_BOOKMARK', 'TOOL_SEARCH']) {
  ok(labelFn.includes(`id === ${id}`), `toolLabel 覆盖 ${id}`);
}
ok(iconFn.includes('return \'\''), 'toolIcon 有「无系统图标」的兜底（Aa）');
for (const [id, method] of [
  ['TOOL_BACK', 'persistAndLeave'], ['TOOL_TOC', 'openToc'], ['TOOL_TRANSLATE', 'openTranslate'],
  ['TOOL_BOOKMARK', 'addBookmarkHere'], ['TOOL_SEARCH', 'openSearchContent'],
]) {
  ok(actFn.includes(`id === ${id}`) && actFn.includes(`${method}(`), `${id} → ${method}()`);
}
ok(/id === TOOL_FONT[\s\S]{0,60}this\.openSettings\(\)/.test(actFn), 'TOOL_FONT → openSettings()');
ok(/else \{\s*this\.openReadAloud\(\);/.test(actFn), 'TOOL_READALOUD → openReadAloud()（else 兜底）');

console.log('\n【3】悬浮胶囊样式（与底部导航同一套标准）');
ok(SRC.includes('systemMaterial(ImmersiveMaterialConfig.materialFor(GlassScene.READER_BOTTOM_MENU))'),
  '接了阅读器底栏材质');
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

console.log('\n【4b】独立悬浮按钮：点击唤出/收起（正文点击被 PanGesture 吃掉，走这条路）');
ok(/@State menuVisible: boolean = false/.test(SRC), '菜单默认收起');
ok(/HIcon\(\{[\s\S]{0,120}this\.menuVisible \? 'close' : 'more'/.test(SRC), '按钮图标随状态切换（more/close）');
ok(/this\.menuVisible = !this\.menuVisible/.test(SRC), '点击是显式 toggle（双向）');
ok(/'唤出阅读器菜单'/.test(SRC) && /'收起阅读器菜单'/.test(SRC), '两种状态都有无障碍描述');

console.log('\n【4c】点屏幕中间也能弹出（TapGesture + PanGesture 并行）');
ok(/GestureGroup\(GestureMode\.Parallel,/.test(SRC), '用 GestureGroup 把 Tap 和 Pan 放同一组');
ok(/TapGesture\(\{ count: 1 \}\)/.test(SRC), '注册了单击 TapGesture');
ok(/TapGesture\(\{ count: 1 \}\)\s*\.onAction\(\(event: GestureEvent\) => \{[\s\S]{0,140}handleContentTap/.test(SRC),
  'TapGesture 回调里调 handleContentTap');
ok(/PanGesture\(\{ direction: PanDirection\.Horizontal, distance: 6 \}\)/.test(SRC), 'PanGesture 翻页仍在');
ok(/\.position\(\{ x: 300, y: 380 \}\)/.test(SRC),
  '悬浮按钮两态同一坐标（实测点中间/点按钮三次切换，bounds 全为 [1013,1411][1175,1573]）');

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
