#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")" && pwd -P)"
executable=GH7FocusTransitionDemo
mkdir -p "$root/.build/module-cache" "$root/dist"
export CLANG_MODULE_CACHE_PATH="$root/.build/module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$root/.build/module-cache"

args=(--build-system native --disable-sandbox --package-path "$root"
      --cache-path "$root/.build/cache" --manifest-cache local -c release)
swift build "${args[@]}" --product "$executable"
binary="$(swift build "${args[@]}" --show-bin-path)/$executable"

# The sandbox entitlement grants access to this directory and its contents.
mkdir -p /private/tmp/GH7TetherMacControl/focus-demo
output="$(mktemp -d "$root/dist/build.XXXXXX")"
app="$output/$executable.app"
mkdir -p "$app/Contents/MacOS"
cp "$root/Info.plist" "$app/Contents/Info.plist"
cp "$binary" "$app/Contents/MacOS/$executable"
codesign --force --sign "${GH7_SIGN_IDENTITY:--}" --options runtime \
    --entitlements "$root/FocusTransitionDemo.entitlements" "$app"
codesign --verify --deep --strict "$app"
printf '%s\n' "$app"
