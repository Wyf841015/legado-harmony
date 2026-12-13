/** comic-library OPDS 源兼容性静态验证 */
'use strict';
const fs=require('fs'),path=require('path');
const R=path.join(__dirname,'..');
const rd=p=>fs.readFileSync(path.join(R,p),'utf8');
const mgr=rd('entry/src/main/ets/net/OpdsDownloadManager.ets');
const page=rd('entry/src/main/ets/pages/OpdsPage.ets');
let p=0,f=0;
const ok=(n,c)=>{console.log((c?'  ✓ ':'  ✗ ')+n);c?p++:f++;};
console.log('\n== comic-library 源兼容 ==');
ok('下载后缀推断 suffixOf', mgr.includes('suffixOf(task)'));
ok('识别 cbz/zip（解析层 urlToExt）', rd('entry/src/main/ets/net/OpdsParser.ets').includes("ext === 'zip') return 'cbz'"));
ok('MIME comic/zip → cbz（解析层 mimeToExt）', rd('entry/src/main/ets/net/OpdsParser.ets').includes("m.indexOf('comic') >= 0"));
ok('任务带 format/ext 字段', mgr.includes('format: string') && mgr.includes('ext: string') && page.includes('task.ext = link.ext'));
ok('不再写死 .epub', !mgr.includes("'_')}.epub`"));
console.log(`\n合计 ${p+f}: ${p} 通过 / ${f} 失败\n`);
process.exit(f>0?1:0);
