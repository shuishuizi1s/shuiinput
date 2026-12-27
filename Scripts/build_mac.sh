#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export RIME_DYLIB="${RIME_DYLIB:-/Library/Input Methods/Squirrel.app/Contents/Frameworks/librime.1.dylib}"
test -f "$RIME_DYLIB" || { echo '请通过 RIME_DYLIB 指定 macOS 版 librime.1.dylib'; exit 1; }
cache="${SS_BUILD_DIR:-/tmp/ss27-mac}"
config="${CONFIGURATION:-release}"
args=(--scratch-path "$cache" -j 4 -c "$config")
swift build "${args[@]}"
if [[ "${SS_UNIVERSAL:-0}" == 1 ]]; then
  case "$(uname -m)" in
    arm64) other=x86_64 ;;
    *) other=arm64 ;;
  esac
  swift build "${args[@]}" --triple "$other-apple-macosx"
  second=$(swift build "${args[@]}" --triple "$other-apple-macosx" --show-bin-path)
fi
bin=$(swift build "${args[@]}" --show-bin-path)
out=$(mktemp -d "$cache/package-XXXXXX")
icons="$out/AppIcon.iconset"
mkdir -p "$icons"
for size in 16 32 128 256 512; do
  for scale in 1 2; do
    suffix=""
    if [[ "$scale" == 2 ]]; then suffix="@2x"; fi
    sips -Z "$((size * scale))" ShuiShuiInputApp/Assets.xcassets/AppIcon.appiconset/AppIcon.png --out "$icons/icon_${size}x${size}${suffix}.png" >/dev/null
  done
done
iconutil -c icns "$icons" -o "$out/AppIcon.icns"
for exe in ShuiShuiMac ShuiShuiClipboard; do
  dir="$out/$exe.app/Contents"
  mkdir -p "$dir/MacOS" "$dir/Resources"
  if [[ -n "${second:-}" ]]; then
    lipo -create "$bin/$exe" "$second/$exe" -output "$dir/MacOS/$exe"
  else
    cp "$bin/$exe" "$dir/MacOS/"
  fi
  cp "$out/AppIcon.icns" "$dir/Resources/"
  cp -R "$bin/ShuiShuiLogic_ShuiShuiLogic.bundle" "$dir/Resources/"
  cp -R Licenses "$dir/Resources/"
  cp THIRD_PARTY_LICENSES.md LICENSE "$dir/Resources/"
done
python3 Mac/Config/metadata.py "$out"
ime="$out/ShuiShuiMac.app/Contents"
mkdir -p "$ime/Frameworks"
cp "$RIME_DYLIB" "$ime/Frameworks/librime.1.dylib"
cp -R Resources/RimeData "$ime/Resources/"
xcrun coremlcompiler compile Packages/ShuiShuiKit/Sources/ShuiShuiKeyboardUI/LanguageModel/ShuiNext.mlmodel "$ime/Resources/"
swift Mac/Config/MakeIcon.swift "$ime/Resources/Shui.pdf"
identity="${SS_IDENTITY:--}"
codesign --force -s "$identity" "$ime/Frameworks/librime.1.dylib"
codesign --force -s "$identity" "$out/ShuiShuiMac.app"
extra=(--timestamp=none)
if [[ -n "${SS_MAC_PROFILE:-}" ]]; then
  cp "$SS_MAC_PROFILE" "$out/ShuiShuiClipboard.app/Contents/embedded.provisionprofile"
  plutil -insert SSCloudContainer -string iCloud.com.shuishui.input "$out/ShuiShuiClipboard.app/Contents/Info.plist"
  [[ "$identity" != "-" ]] || { echo "请指定 SS_IDENTITY 开发签名"; exit 1; }
  security cms -D -i "$SS_MAC_PROFILE" | python3 Mac/Config/cloud_profile.py "$out/Cloud.entitlements"
  extra=(--entitlements "$out/Cloud.entitlements")
fi
codesign --force -s "$identity" "${extra[@]}" "$out/ShuiShuiClipboard.app"
for bundle in "$out"/*.app; do codesign --verify --strict --deep "$bundle"; done
SS_TEST_ROOT=$(mktemp -d "$cache/fixtures-XXXXXX") "$ime/MacOS/ShuiShuiMac" --test-engine
if [[ "${SS_TEST_MENU:-0}" == 1 ]]; then Scripts/test_mac_menu.sh "$bin"; fi
echo "$out"
