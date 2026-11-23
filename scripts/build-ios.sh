#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../ios"
if ! xcrun --sdk iphonesimulator --show-sdk-path >/dev/null 2>&1; then
  echo 'Full Xcode with the iOS Simulator SDK is required. Set DEVELOPER_DIR to Xcode.app/Contents/Developer, then rerun.' >&2
  exit 1
fi
if ! command -v xcodegen >/dev/null; then echo 'Install XcodeGen (brew install xcodegen), then rerun.' >&2; exit 1; fi
xcodegen generate
xcodebuild -project macRC.xcodeproj -scheme macRC -configuration Debug -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' -derivedDataPath build/DerivedData CODE_SIGNING_ALLOWED=NO build
