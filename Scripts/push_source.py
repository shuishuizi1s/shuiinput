"""Commit and push local source changes to GitHub without creating a tag or Release."""
import argparse
from datetime import datetime
import os
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
REPO = "shuishuizi1s/shuiinput"
URL = "https://github.com/" + REPO
GITHUB_MAX_FILE_BYTES = 100 * 1024 * 1024


def check(ok, message):
    if not ok:
        raise ValueError(message)


def run_git(*args, capture=True):
    cmd = ["git", *args]
    if capture:
        return subprocess.check_output(cmd, cwd=ROOT, text=True).rstrip("\n")
    subprocess.run(cmd, cwd=ROOT, check=True)
    return ""


def parse_status():
    raw = run_git("status", "--porcelain", "-z", "-uall")
    items = []
    entries = raw.split("\0")
    i = 0
    while i < len(entries):
        row = entries[i]
        i += 1
        if not row:
            continue
        state = row[:2]
        path = row[3:]
        if state[0] in ("R", "C") and i < len(entries):
            i += 1
        items.append((state, path))
    return items


def find_oversized_files(items):
    oversized = []
    for state, rel in items:
        if "D" in state:
            continue
        full = ROOT / rel
        if full.is_file() and not full.is_symlink():
            size = full.stat().st_size
            if size >= GITHUB_MAX_FILE_BYTES:
                oversized.append((rel, size))
    return oversized


def check_remote_sync(branch):
    print(f"正在检查远端 origin/{branch} 状态…", flush=True)
    run_git("fetch", "origin", branch, capture=False)
    remote_ref = f"refs/remotes/origin/{branch}"
    check_ref = subprocess.run(
        ["git", "show-ref", "--verify", "--quiet", remote_ref],
        cwd=ROOT,
    )
    if check_ref.returncode != 0:
        return 0, 0
    counts = run_git("rev-list", "--left-right", "--count", f"HEAD...origin/{branch}")
    ahead, behind = map(int, counts.split())
    return ahead, behind


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("-m", "--message", help="提交说明（不填则在交互模式下输入或使用默认说明）")
    parser.add_argument("-y", "--yes", action="store_true", help="跳过最终确认直接提交并推送")
    parser.add_argument("--dry-run", action="store_true", help="仅检查状态与待推送改动，不执行提交或推送")
    args = parser.parse_args()

    os.chdir(ROOT)
    branch = run_git("branch", "--show-current")
    check(branch, "当前处于游离 HEAD 状态，请先切换到有效分支（例如 main）。")

    remote_url = run_git("remote", "get-url", "origin")
    check(
        remote_url in (URL, URL + ".git", f"git@github.com:{REPO}.git"),
        f"请检查 origin 远端地址，当前为 {remote_url}，预期为 {URL}。",
    )

    print(f"\n睡睡输入法 · 一键推送源码（不打 tag，不发 Release）")
    print(f"仓库：{REPO}  分支：{branch}")

    ahead, behind = check_remote_sync(branch)
    check(
        behind == 0,
        f"远端 origin/{branch} 领先本地 {behind} 个提交。请先执行 git pull --rebase origin {branch} 同步后再推送。",
    )

    items = parse_status()
    oversized = find_oversized_files(items)
    if oversized:
        details = "\n".join(f"  - {rel} ({size / (1024 * 1024):.1f} MB)" for rel, size in oversized)
        raise ValueError(f"检测到超过 GitHub 100 MB 单文件限制的文件，已中止：\n{details}")

    if not items and ahead == 0:
        print("\n本地工作区干净且与远端一致，无需推送。")
        return

    if items:
        print(f"\n待提交改动（共 {len(items)} 项）：")
        preview_limit = 50
        for state, rel in items[:preview_limit]:
            print(f"  {state} {rel}")
        if len(items) > preview_limit:
            print(f"  … 其余 {len(items) - preview_limit} 项已省略")

    if ahead > 0:
        print(f"\n本地已有 {ahead} 个未推送提交：")
        log = run_git("log", f"origin/{branch}..HEAD", "--oneline")
        for line in log.splitlines():
            print(f"  {line}")

    if args.dry_run:
        print("\n[dry-run] 检查完成，未执行提交或推送。")
        return

    commit_message = args.message
    if items and not commit_message:
        default_msg = f"chore: sync local source {datetime.now().strftime('%Y-%m-%d %H:%M')}"
        if sys.stdin.isatty():
            entered = input(f"\n提交说明（回车使用 \"{default_msg}\"）：").strip()
            commit_message = entered or default_msg
        else:
            commit_message = default_msg

    action_desc = "提交上述改动并推送" if items else "推送上述未推送提交"
    print(f"\n即将执行：{action_desc} -> origin/{branch}（仅更新源码，不发 Release）")
    if items:
        print(f"提交说明：{commit_message}")

    if not args.yes and sys.stdin.isatty():
        confirm = input("确认继续？[Y/n]：").strip().lower()
        if confirm not in ("", "y", "yes"):
            print("已取消推送。")
            return

    if items:
        run_git("add", "-A", capture=False)
        # Re-check staged changes in case all entries were ignored/unchanged.
        if run_git("diff", "--cached", "--name-only"):
            run_git("commit", "-m", commit_message, capture=False)
        elif ahead == 0:
            print("\n暂存后无实际内容改动，无需推送。")
            return

    run_git("push", "origin", f"HEAD:refs/heads/{branch}", capture=False)
    head = run_git("rev-parse", "HEAD")
    print(f"\n源码推送成功：{head[:10]}")
    print(f"查看提交：{URL}/commit/{head}")


if __name__ == "__main__":
    try:
        main()
    except (KeyboardInterrupt, EOFError):
        sys.exit("\n已中止。")
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        sys.exit(f"\n推送未完成：{error}")
