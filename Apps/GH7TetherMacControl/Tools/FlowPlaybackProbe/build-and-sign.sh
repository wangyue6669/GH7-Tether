#!/bin/bash
set -euo pipefail
repo_tool="$(cd "$(dirname "$0")" && pwd -P)"
if [[ $# -gt 1 ]]; then
  printf '%s\n' '用法：build-and-sign.sh [构建输出目录]' >&2
  exit 2
fi
build_root="${1:-$(mktemp -d /private/tmp/gh7-flow-playback-build.XXXXXX)}"
build_parent="$(cd "$(dirname "$build_root")" && pwd -P)"
case "$build_parent/" in
  /private/tmp/) ;;
  /private/tmp/*/) ;;
  *) printf '%s\n' '构建输出必须在 /private/tmp/ 下。' >&2; exit 2 ;;
esac
build_leaf="$(basename "$build_root")"
if [[ "$build_leaf" == "." || "$build_leaf" == ".." || -L "$build_parent/$build_leaf" ]]; then
  printf '%s\n' '构建目录名无效。' >&2
  exit 2
fi
build_root="$build_parent/$build_leaf"
mkdir -p "$build_root"
app="$build_root/GH7FlowPlaybackProbe.app"
if [[ -e "$app" ]]; then
  printf '%s\n' "输出已存在，请指定新的目录：$app" >&2
  exit 2
fi
swift build --build-system native --disable-sandbox --package-path "$repo_tool" \
  --scratch-path "$build_root/swift-build" -c release --product GH7FlowPlaybackProbe
built="$(swift build --build-system native --disable-sandbox --package-path "$repo_tool" \
  --scratch-path "$build_root/swift-build" -c release --show-bin-path)/GH7FlowPlaybackProbe"
mkdir -p "$app/Contents/MacOS" /private/tmp/GH7TetherMacControl/flow-playback-probe
cp "$repo_tool/Info.plist" "$app/Contents/Info.plist"
cp "$built" "$app/Contents/MacOS/GH7FlowPlaybackProbe"
codesign --force --sign 2DE75E0C366EB7C45E72404C9882BB03E111A5B0 --timestamp=none --options runtime --entitlements "$repo_tool/FlowPlaybackProbe.entitlements" "$app"
codesign --verify --deep --strict "$app"
printf '%s\n' "$app/Contents/MacOS/GH7FlowPlaybackProbe"
