/**
 * 阅读器动作注册表断言测试（GAP-P0-02）
 *
 * 运行：node test/reader_actions_test.js
 *
 * 覆盖重点（都是「会出事」的地方）：
 *   · 每个动作 id 唯一（重复 id 会让排序与持久化静默错乱）
 *   · implemented 标记与 ReaderPage 实际方法一致（不许把没做的标成已做）
 *   · 排序：上移/下移/边界/clamp、setOrder 遇未知 id 必须整体拒绝而不是部分生效
 *   · 持久化：serialize → restore 往返一致；脏数据（空串/未知 id/重复 id/空白）不崩
 *   · actionEnabled / actionDisabledReason 的灰显与提示文案
 *   · 图标名必须在 HarmonyIcon 里真实存在（否则渲染成空白按钮）
 */
'use strict';

const path = require('path');
const fs = require('fs');
const U = require('./ai_test_util');
const { eq, ok, loadEts, ETS } = U;

const RA = loadEts(path.join(ETS, 'core/ReaderActions.ets'));
const {
  READER_ACTIONS, TEXT_SELECT_ACTIONS, ReaderActionRegistry,
  ACTION_GROUP_ORDER, ACTION_GROUP_LABELS, ACTION_GROUP_NAV,
  actionEnabled, actionDisabledReason,
} = RA;

const PAGE = path.join(ETS, 'pages/ReaderPage.ets');
const pageSrc = fs.readFileSync(PAGE, 'utf8');
const ICON_SRC = fs.readFileSync(path.join(ETS, 'ui/HarmonyIcon.ets'), 'utf8');

/* 从 HarmonyIcon 里抽真实存在的图标名 */
function realIcons() {
  const set = new Set();
  const re = /SYMBOL_MAP\.set\('([a-z0-9_-]+)'/g;
  let m;
  while ((m = re.exec(ICON_SRC)) !== null) {
    set.add(m[1]);
  }
  const re2 = /'([a-z0-9_-]+)':\s*'/g;
  while ((m = re2.exec(ICON_SRC)) !== null) {
    set.add(m[1]);
  }
  return set;
}

async function main() {
  /* ═══════════ 1. 表结构完整性 ═══════════ */
  ok(READER_ACTIONS.length > 0, '动作表非空');

  const ids = new Set();
  let dup = '';
  for (const a of READER_ACTIONS) {
    if (ids.has(a.id)) {
      dup = a.id;
    }
    ids.add(a.id);
  }
  eq(dup, '', '动作 id 无重复');

  let badGroup = '';
  for (const a of READER_ACTIONS) {
    if (ACTION_GROUP_ORDER.indexOf(a.group) < 0) {
      badGroup = a.id + ':' + a.group;
    }
  }
  eq(badGroup, '', '所有动作的分组都在 ACTION_GROUP_ORDER 内');

  let badField = '';
  for (const a of READER_ACTIONS) {
    if (!a.label || !a.icon || !a.desc || typeof a.order !== 'number') {
      badField = a.id;
    }
  }
  eq(badField, '', '每个动作 label/icon/desc/order 齐全');

  /* 至少要出现在一个菜单里，否则永远点不到 */
  let orphan = '';
  for (const a of READER_ACTIONS) {
    if (!a.inTopBar && !a.inMoreMenu && !a.inLongPress) {
      orphan = a.id;
    }
  }
  eq(orphan, '', '没有永远无法触达的孤儿动作');

  /* ═══════════ 2. 图标真实存在 ═══════════ */
  const icons = realIcons();
  ok(icons.size > 10, '能抽出 HarmonyIcon 图标集合（实际 ' + icons.size + ' 个）');
  let missingIcon = '';
  for (const a of READER_ACTIONS) {
    if (!icons.has(a.icon)) {
      missingIcon = a.id + ' -> ' + a.icon;
    }
  }
  eq(missingIcon, '', '所有动作图标在 HarmonyIcon 里存在');

  /* ═══════════ 3. implemented 标记必须诚实 ═══════════ */
  /* 已实现的动作，ReaderPage 里应该有对应痕迹（方法名/路由/关键字） */
  const EVIDENCE = {
    back: 'persistAndLeave',
    toc: 'openToc',
    search: 'openSearchContent',
    translate: 'openTranslate',
    dictionary: 'dictWord',
    chinese_convert: 'changeChineseConvert',
    font_family: 'changeFontFamily',
    settings: 'openSettings',
    page_flip: 'cyclePageFlip',
    theme: 'changeTheme',
    eye_care: 'toggleEye',
    auto_turn: 'toggleAutoTurn',
    bookmark: 'addBookmarkHere',
    bookmark_list: 'loadBookMarks',
    readaloud: 'openReadAloud',
    chapter_in_browser: 'openChapterInBrowser',
    ai_chat: 'openAiChatWithContext',
    source_debug: 'SourceDebugPage',
    read_stats: 'ReadRecordOverviewPage',
    export_marks: 'pages/MarkingListPage',
    /* 2026-12-17：划线列表页已从 ReaderPage 接通，查看/导出共用同一入口 */
    list_marks: 'pages/MarkingListPage',
    /* 2026-12-03 接线：以下 6 项此前标未实现，现已接 */
    full_screen: 'toggleImmersive',
    keep_screen_on: 'toggleKeepScreenOn',
    replace_rule: 'openReplaceRules',
    change_source: 'openChangeSource',
    cache_chapter: 'cacheCurrentChapter',
    cache_all: 'cacheWholeBook',
    /* 2026-12-08：「分享」接入 HarmonyOS 官方 Share Kit（systemShare 面板） */
    share: 'shareChapter',
    /* 2026-12-09：sourceCustom 由 setHidden('sourceCustom', ...) + hasCustomButton
       驱动（菜单项只在书源声明 customButton 时出现），此前缺证据项 */
    sourceCustom: "setHidden('sourceCustom'",
  };
  let lying = '';
  let checked = 0;
  for (const a of READER_ACTIONS) {
    if (!a.implemented) {
      continue;
    }
    const needle = EVIDENCE[a.id];
    if (needle === undefined) {
      lying = a.id + '（标已实现但测试没有证据项，需补 EVIDENCE）';
      continue;
    }
    checked++;
    if (pageSrc.indexOf(needle) < 0) {
      lying = a.id + '（声称已实现，但 ReaderPage 里找不到 ' + needle + '）';
    }
  }
  eq(lying, '', '所有 implemented=true 的动作在 ReaderPage 里都有实现痕迹');
  ok(checked >= 15, '实际校验了 ' + checked + ' 个已实现动作');

  /* 未实现的动作不能有实现痕迹（否则是标错了，会误灰显） */
  const NOT_IMPLEMENTED_IDS = READER_ACTIONS.filter((a) => !a.implemented).map((a) => a.id);
  /* 2026-12-08 复核：整表已无 implemented:false 的动作。
     · 「分享」接的是 HarmonyOS 官方 Share Kit 系统面板；
     · 「进度同步」从表里删除（与整库备份重叠，且没有单书推/拉的后端封装）；
     · 「替换净化」正文净化链路一直在（loadReplaceRules → 正文流水线 → 命中规则提示），
       旧说明「DAO 已就绪，阅读器未接入」是过期文案，已改成「已在正文生效」，
       绝不能再标灰或加「未接入」角标。 */
  eq(NOT_IMPLEMENTED_IDS.length, 0,
    '动作表里已没有「未实现」项（实际 ' + NOT_IMPLEMENTED_IDS.join(',') + '）');
  ok(READER_ACTIONS.every((a) => a.id !== 'progress_sync'), '进度同步已从菜单移除');
  ok(READER_ACTIONS.find((a) => a.id === 'share').label === '分享', '分享入口保留原名（接的是系统分享面板）');
  ok(NOT_IMPLEMENTED_IDS.indexOf('replace_rule') < 0, '替换净化已接线，不应再标未实现');
  ok(NOT_IMPLEMENTED_IDS.indexOf('cache_chapter') < 0, '缓存本章已接线，不应再标未实现');
  ok(NOT_IMPLEMENTED_IDS.indexOf('cache_all') < 0, '缓存全本已接线，不应再标未实现');

  /* 屏幕上不该再出现「未接入」：说明文案与实现必须一致 */
  const staleDesc = READER_ACTIONS.filter((a) => a.desc.indexOf('未接入') >= 0
    || a.desc.indexOf('尚未实现') >= 0).map((a) => a.id);
  eq(staleDesc.join(','), '', '没有任何动作说明还写着「未接入 / 尚未实现」');
  const replaceAct = READER_ACTIONS.find((a) => a.id === 'replace_rule');
  eq(replaceAct.implemented, true, '替换净化可点');
  ok(replaceAct.desc.indexOf('已在正文生效') > 0, '替换净化说明写明「已在正文生效」');
  eq(replaceAct.pendingText, undefined, '替换净化没有「未接入」角标');
  eq(actionDisabledReason(replaceAct, true), '', '替换净化有章节时无禁用提示');
  ok(actionEnabled(replaceAct, true) === true, '替换净化有章节时可点');

  /* 2026-12-08：底栏已有的一律不再进「更多」，避免同一入口出现两次 */
  const dupInBoth = READER_ACTIONS.filter((a) => a.inTopBar && a.inMoreMenu).map((a) => a.id);
  eq(dupInBoth.join(','), '', '底栏与更多菜单没有重复动作');
  const shareAct = READER_ACTIONS.find((a) => a.id === 'share');
  ok(shareAct.inTopBar === true && shareAct.inMoreMenu === false, '分享进了底栏且从更多移除');
  const translateAct = READER_ACTIONS.find((a) => a.id === 'translate');
  ok(translateAct.inTopBar === false && translateAct.inMoreMenu === true,
    '翻译退出底栏但留在更多菜单（功能不能因此消失）');
  ok(READER_ACTIONS.filter((a) => a.inTopBar).length === 7, '底栏共 7 个动作');

  /* pendingText 是给将来「底层有、链路没接」的动作留的通用能力，
     当前表里没人用，但仍要能被单独验证（默认措辞不变、自定义措辞生效）。 */
  const notImpl = { id: 'x', label: '试验', icon: 'more', group: 'tool', order: 99,
    inTopBar: false, inMoreMenu: true, inLongPress: false, implemented: false,
    needsChapter: false, desc: '测试用' };
  ok(actionDisabledReason(notImpl, true).indexOf('尚未实现') > 0, '默认提示「尚未实现」');
  ok(actionDisabledReason({ ...notImpl, pendingText: '未接入' }, true).indexOf('未接入') > 0,
    '带 pendingText 的未实现项用自定义措辞');

  /* ═══════════ 4. 注册表基础查询 ═══════════ */
  const reg = new ReaderActionRegistry();
  eq(reg.get('back').label, '返回', '按 id 取到动作');
  eq(reg.get('不存在的id'), undefined, '未知 id 返回 undefined');
  ok(reg.has('toc'), 'has() 命中');
  ok(!reg.has('不存在'), 'has() 未命中');

  const top = reg.topBar();
  ok(top.length >= 6, '顶栏动作数量 >= 6（实际 ' + top.length + '）');
  ok(top.every((a) => a.inTopBar), 'topBar() 只返回 inTopBar 的项');
  eq(top[0].id, 'back', '顶栏第一个是返回（order 0）');

  const more = reg.moreMenu();
  ok(more.length >= 18, '更多菜单动作数量 >= 18（实际 ' + more.length + '）');
  ok(more.every((a) => a.inMoreMenu), 'moreMenu() 只返回 inMoreMenu 的项');

  const lp = reg.longPress();
  ok(lp.length >= 2, '长按菜单至少 2 项（实际 ' + lp.length + '）');

  /* 分组聚合 */
  const grouped = reg.moreMenuGrouped();
  ok(grouped.length >= 4, '更多菜单分成 >= 4 组（实际 ' + grouped.length + '）');
  const groupIds = grouped.map((g) => g.group);
  const expectedOrder = ACTION_GROUP_ORDER.filter((g) => groupIds.indexOf(g) >= 0);
  eq(groupIds.join(','), expectedOrder.join(','), '分组按 ACTION_GROUP_ORDER 顺序输出');
  ok(grouped.every((g) => g.items.length > 0), '没有空分组');
  ok(grouped.every((g) => g.label && g.label.length > 0), '每组都有中文名');
  const totalInGroups = grouped.reduce((s, g) => s + g.items.length, 0);
  eq(totalInGroups, more.length, '分组内项数合计等于更多菜单总数');

  /* 统计诚实性：2026-12-08 起动作表里已没有灰项（分享接系统面板、净化说明改对） */
  eq(reg.implementedCount() + reg.pendingCount(), READER_ACTIONS.length,
    '已实现 + 未实现 = 总数');
  eq(reg.pendingCount(), 0, '动作表已全部实现（没有常驻灰项）');
  eq(reg.implementedCount(), READER_ACTIONS.length, '全部动作计入已实现');

  /* ═══════════ 5. 排序 ═══════════ */
  const r2 = new ReaderActionRegistry();
  const before = r2.topBar().map((a) => a.id);
  eq(before[0], 'back', '排序前第一个是 back');

  ok(r2.moveUp('back') === false, '第一个上移返回 false（边界）');

  /* 默认顶栏 = [back, toc, search, ...]；moveDown('back') 与紧邻的 toc 交换 */
  const secondId = before[1];
  ok(r2.moveDown('back') === true, 'back 下移成功');
  const after = r2.topBar().map((a) => a.id);
  eq(after[0], secondId, '下移后第二位顶上第一位');
  eq(after[1], 'back', 'back 落到第二位');

  ok(r2.moveUp('back') === true, 'back 从第 2 位上移成功');
  eq(r2.topBar()[0].id, 'back', 'back 回到第一位');

  const lastId = r2.topBar()[r2.topBar().length - 1].id;
  ok(r2.moveDown(lastId) === false, '最后一位下移返回 false（边界）');
  ok(r2.moveUp('不存在的id') === false, '未知 id 上移返回 false');
  ok(r2.moveDown('不存在的id') === false, '未知 id 下移返回 false');

  /* setOrder 原子性：含未知 id 必须整体拒绝 */
  const r3 = new ReaderActionRegistry();
  const snapshot = r3.topBar().map((a) => a.id);
  const rejected = r3.setOrder(['toc', '不存在的id', 'back']);
  ok(rejected === false, 'setOrder 含未知 id 返回 false');
  eq(r3.topBar().map((a) => a.id).join(','), snapshot.join(','),
    'setOrder 失败时不产生部分生效（顺序不变）');

  /* 合法 setOrder 生效 */
  const okSet = r3.setOrder(['toc', 'back']);
  ok(okSet === true, 'setOrder 合法输入返回 true');
  const reordered = r3.topBar().map((a) => a.id);
  eq(reordered[0], 'toc', 'setOrder 后 toc 排第一');
  eq(reordered[1], 'back', 'setOrder 后 back 排第二');

  /* resetOrder */
  r3.resetOrder();
  eq(r3.topBar()[0].id, 'back', 'resetOrder 后恢复默认（back 第一）');
  ok(r3.isDefaultOrder() === true, 'resetOrder 后 isDefaultOrder 为 true');

  const r4 = new ReaderActionRegistry();
  ok(r4.isDefaultOrder() === true, '新建注册表即为默认顺序');
  r4.moveDown('back');
  ok(r4.isDefaultOrder() === false, '排序变动后 isDefaultOrder 为 false');

  /* ═══════════ 6. 持久化往返 ═══════════ */
  const r5 = new ReaderActionRegistry();
  const raw0 = r5.serialize();
  ok(raw0.length > 0 && raw0.indexOf(',') > 0, 'serialize 产出逗号分隔串');
  eq(raw0.split(',').length, r5.topBar().length, 'serialize 项数等于顶栏数');

  r5.moveDown('back');
  const raw1 = r5.serialize();
  ok(raw1 !== raw0, '排序变动后 serialize 结果变化');

  const r6 = new ReaderActionRegistry();
  ok(r6.restore(raw1) === true, 'restore 成功');
  eq(r6.topBar().map((a) => a.id).join(','), r5.topBar().map((a) => a.id).join(','),
    'serialize → restore 往返顺序一致');

  /* 脏数据容错：不许抛异常 */
  let threw = '';
  const dirty = ['', '   ', ',', ',,,', '未知id', 'back,back,back', ' back , toc ',
    'back,未知id,toc', null, undefined];
  for (const d of dirty) {
    try {
      const rr = new ReaderActionRegistry();
      rr.restore(d);
    } catch (e) {
      threw = JSON.stringify(d) + ' -> ' + (e && e.message);
    }
  }
  eq(threw, '', 'restore 对脏数据不抛异常');

  /* 空串/无效串返回 false */
  const r7 = new ReaderActionRegistry();
  eq(r7.restore(''), false, 'restore("") 返回 false');
  eq(r7.restore('未知id,另一个未知'), false, 'restore 全是未知 id 返回 false');
  eq(r7.restore(null), false, 'restore(null) 返回 false');

  /* 重复 id 去重，不产生重复项 */
  const r8 = new ReaderActionRegistry();
  ok(r8.restore('back,back,toc,back') === true, '重复 id 串仍返回 true');
  const r8top = r8.topBar().map((a) => a.id);
  eq(r8top.filter((x) => x === 'back').length, 1, '重复 id 被去重');
  eq(r8top[0], 'back', '去重后顺序按首次出现');

  /* 空白字符应被 trim */
  const r9 = new ReaderActionRegistry();
  ok(r9.restore(' toc , back ') === true, '带空格的串可解析');
  eq(r9.topBar()[0].id, 'toc', 'trim 后 toc 排第一');

  /* ═══════════ 7. 可用性与提示 ═══════════ */
  const implNoCh = reg.get('toc');
  ok(actionEnabled(implNoCh, false) === true, '已实现且不依赖章节 → 可点');
  eq(actionDisabledReason(implNoCh, false), '', '可点时无原因文案');

  const implNeedCh = reg.get('search');
  ok(actionEnabled(implNeedCh, false) === false, '依赖章节但无章节 → 不可点');
  ok(actionDisabledReason(implNeedCh, false).indexOf('需要先加载章节') > 0,
    '无章节时提示「需要先加载章节」');
  ok(actionEnabled(implNeedCh, true) === true, '有章节后可点');

  /* 上面构造的未实现项：灰显逻辑仍然要能被单独验证
     （以后新增未做动作时立刻生效，不会被已实现项掩盖） */
  ok(actionEnabled(notImpl, true) === false, '未实现动作无论有无章节都不可点');

  /* ═══════════ 8. 文本选择菜单（P0-03 入口） ═══════════ */
  ok(TEXT_SELECT_ACTIONS.length >= 5, '文本选择菜单 >= 5 项（实际 '
    + TEXT_SELECT_ACTIONS.length + '）');

  const tsIds = new Set();
  let tsDup = '';
  for (const a of TEXT_SELECT_ACTIONS) {
    if (tsIds.has(a.id)) {
      tsDup = a.id;
    }
    tsIds.add(a.id);
  }
  eq(tsDup, '', '文本选择动作 id 无重复');

  const highlight = TEXT_SELECT_ACTIONS.find((a) => a.id === 'highlight');
  ok(highlight !== undefined, '划线动作已定义');
  eq(highlight.implemented, true, '划线已实现（GAP-P0-03 已接 DAO）');
  ok(highlight.desc.length > 0, '划线有说明文案');

  const note = TEXT_SELECT_ACTIONS.find((a) => a.id === 'note');
  ok(note !== undefined, '笔记动作已定义');
  eq(note.implemented, true, '笔记已实现（GAP-P0-03 已接 DAO）');

  /* 文本选择菜单里未实现的项应逐个有明确说明，不许留空让人猜 */
  for (const a of TEXT_SELECT_ACTIONS) {
    ok(a.desc.length > 0, `文本动作 ${a.id} 有说明文案`);
  }

  /* ═══════════ 9. 分组标签完整性 ═══════════ */
  for (const g of ACTION_GROUP_ORDER) {
    const label = ACTION_GROUP_LABELS.get(g);
    ok(label !== undefined && label.length > 0, '分组 ' + g + ' 有中文名');
  }

  /* ═══════════ 10. 自定义 defs（构造器可注入） ═══════════ */
  const tiny = new ReaderActionRegistry([
    {
      id: 'a', label: 'A', icon: 'back', group: ACTION_GROUP_NAV, order: 2,
      inTopBar: true, inMoreMenu: false, inLongPress: false,
      implemented: true, needsChapter: false, desc: 'a',
    },
    {
      id: 'b', label: 'B', icon: 'list', group: ACTION_GROUP_NAV, order: 1,
      inTopBar: true, inMoreMenu: false, inLongPress: false,
      implemented: false, needsChapter: false, desc: 'b',
    },
  ]);
  eq(tiny.topBar()[0].id, 'b', '自定义表按 order 排序（b=1 在 a=2 前）');
  eq(tiny.implementedCount(), 1, '自定义表已实现计数');
  eq(tiny.pendingCount(), 1, '自定义表未实现计数');
  eq(tiny.get('a').label, 'A', '自定义表按 id 取值');

  /* ═══════════ 11. 漫画正文兜底（书源 bookSourceType 标错） ═══════════ */
  const rbSrc = fs.readFileSync(path.join(ETS, 'viewmodel/ReadBookViewModel.ets'), 'utf8');
  ok(rbSrc.includes('mangaContentDetected: boolean = false'), '阅读 VM 有漫画内容检测标志');
  ok(rbSrc.includes('static looksLikeMangaParagraphs('),
    '检测基于真实正文而非书源元数据（避免静态规则误判）');
  ok(/this\.paragraphs = processed\.indented;[\s\S]{0,140}?looksLikeMangaParagraphs/.test(rbSrc),
    '正文加载完成后更新检测标志');
  ok(pageSrc.includes('this.vm.mangaContentDetected'), '阅读页据此显示切换入口');
  ok(pageSrc.includes('switchToMangaReader()'), '阅读页提供一键切换漫画模式');
}

main().then(() => U.finish(), U.guard);
