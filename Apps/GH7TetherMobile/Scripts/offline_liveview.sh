#!/bin/zsh
set -euo pipefail
mobile_root="$(cd "$(dirname "$0")/.." && pwd)"
build_dir="${TMPDIR:-/private/tmp}/gh7-offline-liveview"
mkdir -p "$build_dir/module-cache"
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path "$build_dir/module-cache" \
  "$mobile_root"/GH7TetherMobile/Core/*.swift \
  "$mobile_root/GH7TetherMobile/Platform/AppleLiveViewDecoder.swift" \
  "$mobile_root/Tools/OfflineLiveView.swift" -o "$build_dir/offline-liveview"
exec "$build_dir/offline-liveview" "$@"
