#!/bin/bash
# Package local builds without altering the user's input sources or the attached phone.
set -euo pipefail
cd "$(dirname "$0")/.."
mac="${1:?传入 build_mac.sh 最后一行的构建目录}"
phone="${2:-}"
stage=$(mktemp -d "${TMPDIR:-/tmp}/ShuiShui-XXXXXX")
dest="$PWD/build"
mkdir -p "$dest" "$stage/ShuiShui"
for name in ShuiShuiMac ShuiShuiClipboard; do
  app="$mac/$name.app"
  codesign --verify --strict --deep "$app"
  ditto "$app" "$stage/ShuiShui/$name.app"
done
clang -Wall -mmacosx-version-min=14.0 -arch arm64 -arch x86_64 -fobjc-arc \
  -framework Foundation -framework Carbon Mac/Config/RegisterInput.m -o "$stage/ShuiShui/RegisterInput"
codesign --force -s "${SS_IDENTITY:--}" "$stage/ShuiShui/RegisterInput"
codesign --verify --strict "$stage/ShuiShui/RegisterInput"
ditto Mac/Install.command "$stage/ShuiShui/安装睡睡.command"
ditto Mac/README.md "$stage/ShuiShui/安装说明.md"
ditto -c -k --norsrc --keepParent "$stage/ShuiShui" "$stage/ShuiShui-Mac.zip"
if [[ -n "$phone" ]]; then
  codesign --verify --strict --deep "$phone"
  mkdir -p "$stage/Payload"
  ditto "$phone" "$stage/Payload/ShuiShuiInputApp.app"
  ditto -c -k --norsrc --keepParent "$stage/Payload" "$stage/ShuiShui-iPhone.ipa"
fi
for archive in "$stage"/*.zip "$stage"/*.ipa; do
  [[ -f "$archive" ]] || continue
  unzip -tq "$archive"
  mv "$archive" "$dest/"
  shasum -a 256 "$dest/$(basename "$archive")"
done
echo "测试包已生成于 $dest"
