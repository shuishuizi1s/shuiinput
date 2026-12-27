#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
ime="$HOME/Library/Input Methods/ShuiShuiMac.app"
companion="$HOME/Applications/ShuiShuiClipboard.app"
codesign --verify --strict ./RegisterInput
for bundle in ShuiShuiMac.app ShuiShuiClipboard.app; do
  codesign --verify --strict --deep "$bundle"
done
# Re-running the same installer can repair a missing source without overwriting any app.
for target in "$ime" "$companion"; do
  if [[ -e "$target" || -L "$target" ]]; then
    if [[ -L "$target" ]] || ! diff -qr "$(basename "$target")" "$target" >/dev/null; then
      echo "已存在另一版本 ${target}。本次未覆盖，请先退出并移走旧版。"
      exit 1
    fi
    codesign --verify --strict --deep "$target"
  fi
done
mkdir -p "$HOME/Library/Input Methods" "$HOME/Applications"
if [[ ! -d "$ime" ]]; then ditto ShuiShuiMac.app "$ime"; fi
if [[ ! -d "$companion" ]]; then ditto ShuiShuiClipboard.app "$companion"; fi

echo "正在启用睡睡输入法。如 macOS 询问是否添加，请在确认后选择添加。"
# macOS can publish the enabled list only after a system confirmation.
# Check from fresh processes to avoid cached TIS state.
if ! ./RegisterInput; then
  for attempt in {1..30}; do
    sleep 1
    if ./RegisterInput --check >/dev/null 2>&1; then break; fi
  done
  if ! ./RegisterInput --check; then
    echo "应用已复制，尚未确认启用。请到系统设置 → 键盘 → 文字输入 → 编辑 → ＋ 中添加睡睡输入法，或再次运行此脚本。"
    exit 1
  fi
fi
echo "可从输入法菜单打开睡睡剪贴板，进入同步设置生成配对码。"
if [[ "${SS_SKIP_LAUNCH:-0}" != 1 ]]; then open "$companion"; fi
