#!/usr/bin/env bash
# 漫画模块（entry/src/main/ets/comic/）一键验证：类型检查 + Node 转译断言
#
#   ./test/run_comic_tests.sh
#
# 两步都过才算完成：
#   ① .compiler 真类型检查（0 错误）
#   ② Node 把 .ets 转成 CommonJS 后跑断言（自然排序 / 地址补全 / 页序 / 预取窗口 /
#      失败隔离 / 进度换算 / 目录扫描）
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

echo '═══ ① 类型检查（.compiler） ═══'
( cd "$ROOT/.compiler" && ./run.sh ../entry/src/main/ets/comic/MangaPageParser.ets \
    ../entry/src/main/ets/comic/MangaReaderState.ets \
    ../entry/src/main/ets/comic/MangaLoader.ets \
    ../entry/src/main/ets/comic/LocalMangaScanner.ets ) || exit 1

echo
echo '═══ ② 断言（Node 转译） ═══'
out="$(node "$ROOT/test/comic_core_test.js" 2>&1)"
status=0
echo "$out" | grep -Eq '通过.*失败' || { echo "$out"; status=1; }
echo "$out" | grep -Eq '(0 失败|失败 0)' || status=1

echo
if [ "$status" -eq 0 ]; then
  echo '✓ 漫画模块验证通过'
else
  echo '✗ 有失败项，见上'
  echo "$out"
fi
exit "$status"
