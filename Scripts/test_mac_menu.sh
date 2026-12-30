#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
bin=${1:?Supply the native swift build --show-bin-path directory}
temp=$(mktemp -d "${TMPDIR:-/tmp}/ShuiMenu-XXXXXX")
lib="Frameworks/librime.xcframework/macos-arm64_x86_64/librime.a"
grep -v '/ShuiShuiMac.build/' "$bin/ShuiShuiMac.product/Objects.LinkFileList" >"$temp/objects"
swiftc -target "$(uname -m)-apple-macosx14.0" -I "$bin/Modules" -I "$bin/ShuiShuiRimeObjC.build" \
  -Xlinker -filelist -Xlinker "$temp/objects" \
  "$lib" -lc++ -lsqlite3 Mac/Input/Controller.swift Mac/Input/Typography.swift Mac/Input/DeviceLanguageModel.swift Mac/Tests/main.swift \
  -o "$temp/ShuiMenuTests"
ln -s "$PWD/Resources/RimeData" "$temp/RimeData"
ln -s "$bin/ShuiShuiLogic_ShuiShuiLogic.bundle" "$temp/ShuiShuiLogic_ShuiShuiLogic.bundle"
SS_TEST_ROOT="$temp" "$temp/ShuiMenuTests"
SS_TEST_ROOT="$temp" "$temp/ShuiMenuTests" --verify-saved-settings
