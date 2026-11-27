#!/usr/bin/env bash
# P6 朗读 UI 层一键验证：全量类型检查 + 逻辑断言 + build() 盲区补检
#
#   ./test/run_readaloud_ui_tests.sh
#
# 四步全过才算完成：
#   ① `.compiler` **全量**检查（0 错误）。必须不带文件名 —— 单文件模式会把 import 到的
#      ui/ 组件当普通 TS 解析，产出大量假语法错误（见 docs/UI-layer-verification-limits.md）。
#   ② Node 转译断言：配置校验 / 语音列表 / JSON 往返 / 错误脱敏 / core 实体映射 /
#      Store 增删改查 / 会话装配端到端（真控制器 + 假播放器）。
#   ③ build() 属性名对表：把页面里 ui/ 组件的传参名与组件声明字段比对。
#      build() 体在 ① 里是被清空的，属性名拼错在真机上只表现为「不生效」，最难查。
#   ④ 括号配平：build() 体不做语法检查，配平错误只能靠这一步兜住。
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ETS="$ROOT/entry/src/main/ets"
status=0

echo '═══ ① 全量类型检查（.compiler） ═══'
( cd "$ROOT/.compiler" && ./run.sh ) || exit 1

echo
echo '═══ ② 逻辑断言（Node 转译） ═══'
out="$(node "$ROOT/test/readaloud_store_test.js" 2>&1)"
echo "$out" | grep -Eq '通过.*失败' || { echo "$out"; status=1; }
echo "$out" | grep -Eq '(0 失败|失败 0)' || status=1

echo
echo '═══ ③ build() 组件属性名对表 ═══'
node "$ROOT/test/build_props_check.js" \
  "$ETS/pages/ReadAloudPage.ets" \
  "$ETS/pages/TtsEnginePage.ets" || status=1

echo
echo '═══ ④ 括号配平（build() 体语法兜底） ═══'
node "$ROOT/test/bracket_sanity_check.js" \
  "$ETS/pages/ReadAloudPage.ets" \
  "$ETS/pages/TtsEnginePage.ets" \
  "$ETS/playback/AvPlayerSink.ets" \
  "$ETS/playback/TtsEngineStore.ets" \
  "$ETS/playback/ReadAloudWiring.ets" || status=1

echo
if [ "$status" -eq 0 ]; then
  echo '✓ 朗读 UI 层验证通过'
else
  echo '✗ 有失败项，见上'
fi
exit "$status"
