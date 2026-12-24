/** 划线/笔记快速查看列表页 静态验证 */
'use strict';
const fs=require('fs'),path=require('path');
const R=path.join(__dirname,'..');
const rd=p=>fs.readFileSync(path.join(R,p),'utf8');
const page=rd('entry/src/main/ets/pages/MarkingListPage.ets');
const reader=rd('entry/src/main/ets/pages/ReaderPage.ets');
const actions=rd('entry/src/main/ets/core/ReaderActions.ets');
const routes=rd('entry/src/main/resources/base/profile/main_pages.json');
let p=0,f=0;
const ok=(n,c)=>{console.log((c?'  ✓ ':'  ✗ ')+n);c?p++:f++;};
console.log('\n== 划线列表页 ==');
ok('新页面存在', page.includes('struct MarkingListPage'));
ok('路由注册', routes.includes('pages/MarkingListPage'));
ok('全书标记 loadBook', page.includes('vm.loadBook()'));
ok('筛选 全部/划线/笔记', page.includes("filterTab('全部") && page.includes("filterTab('划线") && page.includes("filterTab('笔记"));
ok('筛选计数在 Builder 内依赖 this.rows 而非按值传参',
  page.includes('filterTab(labelPrefix: string, value: number)') &&
  page.includes("Text(labelPrefix + ' ' + (value === 0 ? this.rows.length"));
ok('点条目跳转', page.includes('MARK_JUMP_CHAPTER') && page.includes('router.back()'));
ok('更多菜单加查看划线', actions.includes("id: 'list_marks'") && actions.includes("label: '查看划线'"));
ok('ReaderPage 打开列表', reader.includes("url: 'pages/MarkingListPage'"));
ok('回阅读页消费跳转', reader.includes('consumeMarkJump') && reader.includes("AppStorage.get<number>('markJumpChapter')"));
ok('用 jumpToChapterPos 跳章+定位', reader.includes('this.vm.jumpToChapterPos(chapter, pos)'));
console.log(`\n合计 ${p+f}: ${p} 通过 / ${f} 失败\n`);
process.exit(f>0?1:0);
