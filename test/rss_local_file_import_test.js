/**
 * 订阅源「浏览本地文件导入」接线断言
 *
 * 运行：node test/rss_local_file_import_test.js
 *
 * 用户诉求：订阅源管理 → 导入订阅源，除了粘贴 JSON/网址，还应能打开系统
 * 文件选择器浏览本地 .json / .txt 文件，选中后由「开始导入」读取文件内容。
 * 本测试只做源码级接线核对（页面依赖 ArkUI 运行时，无法在 Node 直接加载）。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const U = require('./rule_test_util');
const { ok, report } = U;

const src = fs.readFileSync(
  path.join(U.ROOT, 'entry/src/main/ets/pages/RssSourceManagePage.ets'), 'utf8')
  .replace(/\r\n/g, '\n');

ok(src.includes("import { picker } from '@kit.CoreFileKit';"), '引入文件选择器 picker');
ok(src.includes("import { fileIo as fs } from '@kit.CoreFileKit';"), '引入文件读写 fs');
ok(src.includes("import { common } from '@kit.AbilityKit';"), '引入 common 上下文类型');
ok(src.includes("import { util } from '@kit.ArkTS';"), '引入 util TextDecoder');

ok(src.includes('private pickedFileUri: string = \'\'') &&
  src.includes('private pickedFilePath: string = \'\''), '保存已选文件 URI 与展示路径状态');

ok(src.includes('private async pickRssFile(): Promise<void>'), '存在本地文件选择方法');
ok(src.includes('new picker.DocumentViewPicker(ctx)'), '使用 DocumentViewPicker');
ok(src.includes('pickerInst.select(options)'), '调用系统文件选择器 select');
ok(src.includes(".fileSuffixFilters = ['订阅源文件|.json,.txt', '所有文件|.*']"),
  '文件类型过滤支持 .json / .txt');

ok(src.includes('private readPickedFileText(): string'), '存在读取已选文件内容方法');
ok(src.includes('fs.openSync(this.pickedFileUri, fs.OpenMode.READ_ONLY)'), '按选中 URI 只读打开文件');
ok(src.includes('util.TextDecoder.create(\'utf-8\')'), '按 UTF-8 解码文件内容');
ok(src.includes('this.clearPickedFile();\n    return text;'), '读取成功后清理选择态');
ok(src.includes('RSS_IMPORT_FILE_MAX_BYTES: number = 8 * 1024 * 1024') &&
  src.includes('stat.size > RSS_IMPORT_FILE_MAX_BYTES'), '超大文件设 8MB 上限并提前中止，避免主线程 OOM');
ok(src.includes('stat.size <= 0') && src.includes('所选文件为空'), '空文件给出明确提示并清理选择态');
ok(src.includes('text.charCodeAt(0) === 0xFEFF') && src.includes('text.substring(1)'),
  '兼容带 UTF-8 BOM 的本地订阅源文件');

ok(src.includes('let input: string = this.importText;'), '导入入口先准备输入内容');
ok(src.includes('if (this.pickedFileUri.length > 0)') &&
  src.includes('input = text;'), '已选本地文件优先于输入框内容');
ok(src.includes('this.vm.importJson(input, this.importOverwrite)'),
  '文件内容交给既有 importJson 导入流程');
ok(src.includes('请粘贴订阅源 JSON / 网址，或选择本地文件'), '无输入时给出明确提示');

ok(src.includes("label: this.pickedFilePath.length > 0 ? '重新选择本地文件' : '选择本地文件'"),
  '导入面板有「选择本地文件 / 重新选择本地文件」按钮');
ok(src.includes("Text('已选文件（导入时优先使用）')"), '选中后展示文件优先级提示');
ok(src.includes('Text(this.pickedFilePath)'), '展示解码后的完整文件路径');
ok(src.includes('variant: APP_BTN_TONAL'), '文件选择按钮走统一 AppButton TONAL 样式');

ok(src.includes('// 用户手动输入时丢弃已选本地文件') &&
  /onChange\(\(v: string\): void => \{[\s\S]{0,200}?if \(this\.pickedFileUri\.length > 0\)/.test(src),
  '手动编辑输入框时丢弃已选文件');
ok((src.match(/clearPickedFile\(\)/g) || []).length >= 7,
  '打开/取消/关闭/返回/导入/清除按钮均清理已选文件状态');

report('订阅源本地文件导入');
