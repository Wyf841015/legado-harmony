#!/usr/bin/env bash
# AI 层（entry/src/main/ets/ai/）一键验证：类型检查 + Node 转译断言
#
#   ./test/run_ai_tests.sh
#
# 两步都过才算完成：
#   ① .compiler 真类型检查（0 错误）
#   ② Node 把 .ets 转成 CommonJS 后跑断言（4 个套件）
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

echo '═══ ① 类型检查（.compiler） ═══'
( cd "$ROOT/.compiler" && ./run.sh ../entry/src/main/ets/ai/PromptBuilder.ets \
    ../entry/src/main/ets/ai/AiProvider.ets \
    ../entry/src/main/ets/ai/ChatSession.ets \
    ../entry/src/main/ets/ai/AiTaskRunner.ets ) || exit 1

echo
echo '═══ ② 断言（Node 转译） ═══'
status=0
for suite in prompt_builder ai_provider chat_session ai_task_runner; do
  printf '%-16s ' "$suite"
  out="$(node "$ROOT/test/${suite}_test.js" 2>&1)"
  echo "$out" | grep -Eq '通过.*失败' || { echo "$out"; status=1; }
  echo "$out" | grep -Eq '(0 失败|失败 0)' || status=1
done

echo
if [ "$status" -eq 0 ]; then
  echo '✓ AI 层验证通过'
else
  echo '✗ 有失败项，见上'
fi
exit "$status"
