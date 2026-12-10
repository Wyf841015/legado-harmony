/*
 * 1.0.9 第五层①「播放页进入自动全屏沉浸」守卫测试。
 *
 * 音频播放页（AudioPlayPage）与朗读播放页（ReadAloudPage）都是自绘顶栏 +
 * Navigation.hideTitleBar(true) 的沉浸式播放器，但没有真正隐藏系统条。
 * 本层把第四层阅读页那套「布局全屏 + setWindowSystemBarEnable([])」抽成
 * theme/WindowImmersive，供播放页复用，并保持三处落地：
 *   aboutToAppear（进页）、onPageShow（返回）、aboutToDisappear（离页复位）。
 *
 * 关键坑（与第四层同一个）：
 *   setWindowLayoutFullScreen(true) 只让布局不避让系统条，不隐藏系统条本身。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const U = require('./rule_test_util');
const { ok, eq, report } = U;

const ETS = path.join(U.ROOT, 'entry/src/main/ets');
const util = fs.readFileSync(path.join(ETS, 'theme/WindowImmersive.ets'), 'utf8');
const audio = fs.readFileSync(path.join(ETS, 'pages/AudioPlayPage.ets'), 'utf8');
const aloud = fs.readFileSync(path.join(ETS, 'pages/ReadAloudPage.ets'), 'utf8');

function block(src, marker, len) {
  const start = src.indexOf(marker);
  if (start < 0) {
    return '';
  }
  const end = src.indexOf('\n  }', start);
  return src.slice(start, end < 0 ? start + (len || 900) : end);
}

console.log('\n[1] 统一工具');
ok(/export const IMMERSIVE_PREF_KEY: string = 'reader\.immersive\.b'/.test(util),
  '与阅读页共用同一个沉浸偏好键（全局口径一致）');
ok(/export const IMMERSIVE_PREF_DEFAULT: number = 1/.test(util), '默认开启');
const apply = block(util, 'static apply(');
ok(/setWindowLayoutFullScreen\(true\)/.test(apply) && /setWindowSystemBarEnable\(hiddenBars\)/.test(apply),
  '进入：布局全屏 + 隐藏系统条');
ok(/const hiddenBars: Array<'status' \| 'navigation'> = \[\]/.test(apply), '隐藏集合类型显式标注');
ok(/setWindowSystemBarEnable\(shownBars\)/.test(apply) && /setWindowLayoutFullScreen\(false\)/.test(apply),
  '退出：恢复系统条 + 退出全屏布局');
const enterLayout = apply.indexOf('setWindowLayoutFullScreen(true)');
const enterBars = apply.indexOf('setWindowSystemBarEnable(hiddenBars)');
ok(enterLayout >= 0 && enterBars > enterLayout, '进入顺序：先全屏布局再隐藏系统条');
const exitBars = apply.indexOf('setWindowSystemBarEnable(shownBars)');
const exitLayout = apply.indexOf('setWindowLayoutFullScreen(false)');
ok(exitBars >= 0 && exitLayout > exitBars, '退出顺序：先恢复系统条再退出全屏布局');
ok(/static loadAndApply\(ctx: common\.Context\): Promise<boolean>/.test(util),
  '提供「读偏好并落地」的便捷入口');

console.log('\n[2] 音频播放页');
ok(/import \{ WindowImmersive \} from '\.\.\/theme\/WindowImmersive'/.test(audio), '已接入工具');
ok(/private immersiveOn: boolean = false/.test(audio) && /private immersiveLoaded: boolean = false/.test(audio),
  '持有沉浸态与「偏好已解析」标记');
ok(/WindowImmersive\.loadAndApply\(getContext\(this\) as common\.Context\)/.test(
  block(audio, 'aboutToAppear(): void')), '进页读取偏好并落地');
const audioShow = block(audio, 'onPageShow(): void');
ok(/if \(this\.immersiveLoaded\)/.test(audioShow) && /WindowImmersive\.apply\(/.test(audioShow),
  '返回页时重新落地（且跳过首次未解析的 false）');
ok(/WindowImmersive\.apply\(getContext\(this\) as common\.Context, false\)/.test(
  block(audio, 'aboutToDisappear(): void')), '离页恢复系统条');

console.log('\n[3] 朗读播放页');
ok(/import \{ WindowImmersive \} from '\.\.\/theme\/WindowImmersive'/.test(aloud), '已接入工具');
ok(/private immersiveOn: boolean = false/.test(aloud) && /private immersiveLoaded: boolean = false/.test(aloud),
  '持有沉浸态与「偏好已解析」标记');
ok(/WindowImmersive\.loadAndApply\(getContext\(this\) as common\.Context\)/.test(
  block(aloud, 'aboutToAppear(): void')), '进页读取偏好并落地');
const aloudShow = block(aloud, 'onPageShow(): void');
ok(/if \(this\.immersiveLoaded\)/.test(aloudShow) && /WindowImmersive\.apply\(/.test(aloudShow),
  '返回页时重新落地');
ok(/WindowImmersive\.apply\(getContext\(this\) as common\.Context, false\)/.test(
  block(aloud, 'aboutToDisappear(): void')), '离页恢复系统条');

console.log('\n[4] 不破坏后台播放语义');
ok(/AloudFloatOverlay\.setSuppressed\(false\)/.test(block(aloud, 'aboutToDisappear(): void')),
  '朗读离页仍把控制权交给浮动条（后台播放不回归）');
ok(/this\.session\.detach\(this\.observerToken\)/.test(block(audio, 'aboutToDisappear(): void')),
  '音频离页仍只解绑不 release（声音继续）');

report();
