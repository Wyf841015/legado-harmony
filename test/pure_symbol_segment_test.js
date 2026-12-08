/**
 * 纯符号段过滤测试：hasSpeakableText 必须只认「能读出声」的字符。
 * 从 ArkTS 源码抠函数体，不依赖鸿蒙运行时。
 */
const fs = require('fs');
const path = require('path');
const assert = require('assert');

const src = fs.readFileSync(path.join(__dirname,
  '../entry/src/main/ets/readaloud/SpeechSplitter.ets'), 'utf8');
const m = src.match(/static hasSpeakableText\(text: string\): boolean \{\s*return ([^;]+);/);
assert(m, 'hasSpeakableText 未找到');
const expr = m[1].replace(/\\u/g, '\\u'); // 保持正则中的 Unicode 转义
const hasSpeakable = new Function('text', `return ${expr};`);

let pass = 0;
function check(name, text, expected) {
  const actual = hasSpeakable(text);
  assert.strictEqual(actual, expected, `${name} "${text}": 期望 ${expected} 实际 ${actual}`);
  console.log(`  ✓ ${name} → ${actual}`);
  pass++;
}

console.log('hasSpeakableText 纯符号过滤测试:');
check('省略号', '…………', false);
check('三个点', '...', false);
check('破折号', '————', false);
check('中文句号', '。。。。。', false);
check('标点组合', '！？、；：，。', false);
check('星号', '***', false);
check('空白', '   \t\n ', false);
check('中文', '你好', true);
check('英文', 'Hello', true);
check('数字', '2026', true);
check('中英混合', '第1章 Hello', true);
check('带标点的句子', '你好，世界！', true);
check('日文假名', 'こんにちは', true);
check('繁体中文', '繁體中文', true);
console.log(`\n通过 ${pass}/${pass}`);
