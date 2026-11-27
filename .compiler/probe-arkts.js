// 探测 ohos-typescript 对 ArkTS 语法的支持程度
const ts = require('ohos-typescript');
console.log('版本:', ts.version, '| 有 createSourceFile:', typeof ts.createSourceFile === 'function');

const CASES = {
  'struct + 装饰器 + build()': `
@Component
struct Hello {
  @State msg: string = 'x';
  @Prop count: number = 0;
  build() {
    Column() {
      Text(this.msg).fontSize(16)
    }.width('100%')
  }
}`,
  'struct + @Builder + @Styles': `
@Builder
function card() { Text('a') }

@Component
struct Page {
  @Builder inner() { Text('b') }
  build() { Column() { this.inner() } }
}`,
  'ArkTS interface + 类型标注': `
interface Foo { a: number; b: string[] }
export class Bar {
  private n: number = 0;
  run(x: Foo): boolean { return x.a > 0; }
}`,
  '@Entry + @Component + 生命周期': `
@Entry
@Component
struct Index {
  aboutToAppear(): void {}
  build() { Row() { } }
}`,
};

for (const [name, code] of Object.entries(CASES)) {
  // 用 ScriptKind.TS 与 .ets 同名方式各试一次
  const sf = ts.createSourceFile('t.ets', code, ts.ScriptTarget.ES2021, true, ts.ScriptKind.TS);
  const diags = sf.parseDiagnostics || [];
  const msgs = diags.map(d => `[${d.code}] ${ts.flattenDiagnosticMessageText(d.messageText, ' ')}`);
  console.log(`${msgs.length === 0 ? '✓' : '✗'} ${name}: ${msgs.length === 0 ? '无语法错误' : msgs.length + ' 个错误'}`);
  msgs.slice(0, 3).forEach(m => console.log('     ' + m));
}
