#!/usr/bin/env node
// 统计诊断错误码分布，用于区分「真错误」与「stub 缺失造成的误报」
const fs = require('fs');
const path = require('path');
const ts = require('ohos-typescript');
const ROOT = __dirname;
const PROJECT = path.resolve(ROOT, '..', 'project');
const SRC = path.join(PROJECT, 'entry', 'src', 'main', 'ets');
const { execSync } = require('child_process');

// 复用 check.js 的预处理：把它当模块加载不方便，这里直接读其导出的逻辑不可行，
// 改为调用 check.js --all 输出的解析不可靠 —— 因此本脚本内联一份最小 preprocess。
const ARKUI = new Set(['Column','Row','Stack','Flex','Grid','GridItem','List','ListItem','ListItemGroup','Scroll','Text','Span','Image','ImageSpan','Button','TextInput','TextArea','TextPicker','TimePicker','DatePicker','Toggle','Checkbox','CheckboxGroup','Radio','Slider','Progress','Divider','Blank','Video','Web','Canvas','Navigator','Swiper','Tabs','TabContent','TabBar','Refresh','Badge','Gauge','DataPanel','Select','Rating','Search','Marquee','PatternLock','LoadingProgress','QRCode','Stepper','StepperItem','RelativeContainer','SideBarContainer','Navigation','NavDestination','NavRouter','Panel','AlphabetIndexer','Counter','Circle','Ellipse','Line','Path','Polygon','Polyline','Rect','Shape','WaterFlow','FlowItem','ForEach','LazyForEach','Repeat','RichText','SymbolGlyph','EffectComponent','FormComponent','Component3D','PluginComponent','RemoteWindow','UIExtension','EmbeddedComponent','ContentSlot','Menu','MenuItem','MenuItemGroup']);
function skipNoise(s,i){const c=s[i];if(c==='/'&&s[i+1]==='/'){while(i<s.length&&s[i]!=='\n')i++;return i;}if(c==='/'&&s[i+1]==='*'){i+=2;while(i<s.length&&!(s[i]==='*'&&s[i+1]==='/'))i++;return i+2;}if(c==='"'||c==="'"||c==='`'){const q=c;i++;while(i<s.length){if(s[i]==='\\'){i+=2;continue;}if(s[i]===q)return i+1;i++;}return i;}return i;}
function matchBracket(s,open,o,c){let d=0,i=open;while(i<s.length){const j=skipNoise(s,i);if(j!==i){i=j;continue;}if(s[i]===o)d++;else if(s[i]===c){d--;if(d===0)return i;}i++;}return -1;}
function chainEnd(s,from){let i=from;for(;;){let k=i;while(k<s.length&&/\s/.test(s[k]))k++;if(s[k]!=='.')return i;k++;while(k<s.length&&/[\w$]/.test(s[k]))k++;while(k<s.length&&/\s/.test(s[k]))k++;if(s[k]!=='(')return i;const cl=matchBracket(s,k,'(',')');if(cl<0)return i;i=cl+1;}}
function rewrite(s,decl,bl){let i=0;while(i<s.length){const j=skipNoise(s,i);if(j!==i){i=j;continue;}if(s[i]!=='('){i++;continue;}let k=i-1;while(k>=0&&/\s/.test(s[k]))k--;if(k<0||!/[\w$]/.test(s[k])){i++;continue;}let ne=k+1;while(k>=0&&/[\w$]/.test(s[k]))k--;const nm=s.slice(k+1,ne);if(decl.has(nm)){i++;continue;}if(!ARKUI.has(nm)&&!bl.has(nm)){i++;continue;}const cp=matchBracket(s,i,'(',')');if(cp<0){i++;continue;}let p=cp+1;for(;;){const q=skipNoise(s,p);if(q!==p){p=q;continue;}if(/\s/.test(s[p])){p++;continue;}break;}if(s[p]!=='{'){i=cp+1;continue;}const cb=matchBracket(s,p,'{','}');if(cb<0){i++;continue;}const ce=chainEnd(s,cb+1);const chain=s.slice(cb+1,ce).trim();const body=s.slice(p+1,cb);return s.slice(0,cp+1)+chain+';{'+rewrite(body,decl,bl)+'}'+s.slice(ce);}return s;}
function preprocess(src){let out=src.replace(/\bstruct\s+([A-Za-z_$][\w$]*)/g,'class $1');const decl=new Set();const dr=/\b(?:class|interface|enum)\s+([A-Za-z_$][\w$]*)/g;let m;while((m=dr.exec(out))!==null)decl.add(m[1]);const bl=new Set();const br=/@Builder\s+(?:private\s+|public\s+)?([A-Za-z_$][\w$]*)\s*\(/g;while((m=br.exec(out))!==null)bl.add(m[1]);for(let i=0;i<12;i++){const n=rewrite(out,decl,bl);if(n===out)break;out=n;}return out;}

const files=[];
(function walk(d){for(const e of fs.readdirSync(d,{withFileTypes:true})){const p=path.join(d,e.name);if(e.isDirectory())walk(p);else if(e.name.endsWith('.ets'))files.push(p);}})(SRC);

const pre=new Map();
for(const f of files) pre.set(f,preprocess(fs.readFileSync(f,'utf8')));

const options={target:ts.ScriptTarget.ES2021,module:ts.ModuleKind.ESNext,moduleResolution:ts.ModuleResolutionKind.NodeJs,strict:true,noEmit:true,skipLibCheck:true,experimentalDecorators:true,esModuleInterop:true,baseUrl:ROOT,paths:{'@kit.*':['types/kits/@kit.*'],'@ohos.*':['types/api/@ohos.*'],'@arkts.*':['types/api/@arkts.*'],'@ohos/webrtc':['types/stub/webrtc.d.ts'],'*.so':['types/stub/native.d.ts']},types:[]};
const host=ts.createCompilerHost(options,true);
const oGet=host.getSourceFile.bind(host);
host.getSourceFile=(fn,lv,oe,sc)=>pre.has(fn)?ts.createSourceFile(fn,pre.get(fn),lv,true,ts.ScriptKind.TS):oGet(fn,lv,oe,sc);
const oRead=host.readFile.bind(host);
host.readFile=(fn)=>pre.has(fn)?pre.get(fn):oRead(fn);

const program=ts.createProgram(files,options,host);
const diags=[...program.getSyntacticDiagnostics(),...program.getSemanticDiagnostics()]
  .filter(d=>d.file&&!d.file.fileName.includes(path.sep+'types'+path.sep));

const stat=new Map();
for(const d of diags){
  const k=`${d.category===ts.DiagnosticCategory.Error?'E':'W'}${d.code}`;
  if(!stat.has(k)) stat.set(k,{n:0,msg:ts.flattenDiagnosticMessageText(d.messageText,' ').slice(0,110),cat:d.category,code:d.code});
  stat.get(k).n++;
}
const rows=[...stat.values()].sort((a,b)=>b.n-a.n);
console.log('═══ 诊断分布（E=错误 W=警告）═══');
for(const r of rows.slice(0,25)) console.log(`  ${(r.cat===ts.DiagnosticCategory.Error?'E':'W')}${r.code}  ×${String(r.n).padStart(4)}  ${r.msg}`);
console.log(`\n合计 ${diags.length} 条，其中错误 ${diags.filter(d=>d.category===ts.DiagnosticCategory.Error).length}`);

// ── 样例输出：每组前 3 条带位置 ──
if (process.argv.includes('--samples')) {
  console.log('\n═══ 样例 ═══');
  const want = [2532, 1005, 1128, 1146, 2693, 2416, 2348, 1003];
  for (const code of want) {
    const ds = diags.filter(d => d.code === code).slice(0, 3);
    if (ds.length === 0) continue;
    console.log(`\n── TS${code} ──`);
    for (const d of ds) {
      const { line, character } = d.file.getLineAndCharacterOfPosition(d.start);
      const f = d.file.fileName.replace(SRC + path.sep, '');
      console.log(`  ${f}:${line + 1}:${character + 1}  ${ts.flattenDiagnosticMessageText(d.messageText, ' ').slice(0, 100)}`);
      const src = d.file.text.split('\n')[line] || '';
      console.log(`    > ${src.trim().slice(0, 120)}`);
    }
  }
}
