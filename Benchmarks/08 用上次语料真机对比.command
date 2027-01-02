#!/bin/zsh
cd -- "${0:A:h}" || exit 1
export IME_SHOW_RESULT=1
python3 -u benchmark.py --replay latest --compare "$@"
result=$?
if [[ -t 0 ]]; then
    read -r "?按回车键关闭…"
fi
exit "$result"
