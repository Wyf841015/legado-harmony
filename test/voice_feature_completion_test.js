/*
 * 语音设置四项功能补齐的定向守卫与纯逻辑测试：
 *   1. 音色池成员编辑 + 旁白按段轮换
 *   2. BGM 音频导入 / 池关联 / 朗读独立音轨播放
 *   3. 「以角色」正则规则 poolKind='role'、目标音色与音效预设真正进朗读链路
 *   4. 音效预设参数编辑 + 音高/语速在控制器与合成引擎落地
 *
 * 只跑本文件：node test/voice_feature_completion_test.js
 */
'use strict';
const fs = require('fs');
const path = require('path');
const U = require('./rule_test_util');
const { ok, report } = U;

const ETS = path.join(U.ROOT, 'entry/src/main/ets');
const read = (rel) => fs.readFileSync(path.join(ETS, rel), 'utf8').replace(/\r\n/g, '\n');

console.log('\n[1] 音色池轮换纯逻辑');
const rot = U.loadEts('core/VoicePoolRotation.ets');
const member = (voiceId, enabled) => {
  const m = { voiceId, enabled };
  return m;
};
ok(rot.enabledVoiceIdsOf([member('a', true), member('b', false), member('a', true),
  member('c', true), member('', true)]).join(',') === 'a,c',
  '启用成员去重并跳过空音色');
ok(rot.rotatedVoiceOf([], 3) === '', '无成员时不轮换');
ok(rot.rotatedVoiceOf(['a', 'b', 'c'], 0) === 'a'
  && rot.rotatedVoiceOf(['a', 'b', 'c'], 1) === 'b'
  && rot.rotatedVoiceOf(['a', 'b', 'c'], 4) === 'b'
  && rot.rotatedVoiceOf(['a', 'b', 'c'], -1) === 'a',
  '按段序号依次轮换，同一段结果稳定');
const pools = [
  { id: 'p1', enabled: true, isDefault: false },
  { id: 'p2', enabled: true, isDefault: false },
  { id: 'p3', enabled: true, isDefault: true },
  { id: 'p4', enabled: false, isDefault: true },
];
const membersByPool = new Map([
  ['p1', ['v1']], ['p2', []], ['p3', ['v3', 'v4']], ['p4', ['v5']]
]);
ok(rot.pickRotationPoolId(pools, membersByPool) === 'p3',
  '默认池优先且必须有启用成员');
membersByPool.delete('p3');
ok(rot.pickRotationPoolId(pools, membersByPool) === 'p1',
  '默认池无成员时退回第一个启用且有成员的池');
ok(rot.pickRotationPoolId(pools, new Map()) === '', '没有可用池时返回空串');

console.log('\n[2] 音效预设解析纯逻辑');
const eff = U.loadEts('core/VoiceEffectResolver.ets');
const presets = U.loadEts('core/VoiceEffectPreset.ets');
const makePreset = (name, pitch, speed, enabled, reverb, metal) => {
  const p = new presets.VoiceEffectPreset();
  p.name = name;
  p.pitch = pitch;
  p.speed = speed;
  p.enabled = enabled;
  p.reverbPreset = reverb;
  p.metal = metal;
  return p;
};
const catalog = [
  makePreset('不变声', 1, 1, true, 0, false),
  makePreset('男青年', 0.8, 1.1, true, 2, false),
  makePreset('机器人', 1.5, 0.9, true, 4, true),
  makePreset('停用', 0.5, 2, false, 0, false),
];
const neutral = eff.resolveVoiceEffectParams(catalog, '');
ok(neutral.pitch === 1 && neutral.speedFactor === 1 && neutral.tag === '',
  '空预设名返回中性参数');
const hero = eff.resolveVoiceEffectParams(catalog, '男青年');
ok(Math.abs(hero.pitch - 0.8) < 1e-6 && Math.abs(hero.speedFactor - 1.1) < 1e-6
  && hero.tag === 'p80s110',
  '按预设名解析音高/语速并生成缓存标签');
const robot = eff.resolveVoiceEffectParams(catalog, '机器人');
ok(robot.metal === true && robot.reverbPreset === 4, '混响与金属音参数一并解析');
const off = eff.resolveVoiceEffectParams(catalog, '停用');
ok(off.pitch === 1 && off.speedFactor === 1 && off.tag === '', '停用预设回退中性参数');
const missing = eff.resolveVoiceEffectParams(catalog, '没有这个预设');
ok(missing.pitch === 1 && missing.tag === '', '不存在的预设名不阻断朗读');
const clamp = eff.resolveVoiceEffectParams([makePreset('极端', 9, 9, true, 0, false)], '极端');
ok(clamp.pitch === 4 && clamp.speedFactor === 2, '音高与语速钳制在安全区间');

console.log('\n[3] 音色池 / BGM / 以角色 / 音效页面编辑能力');
const page = read('pages/VoiceSettingsPage.ets');
ok(page.includes("r.poolKind = REGEX_CAST_POOL_ROLE")
  && page.includes("r.itemId = this.fVoiceId")
  && page.includes("r.voiceEffect = this.fVoiceEffect")
  && page.includes("r.enabled = this.fEnabled"),
  '正则规则保存 role 类型、目标音色、音效预设与启停');
ok(page.includes('private addPoolMember(') && page.includes('private removePoolMember(')
  && page.includes('private togglePoolMember(') && page.includes('private makePoolDefault('),
  '音色池支持成员增删、启停与默认池设置');
ok(page.includes('private async importTracks()') && page.includes('pickBgmUris')
  && page.includes('importBgmTracks') && page.includes('private addTrackToPool(')
  && page.includes('private setBgmPoolActive(') && page.includes('private setBgmVolume('),
  'BGM 支持音频导入、曲目关联、选中池与音量设置');
ok(page.includes('private fPitch: number = 1') && page.includes('private fSpeed: number = 1')
  && page.includes('private fReverbPreset: number = 0') && page.includes('private fMetal: boolean = false')
  && page.includes('renameAndSave('),
  '音效预设支持音高/语速/混响/金属音编辑与改名保存');
ok(page.includes('choiceChip(') && !page.includes('.flexWrap(Wrap.Wrap)'),
  '选择态芯片用选中样式，换行容器符合本 SDK 的 FlexWrap');

const dao = read('data/dao/VoiceDao.ets');
ok(dao.includes('async setMemberEnabled(') && dao.includes('async setDefault(')
  && dao.includes('async setPoolEnabled(') && dao.includes('async removeMember('),
  'VoicePoolDao 补齐成员与池状态编辑');
ok(dao.includes('async setTrackEnabled(') && dao.includes('async setTrackVolume(')
  && dao.includes('async addTrackToPool(') && dao.includes('async removeTrackFromPool('),
  'BgmPoolDao 补齐曲目启停/音量/池关联');
ok(dao.includes('async setEnabled(') && dao.includes('async update('),
  'RegexCastRuleDao 补齐启停与编辑');
ok(dao.includes('async renameAndSave('),
  'VoiceEffectPresetDao 支持以预设名为主键的改名保存');

console.log('\n[4] 朗读链路真正消费四项配置');
const wiring = read('playback/ReadAloudWiring.ets');
const aloud = read('pages/ReadAloudPage.ets');
const ctrl = read('readaloud/ReadAloudController.ets');
const sysTts = read('readaloud/SystemTtsEngine.ets');
const bgm = read('playback/BgmPlayer.ets');
const prefs = read('utils/AppPrefs.ets');

ok(wiring.includes('setVoicePoolRotation(') && wiring.includes('rotatedVoiceOf(')
  && wiring.includes('this.rotationVoiceIds.length === 0'),
  '会话支持音色池轮换，并纳入路由启用条件');
ok(wiring.includes('setVoiceEffectPresets(') && wiring.includes('resolveVoiceEffectParams(')
  && wiring.includes('choice.pitch = effect.pitch')
  && wiring.includes('choice.speedFactor = effect.speedFactor')
  && wiring.includes('choice.effectTag = effect.tag'),
  '会话按角色/规则音效预设解析音高、语速与缓存标签');
ok(aloud.includes('loadVoicePoolRotation(') && aloud.includes('pickRotationPoolId(')
  && aloud.includes('new VoiceEffectPresetDao(store).all()'),
  '朗读页读取默认音色池成员与音效预设目录');
ok(aloud.includes('ruleBindingsTask') && aloud.includes('new CastVoiceBinding(r.name.trim()')
  && aloud.includes('session.setCastBindings(out)'),
  '正则规则的目标音色与音效并进角色绑定表');
ok(ctrl.includes('segmentIndex?: number') && ctrl.includes('hook(unit.segment.text, this.config.voice, unit.segmentIndex)')
  && ctrl.includes('effectTag') && ctrl.includes('this.config.speed * speedFactor'),
  '控制器按段序号路由并把音效参数计入缓存 key 与合成语速');
ok(sysTts.includes("extra['pitch'] = Math.min(2.0, Math.max(0.5, pitch > 0 ? pitch : 1))"),
  '系统 TTS 下发角色预设的音高倍率');
ok(prefs.includes('PREF_READ_ALOUD_BGM_POOL') && prefs.includes('PREF_READ_ALOUD_BGM_VOLUME'),
  'BGM 池与音量偏好已持久化');
ok(bgm.includes('class BgmPlayer') && bgm.includes('player.loop = true')
  && bgm.includes('applyFromPrefs(') && bgm.includes('importBgmTracks('),
  'BGM 独立 AVPlayer 循环播放并支持音频导入');
ok(bgm.includes("if (state === 'prepared')") && bgm.includes('player?.setVolume(this.volume * this.currentTrackVolume)')
  && !bgm.includes('player.setVolume(this.volume * chosen.volume)'),
  'BGM 音量在 prepared 之后设置，避免 prepare 前调用导致起播失败');
ok(aloud.includes('BgmPlayer.shared().applyFromPrefs(')
  && read('pages/AloudFloatPage.ets').includes('BgmPlayer.shared().applyFromPrefs(')
  && read('playback/AloudSessionHolder.ets').includes('BgmPlayer.shared().stop()'),
  '朗读页 / 浮动条 / 会话释放均同步 BGM 状态');

console.log('\n[5] 朗读模式辨识与翻页动画下拉');
const reader = read('pages/ReaderPage.ets');
const ttsPage = read('pages/TtsEnginePage.ets');
ok(wiring.includes('class ReadAloudVoiceMode') && wiring.includes('voiceMode(): ReadAloudVoiceMode')
  && wiring.includes("out.modeLabel = out.multiRole ? '多角色朗读' : '单引擎朗读'")
  && wiring.includes('this.chapterSource.castRuleCount()')
  && wiring.includes('this.chapterSource.localSpeakerCount()'),
  '会话按角色绑定/规则/人物档案统一算出两态模式（多角色朗读 / 单引擎朗读）');
ok(aloud.includes('voiceModeCard()') && aloud.includes('engineSelect()')
  && aloud.includes('Select(this.engines.map(') && aloud.includes('this.applyEngineByIndex(index)')
  && aloud.includes('this.currentEngineName()'),
  '朗读页状态卡显示模式，单引擎时用 Select 显示并切换当前引擎');
ok(aloud.includes('TtsEngineStore.shared().choose(engine.engineKey)'),
  '朗读页切换引擎会落盘，重启后仍记住当前引擎');
ok(ttsPage.includes('currentEngineBanner()') && ttsPage.includes('currentEngineKey === config.engineKey')
  && ttsPage.includes('currentEngineKey === TtsEngineStore.SYSTEM_ENGINE_KEY')
  && ttsPage.includes('refreshMultiRoleHint()'),
  '朗读引擎页顶部横幅显示当前引擎与多角色提示，系统引擎卡片同样有「当前」标识');
ok(reader.includes('pageFlipSelect()') && reader.includes('morePageFlipRow(')
  && reader.includes('private applyPageFlip(index: number)')
  && reader.includes('svm.setPageFlipAt(index)')
  && reader.includes('AppStorage.setOrCreate(\'readerPageFlipMode\', next)'),
  '阅读页更多菜单与阅读设置面板均用下拉框选翻页动画，并写同一份配置');
ok(prefs.includes("PREF_READ_ALOUD_MULTI_ROLE: string = 'readAloudMultiRole'")
  && aloud.includes('Toggle({ type: ToggleType.Switch, isOn: this.multiRoleOn })')
  && aloud.includes('this.onToggleMultiRole(isOn)')
  && aloud.includes('session.setMultiRoleEnabled(on)')
  && aloud.includes('PREF_READ_ALOUD_MULTI_ROLE, on ? 1 : 0')
  && aloud.includes('session.restartCurrentSegment()')
  && wiring.includes('setMultiRoleEnabled(on: boolean): void')
  && wiring.includes('async restartCurrentSegment(): Promise<boolean>')
  && wiring.includes('if (!this.multiRoleEnabled || this.voiceCatalog.length === 0')
  && wiring.includes('if (!this.multiRoleEnabled) {')
  && wiring.indexOf('if (!this.multiRoleEnabled) {') < wiring.indexOf('rotatedVoiceOf(this.rotationVoiceIds, segmentIndex)')
  && wiring.includes('out.multiRole = out.multiRoleOn && out.configured'),
  '朗读页有「多角色朗读」开关：切换立即落盘、生效并重开当前段，重启后保持');
ok(wiring.includes('if (out.multiRoleOn && out.rotationCount > 0)'),
  '单引擎模式短路整条按段路由（含旁白轮换），不会因轮换音色属于其他引擎而继续换引擎');

report();
