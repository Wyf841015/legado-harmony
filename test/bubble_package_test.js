/**
 * 气泡包管理（service/BubblePackageManager.ets）纯逻辑单测。
 * 只测清单校验与包名安全（ZIP 读写需真机）。
 */
const path = require('path');
const Module = require('module');
const U = require('./ai_test_util');
const { eq, ok, loadEts, ETS } = U;

const STUBS = {
  '@kit.AbilityKit': { common: {} },
  '@kit.CoreFileKit': { fileIo: {}, picker: {} },
  '@kit.ArkTS': { util: {} },
  '@ohos.zlib': {}
};
const origLoad = Module._load;
Module._load = function (request, parent, isMain) {
  if (STUBS[request] !== undefined) {
    return STUBS[request];
  }
  if (typeof request === 'string' && (request.startsWith('@kit.') || request.startsWith('@ohos.'))) {
    return {};
  }
  return origLoad.apply(this, arguments);
};

const BP = loadEts(path.join(ETS, 'service/BubblePackageManager.ets'));
const { isSafePackageName, isValidStyleJson } = BP;

console.log('\n== 1. 包名安全（路径穿越防护） ==');
{
  eq(isSafePackageName('cute'), true, '普通包名');
  eq(isSafePackageName('my_pack-2'), true, '下划线/连字符/数字');
  eq(isSafePackageName(''), false, '空名');
  eq(isSafePackageName('.'), false, '单点');
  eq(isSafePackageName('..'), false, '双点');
  eq(isSafePackageName('../etc'), false, '路径穿越');
  eq(isSafePackageName('a/b'), false, '斜杠');
  eq(isSafePackageName('包'), false, '非 ASCII 拒绝');
  eq(isSafePackageName('a b'), false, '空格拒绝');
}

console.log('\n== 2. style.json 清单校验 ==');
{
  eq(isValidStyleJson('{"color":"#fff"}'), true, '合法对象');
  eq(isValidStyleJson('{}'), true, '空对象合法');
  eq(isValidStyleJson('[]'), true, '数组也算对象');
  eq(isValidStyleJson(''), false, '空串');
  eq(isValidStyleJson('   '), false, '纯空白');
  eq(isValidStyleJson('not json'), false, '非法 JSON');
  eq(isValidStyleJson('null'), false, 'null 无效');
}

U.finish();
