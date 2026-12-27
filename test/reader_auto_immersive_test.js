/*
 * 第四层④「进入阅读自动全屏沉浸」守卫测试。
 *
 * SDK 关键事实（.compiler/types/api/@ohos.window.d.ts:7315）：
 *   setWindowLayoutFullScreen(true) 只让布局不避让系统条，**不影响系统条显示**；
 *   真正隐藏状态栏/导航条必须再调 setWindowSystemBarEnable([])。
 * 老实现只做了前者，所以「沉浸模式」开了状态栏依然在。
 *
 * 本层约束：
 *  1. 进入阅读默认沉浸（reader.immersive.b 默认 1），且每次 onPageShow 都重新落地，
 *     覆盖从设置页/系统下拉返回时窗口状态被改过的路径。
 *  2. 进入/退出顺序：进入=布局全屏 → 隐藏系统条；退出=恢复系统条 → 退出全屏布局。
 *  3. 退出阅读页必须复位，避免别的页面顶到状态栏下。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const U = require('./rule_test_util');
const { ok, eq, report } = U;

const ETS = path.join(U.ROOT, 'entry/src/main/ets');
const reader = fs.readFileSync(path.join(ETS, 'pages/ReaderPage.ets'), 'utf8');
const actions = fs.readFileSync(path.join(ETS, 'core/ReaderActions.ets'), 'utf8');
const windowDts = fs.readFileSync(path.join(U.ROOT, '.compiler/types/api/@ohos.window.d.ts'), 'utf8');

function methodBlock(marker) {
  const start = reader.indexOf(marker);
  if (start < 0) {
    return '';
  }
  const end = reader.indexOf('\n  }', start);
  return end < 0 ? reader.slice(start, start + 1000) : reader.slice(start, end);
}

console.log('\n[1] SDK 事实核对');
ok(/setWindowSystemBarEnable\(names: Array<'status'\s*\|\s*'navigation'>\): Promise<void>;/.test(windowDts),
  'SDK 提供 setWindowSystemBarEnable 成对 API');
ok(/does not affect the display of the status bar and/i.test(windowDts),
  'SDK 明确 layout full screen 不影响系统条显示（老实现根因）');

console.log('\n[2] 统一窗口落地入口');
const apply = methodBlock('private applyWindowImmersive(');
ok(apply.length > 0, '存在 applyWindowImmersive() 统一入口');
ok(/setWindowLayoutFullScreen\(true\)/.test(apply), '进入：布局全屏');
ok(/setWindowSystemBarEnable\(hiddenBars\)/.test(apply), '进入：隐藏系统条本身');
ok(/const hiddenBars: Array<'status' \| 'navigation'> = \[\]/.test(apply),
  '隐藏集合类型正确（ArkTS 空数组需显式类型标注）');
const enterLayout = apply.indexOf('setWindowLayoutFullScreen(true)');
const enterBars = apply.indexOf('setWindowSystemBarEnable(hiddenBars)');
ok(enterLayout >= 0 && enterBars > enterLayout, '进入顺序：先全屏布局再隐藏系统条');
ok(/setWindowSystemBarEnable\(shownBars\)/.test(apply), '退出：恢复系统条');
ok(/const shownBars: Array<'status' \| 'navigation'> = \['status', 'navigation'\]/.test(apply),
  '恢复集合含 status 与 navigation 两条');
ok(/setWindowLayoutFullScreen\(false\)/.test(apply), '退出：离开全屏布局');
const exitBars = apply.indexOf('setWindowSystemBarEnable(shownBars)');
const exitLayout = apply.indexOf('setWindowLayoutFullScreen(false)');
ok(exitBars >= 0 && exitLayout > exitBars, '退出顺序：先恢复系统条再退出全屏布局');

console.log('\n[3] 进入自动沉浸');
const restore = methodBlock('private applyImmersive()');
ok(/'reader\.immersive\.b', 1\)/.test(restore), '沉浸设置默认值为 1（首次进入即全屏）');
ok(/this\.applyWindowImmersive\(this\.immersiveOn\)/.test(restore),
  '进页面按恢复后的状态落地窗口');

const show = methodBlock('onPageShow(): void');
ok(/this\.applyWindowImmersive\(this\.immersiveOn\)/.test(show),
  '每次回到阅读页重新落地沉浸（覆盖从设置页/下拉返回）');

console.log('\n[4] 手动开关与离页复位');
const toggle = methodBlock('private toggleImmersive()');
ok(/this\.applyWindowImmersive\(next\)/.test(toggle), '手动切换走统一入口');
ok(/'reader\.immersive\.b', next \? 1 : 0/.test(toggle), '手动选择持久化，下次进入尊重用户选择');

const disappear = methodBlock('aboutToDisappear(): void');
ok(/this\.applyWindowImmersive\(false\)/.test(disappear), '离页复位系统条，避免其他页面顶到状态栏下');
ok(!/win\.setWindowLayoutFullScreen\(false\)/.test(disappear),
  '离页不再散落直接操作窗口的旧代码');

console.log('\n[5] 动作描述同步');
ok(/进入阅读默认开启，隐藏状态栏与导航栏/.test(actions),
  'ReaderActions 的 full_screen 描述同步为默认开启');

console.log('\n[6] 漫画阅读页同样自动沉浸（用户反馈：文字成功、漫画没有）');
const manga = fs.readFileSync(path.join(ETS, 'pages/MangaReaderPage.ets'), 'utf8');
function mangaBlock(marker) {
  const start = manga.indexOf(marker);
  if (start < 0) {
    return '';
  }
  const end = manga.indexOf('\n  }', start);
  return end < 0 ? manga.slice(start, start + 1000) : manga.slice(start, end);
}
ok(/private immersiveOn: boolean = false/.test(manga), '漫画页持有独立沉浸状态');
const mangaApply = mangaBlock('private applyWindowImmersive(');
ok(/setWindowLayoutFullScreen\(true\)/.test(mangaApply)
  && /setWindowSystemBarEnable\(hiddenBars\)/.test(mangaApply), '漫画页进入真正隐藏系统条');
ok(/setWindowSystemBarEnable\(shownBars\)/.test(mangaApply)
  && /setWindowLayoutFullScreen\(false\)/.test(mangaApply), '漫画页退出恢复系统条');
const mangaPrefs = mangaBlock('private loadMangaPrefs()');
ok(/'reader\.immersive\.b', 1\)/.test(mangaPrefs)
  && /this\.applyWindowImmersive\(this\.immersiveOn\)/.test(mangaPrefs),
  '漫画页沿用文字页的沉浸偏好，默认开启');
const mangaShow = mangaBlock('onPageShow(): void');
ok(/this\.applyWindowImmersive\(this\.immersiveOn\)/.test(mangaShow),
  '漫画页从子页返回重新落地沉浸');
ok(/this\.applyWindowImmersive\(false\)/.test(mangaBlock('aboutToDisappear(): void')),
  '漫画页离页复位，不影响其他页面');

console.log('\n[7] 翻章不重建页面：不重亮工具栏、不闪状态栏（用户反馈「还是弹」）');
const mangaJump = mangaBlock('private jump(');
ok(!/router\.replaceUrl/.test(mangaJump), '翻章不再 replaceUrl 重建页面实例');
ok(/this\.chapterIndex = target/.test(mangaJump) && /this\.load\(\)/.test(mangaJump),
  '原地改章号后复用 load()，页面状态/工具栏/沉浸保持连续');
ok(/this\.hideToolbar\(\)/.test(mangaJump), '翻章主动收起工具栏');
ok(/this\.chapterTitle = ''/.test(mangaJump), '清空标题让 load() 回填新章标题');
ok(/this\.resumePage = delta > 0 \? 0 : -1/.test(mangaJump)
  && /this\.resumeToEnd = delta < 0/.test(mangaJump),
  '保留「往前从章首、往回落末页」的接读语义');
ok(/this\.turning = true/.test(mangaJump) && /this\.turning = false/.test(mangaJump),
  '加载期间上锁，避免连续滑动连翻多章');
ok(/if \(this\.turning\) \{\s*\n\s*return;/.test(mangaJump), '锁定期内直接忽略重复翻章');
ok(!/mangaChapterHandoff/.test(manga), '不再依赖跨实例接力标记');

console.log('\n[8] 全屏模式正文顶部避让挖孔屏');
const moduleJson5 = fs.readFileSync(path.join(U.ROOT, 'entry/src/main/module.json5'), 'utf8');
const winImmersive = fs.readFileSync(path.join(ETS, 'theme/WindowImmersive.ets'), 'utf8');
const entryAbility = fs.readFileSync(path.join(ETS, 'entryability/EntryAbility.ets'), 'utf8');
ok(/"name": "avoid_cutout"/.test(moduleJson5) && /"value": "true"/.test(moduleJson5.slice(
  moduleJson5.indexOf('"name": "avoid_cutout"'), moduleJson5.indexOf('"name": "avoid_cutout"') + 80)),
  'module.json5 开启 avoid_cutout，使 TYPE_CUTOUT 成为有效避让区');
ok(/TOP_CUTOUT_INSET_KEY: string = 'topCutoutInsetVp'/.test(winImmersive),
  'WindowImmersive 定义顶部避让高度键');
ok(/AvoidAreaType\.TYPE_CUTOUT/.test(winImmersive) &&
  /AvoidAreaType\.TYPE_SYSTEM/.test(winImmersive) &&
  /Math\.max\(sys\.topRect\.height, cutout\.topRect\.height\)/.test(winImmersive),
  '取系统条与挖孔顶部高度的较大值（与 tvbox ScreenAdapter 同口径）');
ok(/win\.on\('avoidAreaChange', onAvoidAreaChange\)/.test(winImmersive),
  '订阅避让区变化，折叠/旋转/隐藏系统条时动态更新');
ok(/WindowImmersive\.watchTopInset\(win\)/.test(entryAbility),
  'EntryAbility 窗口就绪时启动避让区监听');
ok(/@StorageProp\(TOP_CUTOUT_INSET_KEY\) @Watch\('onCutoutInsetChange'\)/.test(reader),
  'ReaderPage 订阅顶部避让高度并响应变化');
ok(/this\.topSafeInsetVp = on \? this\.cutoutTopInsetVp : 0/.test(apply),
  '沉浸时启用顶部避让，退出沉浸归零');
const surface = reader.slice(reader.indexOf(".id('readerPageSurface')") - 260,
  reader.indexOf(".id('readerPageSurface')") + 40);
ok(/\.padding\(\{ top: this\.topSafeInsetVp \}\)/.test(surface),
  '正文根层 readerPageSurface 顶部应用避让 padding（视口随动，不影响分页）');

report();
