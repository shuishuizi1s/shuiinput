#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
bin=${1:?Supply the native swift build --show-bin-path directory}
temp=$(mktemp -d "${TMPDIR:-/tmp}/ShuiMenu-XXXXXX")
grep -v '/ShuiShuiMac.build/' "$bin/ShuiShuiMac.product/Objects.LinkFileList" >"$temp/objects"
swiftc -target "$(uname -m)-apple-macosx14.0" -I "$bin/Modules" \
  -Xlinker -filelist -Xlinker "$temp/objects" \
  -lsqlite3 Mac/Input/Controller.swift Mac/Input/Typography.swift Mac/Input/DeviceLanguageModel.swift Mac/Input/SentenceNetwork.swift Mac/Tests/main.swift \
  -o "$temp/ShuiMenuTests"
ln -s "$bin/ShuiShuiLogic_ShuiShuiLogic.bundle" "$temp/ShuiShuiLogic_ShuiShuiLogic.bundle"
if [[ -f "$PWD/Resources/Mandarin_full.t9" ]]; then
  ln -s "$PWD/Resources/Mandarin_full.t9" "$temp/Mandarin_full.t9"
fi
if [[ -f "$PWD/Resources/RimeData/wanxiang-lts-zh-hans.gram" ]]; then
  ln -s "$PWD/Resources/RimeData/wanxiang-lts-zh-hans.gram" "$temp/wanxiang-lts-zh-hans.gram"
fi
SS_TEST_ROOT="$temp" "$temp/ShuiMenuTests"
SS_TEST_ROOT="$temp" "$temp/ShuiMenuTests" --verify-saved-settings
