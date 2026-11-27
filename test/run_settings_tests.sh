#!/usr/bin/env bash
# 设置页（P4）一键验证：全量类型检查 + Node 转译断言
#
#   ./test/run_settings_tests.sh
#
# 两步都过才算完成：
#   ① .compiler **全量**检查（0 错误）。单文件模式对 @Builder 页面会报假错，检查器已知缺陷，
#      见 docs/UI-layer-verification-limits.md，所以这里不传文件名。
#   ② Node 把 .ets 转成 CommonJS 后跑断言（clamp 边界 / 默认值 / 持久化往返 / 繁简 / 主题映射）。
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

echo '═══ ① 全量类型检查（.compiler） ═══'
( cd "$ROOT/.compiler" && ./run.sh ) || exit 1

echo
echo '═══ ② 断言（Node 转译） ═══'
status=0
printf '%-20s ' 'settings'
out="$(node "$ROOT/test/settings_viewmodel_test.js" 2>&1)"
echo "$out" | grep -Eq '通过.*失败' || { echo "$out"; status=1; }
echo "$out" | grep -Eq '(0 失败|失败 0)' || status=1

echo
if [ "$status" -eq 0 ]; then
  echo '✓ 设置页验证通过'
else
  echo '✗ 有失败项，见上'
fi
exit "$status"
