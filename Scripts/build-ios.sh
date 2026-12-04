#!/bin/bash
# iOS 构建脚本：XcodeGen 生成工程 + xcodebuild 编译（模拟器目标）。
# xcodeproj 是生成物（已 gitignore），源是 project.yml。
set -euo pipefail
cd "$(dirname "$0")/.."

xcodegen generate
XCODE_ARGS=()
[ -n "${DEVELOPMENT_TEAM:-}" ] && XCODE_ARGS+=("DEVELOPMENT_TEAM=$DEVELOPMENT_TEAM")
[ -n "${TOKENUSAGE_BUNDLE_ID:-}" ] && XCODE_ARGS+=("TOKENUSAGE_BUNDLE_ID=$TOKENUSAGE_BUNDLE_ID")
[ -n "${TOKENUSAGE_APP_GROUP:-}" ] && XCODE_ARGS+=("TOKENUSAGE_APP_GROUP=$TOKENUSAGE_APP_GROUP")

xcodebuild -project TokenUsage.xcodeproj -scheme TokenUsageiOS \
  -destination 'generic/platform=iOS Simulator' \
  "${XCODE_ARGS[@]+"${XCODE_ARGS[@]}"}" build | tail -5
