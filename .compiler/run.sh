#!/usr/bin/env bash
# 最小 ArkTS 编译检测 —— 一键入口
#
#   ./run.sh              检查被检测工程全部 .ets
#   ./run.sh --verbose    不截断输出
#   ./run.sh --raw        不过滤 ArkUI struct 语义类误报
#   ./run.sh --refresh    重新拉取鸿蒙 API 声明（SDK 升级后跑）
#   ./run.sh <file.ets>   只查指定文件
set -uo pipefail
cd "$(dirname "$0")"

if [ ! -d node_modules/ohos-typescript ]; then
  echo "[setup] 安装 ArkTS 前端（ohos-typescript，约 38MB）…"
  npm i ohos-typescript --no-audit --no-fund || { echo "安装失败"; exit 2; }
fi

if [ "${1:-}" = "--refresh" ] || [ ! -d types/api ]; then
  echo "[setup] 拉取鸿蒙 API 声明（按实际 import 的模块递归，约 16MB）…"
  node fetch-types.js
  echo
fi

node check.js "$@"
