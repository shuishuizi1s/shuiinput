#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
if [ "$#" -ne 1 ]; then echo "Usage from project root: Scripts/ShuiNext/verify.sh path/to/ShuiNextV2.mlpackage"; exit 2; fi
scratch="${SHUI_BUILD:-.build}"
swift build -c release --scratch-path "$scratch" --product T9Benchmark
bin="$(swift build -c release --scratch-path "$scratch" --show-bin-path)"
out="Scripts/ShuiNext/work/replay"
mkdir -p "$out"
"$bin/T9Benchmark" --ios-data --summary-only --pool-tsv "$out/t9.tsv"
"$bin/T9Benchmark" --ios-data --pinyin --summary-only --pool-tsv "$out/pinyin.tsv"
swiftc -O -target "$(uname -m)-apple-macosx14.0" -I "$bin/Modules" \
    Packages/ShuiShuiKit/Sources/ShuiShuiKeyboardUI/LanguageModel/SentenceNetwork.swift \
    Scripts/ShuiNext/verify.swift "$bin"/ShuiShuiLogic.build/*.swift.o -o "$out/verify"
"$out/verify" "$1" "$out/t9.tsv" "$out/pinyin.tsv"
