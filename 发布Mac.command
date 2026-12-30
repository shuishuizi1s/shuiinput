#!/bin/bash
cd "$(dirname "$0")" || exit 1
/usr/bin/python3 -B Scripts/release.py mac "$@"
result=$?
if [[ -t 0 ]]; then read -r -p "按回车键关闭窗口…" _; fi
exit "$result"
