#!/bin/bash
# iOS 模拟器运行脚本：构建 → 安装 → 启动（默认 iPhone 16 Pro）。
# 截图：xcrun simctl io "iPhone 16 Pro" screenshot ~/Desktop/ios.png
set -euo pipefail
cd "$(dirname "$0")/.."
SIM="${1:-iPhone 16 Pro}"

xcodegen generate
XCODE_ARGS=()
[ -n "${TOKENUSAGE_BUNDLE_ID:-}" ] && XCODE_ARGS+=("TOKENUSAGE_BUNDLE_ID=$TOKENUSAGE_BUNDLE_ID")
BUILD_SETTINGS=$(xcodebuild -project TokenUsage.xcodeproj -scheme TokenUsageiOS \
  -destination 'generic/platform=iOS Simulator' \
  "${XCODE_ARGS[@]+"${XCODE_ARGS[@]}"}" -showBuildSettings 2>/dev/null)
APP_DIR=$(echo "$BUILD_SETTINGS" | grep -m1 "BUILT_PRODUCTS_DIR" | sed 's/.*= //')
BUNDLE_ID=$(echo "$BUILD_SETTINGS" | grep -m1 "PRODUCT_BUNDLE_IDENTIFIER" | sed 's/.*= //')

xcrun simctl boot "$SIM" 2>/dev/null || true
xcrun simctl install "$SIM" "$APP_DIR/TokenUsageiOS.app"
xcrun simctl launch "$SIM" "$BUNDLE_ID"
echo "已在 $SIM 启动 TokenUsageiOS（$BUNDLE_ID）"
