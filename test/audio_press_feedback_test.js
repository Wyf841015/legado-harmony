/**
 * 第二层③「按压反馈推广到音频播放交互」守卫（1.0.9）。
 *
 * 为什么要测：第二层①②把 clickEffect 用于导航/工具栏/详情页按钮组，第二层③补齐
 * 音频播放页（transportBar 5 键 + auxBar 3 键 + 顶部返回）与朗读悬浮条（播放/关闭），
 * 让「按下」的物理反馈覆盖所有核心交互场景。缩放是绘制变换，不改布局/点击区域。
 *
 * 边界：禁用态仍用 stateStyles opacity 0.4，clickEffect 只是叠加反馈，不改交互逻辑。
 *
 * 静态源码守卫。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const U = require('./rule_test_util');
const { ok, eq, report } = U;

const ETS = path.join(U.ROOT, 'entry/src/main/ets');
const audio = fs.readFileSync(path.join(ETS, 'pages/AudioPlayPage.ets'), 'utf8');
const floatBar = fs.readFileSync(path.join(ETS, 'pages/AloudFloatPage.ets'), 'utf8');
const EFFECT = /\.clickEffect\(\{ level: ClickEffectLevel\.LIGHT, scale: 0\.96 \}\)/g;

console.log('\n[1] 音频播放页按压反馈');
const audioEffects = (audio.match(EFFECT) || []).length;
eq(audioEffects, 5, 'transport 5 键保留 clickEffect');
const audioState = (audio.match(/stateStyles\(\{ pressed: \{ opacity: 0\.6 \} \}\)/g) || []).length;
eq(audioState, 5, '5 处 transport stateStyles 一一对应');
ok(audio.includes("import { HIconButton } from '../ui/AppTopBar'")
  && /HIconButton\(\{\s*name: 'chevron_left'/.test(audio),
  '顶部返回按钮已收口到公共 HIconButton（内置按压态与无障碍描述）');
ok(/\.accessibilityDescription\('进15秒'\)[\s\S]{0,80}\.clickEffect/.test(audio),
  'transport 的进15秒按钮在描述后接 clickEffect');

console.log('\n[2] 朗读悬浮条补点击缩放');
const floatEffects = (floatBar.match(EFFECT) || []).length;
eq(floatEffects, 2, '朗读悬浮条播放/暂停 + 停止朗读各 1 处');
ok(/\.accessibilityDescription\(this\.playing \? '暂停朗读' : '继续朗读'\)[\s\S]{0,200}\.clickEffect/.test(floatBar),
  '播放/暂停按钮的 clickEffect 在禁用态 stateStyles 之后');

console.log('\n[3] 回归守卫：不回退、不踩 stateStyles scale 坑');
ok(/stateStyles\(\{ pressed: \{ opacity: 0\.6 \}, disabled: \{ opacity: 0\.4 \} \}\)/.test(floatBar),
  '悬浮条禁用态 opacity 0.4 保留');
ok(!/pressed: \{[^}]*scale:/.test(audio + floatBar),
  '不在 stateStyles 里写 scale（编译错误 10905203）');

report();
