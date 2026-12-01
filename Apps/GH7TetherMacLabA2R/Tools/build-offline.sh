#!/bin/zsh
set -euo pipefail
lab_package="$(cd "$(dirname "$0")/.." && pwd)"
repo_root="$(cd "$lab_package/../.." && pwd)"
build_root="${GH7_OFFLINE_BUILD_ROOT:-$(mktemp -d /private/tmp/gh7-a2r-offline.XXXXXX)}"
round3_root="$repo_root/Docs/GH7_TETHER_REAL_RUN_2026-11-26/round3-captured/extracted"
mkdir -p "$build_root"
export CLANG_MODULE_CACHE_PATH="$build_root/clang-modules"
export SWIFT_MODULE_CACHE_PATH="$build_root/swift-modules"

xcodegen generate --spec "$lab_package/project.yml" --project "$lab_package"
xcodebuild -project "$lab_package/GH7TetherMacLab.xcodeproj" -scheme GH7TetherMacLab \
    -configuration Debug -destination 'generic/platform=macOS' -derivedDataPath "$build_root/derived" \
    -disableAutomaticPackageResolution -skipPackageUpdates build
swift build --package-path "$lab_package" --scratch-path "$build_root/mac" --cache-path "$build_root/swift-cache" --disable-sandbox
swift test --package-path "$lab_package" --scratch-path "$build_root/mac" --cache-path "$build_root/swift-cache" --disable-sandbox
swift test --package-path "$lab_package/../GH7TetherMobile" --scratch-path "$build_root/mobile" \
    --cache-path "$build_root/swift-cache" --disable-sandbox

app="$build_root/derived/Build/Products/Debug/GH7TetherMacLab.app"
"$app/Contents/MacOS/GH7TetherMacLab" --offline-app-audit
cli="$build_root/mac/debug/gh7-mac-lab"
evidence_root="$(mktemp -d "$build_root/evidence.XXXXXX")"
for seconds in 60 300; do
    "$cli" --simulate-m3-preview "$lab_package/PreviewPlans/mac-m3-preview${seconds}-v1.json" \
        "$round3_root" "$evidence_root/simulation-$seconds"
done
print "Offline build: $build_root"
print "Simulation evidence: $evidence_root"
