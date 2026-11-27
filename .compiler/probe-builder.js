// 探测：struct→class 后，ArkUI builder 语法（Column() { ... }）能否被解析
const ts = require('ohos-typescript');

const CASES = {
  'A. struct→class + builder 块': `
class Hello {
  msg: string = 'x';
  build() {
    Column() {
      Text(this.msg).fontSize(16)
    }.width('100%')
  }
}`,
  'B. builder 块 + 链式': `
class P {
  build() {
    Column() { }.width('100%').height('50%')
  }
}`,
  'C. if 内 builder': `
class Q {
  build() {
    Column() {
      if (true) { Text('a') } else { Text('b') }
    }
  }
}`,
  'D. ForEach': `
class R {
  build() {
    Column() {
      ForEach([1,2], (n: number) => { Text(String(n)) })
    }
  }
}`,
};

for (const [name, code] of Object.entries(CASES)) {
  const sf = ts.createSourceFile('t.ets', code, ts.ScriptTarget.ES2021, true, ts.ScriptKind.TS);
  const diags = (sf.parseDiagnostics || []).map(d => `[${d.code}] ${ts.flattenDiagnosticMessageText(d.messageText, ' ')}`);
  console.log(`${diags.length === 0 ? '✓' : '✗'} ${name}`);
  diags.slice(0, 4).forEach(m => console.log('       ' + m));
}
