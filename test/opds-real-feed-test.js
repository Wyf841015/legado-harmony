/**
 * 用真实 Wenku8 OPDS feed 验证 OpdsParser.ets 的条目判定逻辑。
 * 严格按源码分支复刻（HTML 实体解码 + link 标志收集 + 分类判定）。
 */
const fs=require('fs');
const decode=s=>s.replace(/&#(\d+);/g,(_,d)=>String.fromCodePoint(+d)).replace(/&#x([0-9a-f]+);/gi,(_,h)=>String.fromCodePoint(parseInt(h,16)));
function parseFile(file){
  const xml=fs.readFileSync(file,'utf8');
  const feedTitle=decode((xml.match(/<feed[\s\S]*?<title>([\s\S]*?)<\/title>/)||[])[1]||'').trim();
  const entries=[...xml.matchAll(/<entry>([\s\S]*?)<\/entry>/g)].map(m=>m[1]);
  return {feedTitle,entries};
}
function classify(entry){
  const title=decode((entry.match(/<title>([\s\S]*?)<\/title>/)||[])[1]||'').trim();
  const id=(entry.match(/<id>([\s\S]*?)<\/id>/)||[])[1]||'';
  const author=decode(((entry.match(/<author>[\s\S]*?<name>([\s\S]*?)<\/name>/)||[])[1]||'')).trim();
  const links=[...entry.matchAll(/<link ([^>]*)\/>/g)].map(m=>{
    const a={};for(const [,k,v] of m[1].matchAll(/(\w+)="([^"]*)"/g))a[k]=v;return a;
  });
  let hasAcq=false,hasNav=false,hasImage=false,firstCatalogHref='',firstOtherHref='',coverUrl='',downloadUrl='',format='',isExternal=false,detailUrl='';
  for(const l of links){
    const rel=l.rel||'',href=l.href||'',type=l.type||'';
    if(rel.includes('/image')&&!coverUrl){coverUrl=href;hasImage=true;}
    if(rel.includes('acquisition')||rel==='preview'){hasAcq=true;if(!downloadUrl){downloadUrl=href;format=type;}}
    if(type.includes('opds-catalog')||type.includes('opds+xml')||rel.includes('subsection')){
      hasNav=true;if(!firstCatalogHref)firstCatalogHref=href;
    }
    if(!firstOtherHref&&(rel.length===0||rel.includes('alternate')))firstOtherHref=href;
    if(type.includes('text/html')&&href){isExternal=true;detailUrl=href;}
  }
  let isCatalog;
  if(hasAcq)isCatalog=false;
  else if(firstCatalogHref||hasNav){isCatalog=true;isExternal=false;detailUrl=firstCatalogHref;}
  else if(hasImage||coverUrl)isCatalog=false;
  else isCatalog=true;
  if(!detailUrl)detailUrl=firstOtherHref||id;
  return {title,id,author,coverUrl,downloadUrl,format,detailUrl,isCatalog,isExternal};
}
function report(file,label){
  const {feedTitle,entries}=parseFile(file);
  console.log(`\n════ ${label} (${entries.length} 条) ════`);
  console.log('feed 标题:',feedTitle);
  let ok=0;
  for(const e of entries){
    const c=classify(e);
    const kind=c.isExternal?'外部链接':c.isCatalog?'目录  ':'书    ';
    console.log(`  [${kind}] ${c.title.slice(0,32)} | 封面:${c.coverUrl?'Y':'N'} 下载:${c.downloadUrl?'Y':'N'}`);
    ok++;
  }
  return ok;
}
const a=report('/tmp/opds-feed.xml','导航 feed');
const b=report('/tmp/opds-books.xml','书列表 feed');
console.log(`\n总计解析 ${a+b} 条，无异常`);
