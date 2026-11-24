#!/bin/bash
set -euo pipefail
if [[ $# -gt 1 || ( $# -eq 1 && "$1" != "--apple-only" ) ]]; then
  printf 'Usage: %s [--apple-only]\n' "$0" >&2
  exit 2
fi
cd "$(dirname "$0")/.."
export GOCACHE="$PWD/.cache/go-build"
export GOMODCACHE="$PWD/.cache/go-mod"
export CLANG_MODULE_CACHE_PATH="$PWD/.cache/clang"
go -C mac/daemon test -race ./...
go -C mac/daemon vet ./...
swift build --package-path mac/menu-app --disable-sandbox
swift run --package-path ios --disable-sandbox NetworkChecks
swiftc -module-cache-path "$CLANG_MODULE_CACHE_PATH" mac/checks/CiderChecks.swift mac/menu-app/Sources/macRCMenu/CiderNowPlaying.swift mac/menu-app/Sources/macRCMenu/HostKeychain.swift mac/menu-app/Sources/macRCMenu/IPCServer.swift -o .cache/cider-checks
.cache/cider-checks
swiftc -module-cache-path "$CLANG_MODULE_CACHE_PATH" mac/checks/ScrollChecks.swift mac/menu-app/Sources/macRCMenu/ScrollAccumulator.swift -o .cache/scroll-checks
.cache/scroll-checks
swiftc -module-cache-path "$CLANG_MODULE_CACHE_PATH" ios/InputChecks/ScrollMomentumChecks.swift ios/macRC/Views/ScrollMomentum.swift -o .cache/ios-momentum-checks
.cache/ios-momentum-checks
swiftc -frontend -parse ios/macRC/App/*.swift ios/macRC/Network/*.swift ios/macRC/Views/*.swift ios/macRCWidgets/*.swift
ruby -ryaml -e 'YAML.load_file("ios/project.yml"); puts "iOS project YAML parsed"'
python3 -m json.tool docs/protocol.schema.json >/dev/null
python3 -m json.tool docs/openapi.json >/dev/null
# No app is launched. Go integration tests bind temporary loopback listeners
# and route commands to a fake bridge.
if [[ "${1:-}" == "--apple-only" ]]; then exit 0; fi
if [ -z "${JAVA_HOME:-}" ] && [ -d '/Applications/Android Studio.app/Contents/jbr/Contents/Home' ]; then
  export JAVA_HOME='/Applications/Android Studio.app/Contents/jbr/Contents/Home'
fi
if [ -z "${ANDROID_HOME:-}" ] && [ -d "$HOME/Library/Android/sdk" ]; then export ANDROID_HOME="$HOME/Library/Android/sdk"; fi
android/gradlew -p android --no-daemon assembleDebug testDebugUnitTest lintDebug
