
const fs=require('fs'),path=require('path'),ts=require('ohos-typescript');
const ROOT=__dirname, TYPES=path.join(ROOT,'types');
const files=[];
(function w(d){for(const e of fs.readdirSync(d,{withFileTypes:true})){const p=path.join(d,e.name);
 if(e.isDirectory())w(p); else if(e.name.endsWith('.d.ts'))files.push(p);}})(TYPES);
const options={target:ts.ScriptTarget.ES2021,module:ts.ModuleKind.ESNext,
 moduleResolution:ts.ModuleResolutionKind.NodeJs,skipLibCheck:false,noEmit:true,
 baseUrl:ROOT,paths:{'@kit.*':['types/kits/@kit.*'],'@ohos.*':['types/api/@ohos.*'],
 '@arkts.*':['types/api/@arkts.*'],'@ohos/webrtc':['types/third/webrtc/index.d.ts'],
 '*.so':['types/stub/native.d.ts']},types:[]};
const host=ts.createCompilerHost(options,true);
const program=ts.createProgram(files,options,host);
const diags=[...program.getSyntacticDiagnostics(),...program.getSemanticDiagnostics()];
const byCode=new Map();
for(const d of diags){const k=d.code;byCode.set(k,(byCode.get(k)||0)+1);}
console.log('types/ 内部诊断总数:',diags.length);
for(const [k,n] of [...byCode.entries()].sort((a,b)=>b[1]-a[1]).slice(0,8)){
  const d=diags.find(x=>x.code===k);
  console.log(`  TS${k} x${n}: ${ts.flattenDiagnosticMessageText(d.messageText,' ').slice(0,110)}`);
}
// 重点：@ohos.window 的 import 是否解析
const winDiags=diags.filter(d=>d.file&&d.file.fileName.includes('@ohos.window'));
console.log('\n@ohos.window.d.ts 相关诊断:',winDiags.length);
winDiags.slice(0,5).forEach(d=>{
  const lc=d.file.getLineAndCharacterOfPosition(d.start);
  console.log(`  ${lc.line+1}: [TS${d.code}] ${ts.flattenDiagnosticMessageText(d.messageText,' ').slice(0,110)}`);
});
