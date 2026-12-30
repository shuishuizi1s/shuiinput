"""Build one platform in isolation, then optionally publish the verified package."""
import argparse
import hashlib
import http.client
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]
REPO = "shuishuizi1s/shuiinput"
URL = "https://github.com/" + REPO
VERSIONS = {
    "mac": ["Mac/Config/Version.plist"],
    "ios": ["ShuiShuiInputApp/Info.plist", "ShuiShuiKeyboard/Info.plist"],
}
MAC_APPS = ["ShuiShuiMac", "ShuiShuiClipboard"]
PROPERTIES = ["CFBundleShortVersionString", "CFBundleVersion"]
NOTICE = {
    "mac": "包含输入法和剪贴板，支持 Intel 与 Apple 芯片。此包未经 Apple 公证。",
    "ios": "包含主应用和键盘扩展。此 IPA 未签名，安装前需自行签名并配置 App Group。",
}


def check(ok, message):
    if not ok:
        raise ValueError(message)


def git(*args, **kwargs):
    return subprocess.check_output(["git", *args], cwd=ROOT, text=True, **kwargs).rstrip("\n")


def version_tuple(version):
    check(re.fullmatch(r"(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)", version),
          "版本号请用三段数字，例如 1.0.8。")
    return tuple(map(int, version.split(".")))


def read_version(data):
    info = plistlib.loads(data)
    return tuple(info[key] for key in PROPERTIES)


def set_version(path, expected):
    # Preserve the existing layout and all signing-related settings.
    text = path.read_text()
    for key, value in zip(PROPERTIES, expected):
        text = re.sub(r"(<key>" + key + r"</key>\s*<string>)[^<]+", r"\g<1>" + value, text)
    check(read_version(text.encode()) == expected, f"无法更新 {path.name} 的版本。")
    path.write_text(text)


def verify_archive(path, platform, expected):
    with zipfile.ZipFile(path) as archive:
        check(archive.testzip() is None, "压缩包校验失败。")
        if platform == "mac":
            names = [f"ShuiShui/{app}.app/Contents/Info.plist" for app in MAC_APPS]
            # ditto writes UTF-8 bytes but may omit the ZIP UTF-8 flag.
            entries = {i.filename if i.flag_bits & 0x800 else
                       i.filename.encode("cp437").decode("utf-8"): i for i in archive.infolist()}
            for name in ["RegisterInput", "安装睡睡.command"]:
                item = entries["ShuiShui/" + name]
                check(item.external_attr >> 16 & 0o111, f"{name} 缺少执行权限。")
        else:
            app = "Payload/ShuiShuiInputApp.app/"
            names = [app + "Info.plist", app + "PlugIns/ShuiShuiKeyboard.appex/Info.plist"]
            check(not any(n.endswith("embedded.mobileprovision") for n in archive.namelist()),
                  "IPA 含有开发描述文件，已停止发布。")
        for name in names:
            actual = read_version(archive.read(name))
            check(actual == expected, f"{name} 内部版本 {actual} 与目标 {expected} 不符。")


def build(src, platform, expected):
    version, number = expected
    print(f"正在编译 {platform} {version}（构建 {number}）…", flush=True)
    if platform == "mac":
        env = dict(os.environ, SS_UNIVERSAL="1", CONFIGURATION="release",
                   SS_BUILD_DIR=str(src.parent / "swift-build"))
        result = subprocess.run(["Scripts/build_mac.sh"], cwd=src,
                                env=env, stdout=subprocess.PIPE, text=True)
        if result.returncode:
            print(result.stdout)
            result.check_returncode()
        folder = Path(result.stdout.splitlines()[-1])
        for app in MAC_APPS:
            exe = folder / (app + ".app") / "Contents/MacOS" / app
            subprocess.run(["lipo", str(exe), "-verify_arch", "arm64", "x86_64"], check=True)
        subprocess.run(["Scripts/package_for_testing.sh", str(folder)], cwd=src,
                       env=dict(env, TMPDIR=str(src.parent)), check=True)
        package = src / "build/ShuiShui-Mac.zip"
    else:
        derived = src.parent / "DerivedData"
        subprocess.run(["xcodebuild", "-quiet", "-project", "ShuiShuiInput.xcodeproj",
                        "-scheme", "ShuiShuiInputApp", "-configuration", "Release",
                        "-destination", "generic/platform=iOS", "-derivedDataPath", str(derived),
                        "CODE_SIGNING_ALLOWED=NO", "build"], cwd=src, check=True)
        app = derived / "Build/Products/Release-iphoneos/ShuiShuiInputApp.app"
        payload = src.parent / "Payload"
        payload.mkdir()
        subprocess.run(["ditto", str(app), str(payload / app.name)], check=True)
        package = src.parent / "ShuiShui-iOS.ipa"
        subprocess.run(["ditto", "-c", "-k", "--norsrc", "--keepParent",
                        str(payload), str(package)], check=True)
    verify_archive(package, platform, expected)
    dest = ROOT / "build" / "releases" / f"{platform}-v{version}"
    dest.mkdir(parents=True, exist_ok=True)
    output = dest / f"{package.stem}-{version}{package.suffix}"
    if output.exists():
        dest = Path(tempfile.mkdtemp(prefix="rebuild-", dir=dest))
        output = dest / output.name
    shutil.copyfile(package, output)
    print(f"安装包与两个组件的版本均已核对。\n{output}")
    return output


def changes(platform, publish):
    ignored = ("Mac/", "Package.swift") if platform == "ios" else (
        "ShuiShuiKeyboard/", "ShuiShuiInput.xcodeproj/", "ShuiShuiInputApp/", "Frameworks/",
        "Packages/ShuiShuiKit/Sources/ShuiShuiKeyboardUI/")
    shared = ("ShuiShuiInputApp/Assets.xcassets/AppIcon.appiconset/AppIcon.png",
              "Packages/ShuiShuiKit/Sources/ShuiShuiKeyboardUI/LanguageModel/")
    # Both launchers need the common release tooling on the first checkout.
    bootstrap = not git("ls-tree", "HEAD", "Mac/Config/Version.plist")
    paths = []
    status = git("status", "--porcelain", "-z", "--no-renames", "-uall")
    for row in status.split("\0"):
        if not row:
            continue
        state, name = row[:2], row[3:]
        path = ROOT / name
        # Some external volumes report a zero-byte symlink even when its target matches Git.
        if state == " M" and path.is_symlink() and git("show", "HEAD:" + name) == os.readlink(path):
            continue
        setup = bootstrap and name in ("Mac/Config/metadata.py", "Mac/Config/Version.plist")
        if publish and name.startswith(ignored) and not name.startswith(shared) and not setup:
            print("跳过另一端的改动", name)
            continue
        check(state == "??" or state[0] == " " or not publish,
              f"{name} 有已暂存的更改或冲突，先处理后再发布。")
        if state == "??" and publish and name not in (
                "发布Mac.command", "发布iOS.command", "Scripts/release.py", "Mac/Config/Version.plist"):
            check(input(f"发现新文件 {name}，确认加入发布提交？[y/N] ").lower() == "y",
                  "已取消，请先处理新文件。")
        paths.append(name)
    return paths


def snapshot(src, head, paths):
    # Restore tracked inputs, then overlay only the selected changes.
    archive = src.parent / "source.tar"
    git("archive", "--format=tar", "-o", str(archive), head)
    subprocess.run(["tar", "-xf", str(archive), "-C", str(src)], check=True)
    for name in paths:
        source, dest = ROOT / name, src / name
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.unlink(missing_ok=True)
        if source.is_symlink():
            dest.symlink_to(os.readlink(source))
        elif source.is_file():
            shutil.copy(source, dest)


def fingerprint(path):
    if path.is_symlink():
        return ("link", os.readlink(path))
    if path.is_file():
        return (bool(path.stat().st_mode & 0o111), hashlib.sha256(path.read_bytes()).hexdigest())
    return None


def preflight(tag, head):
    check(git("branch", "--show-current") == "main", "请切换到 main 分支再发布。")
    for args in [[], ["--push"]]:
        check(git("remote", "get-url", *args, "origin") in (URL, URL + ".git"),
              f"请检查 origin，目标应为 {URL}。")
    refs = git("ls-remote", "origin", "refs/heads/main", "refs/tags/" + tag)
    check("refs/tags/" + tag not in refs and not git("tag", "--list", tag),
          f"{tag} 已存在，请使用新版本号。已有发布不会被覆盖。")
    check(refs == head + "\trefs/heads/main", "本地与远端 main 不一致，请先同步再发布。")
    check(not git("diff", "--cached", "--name-only"), "暂存区有改动，请先处理再发布。")


def github_token():
    token = os.getenv("GH_TOKEN") or os.getenv("GITHUB_TOKEN")
    if not token:
        result = subprocess.run(["git", "credential", "fill"], text=True, capture_output=True,
                                env=dict(os.environ, GIT_TERMINAL_PROMPT="0"),
                                input=f"protocol=https\nhost=github.com\npath={REPO}.git\n\n")
        token = next((line[9:] for line in result.stdout.splitlines()
                      if line.startswith("password=")), None)
    check(token, "未找到 GitHub 凭据。请配置 Git 的 HTTPS 登录或 GH_TOKEN，再重试。")
    return token


def request(token, method, endpoint, data=None):
    upload = isinstance(data, bytes)
    host = "uploads.github.com" if upload else "api.github.com"
    headers = {"Authorization": "Bearer " + token, "User-Agent": "ShuiShui-Release",
               "Accept": "application/vnd.github+json"}
    if data is not None:
        headers["Content-Type"] = "application/octet-stream" if upload else "application/json"
        if not upload:
            data = json.dumps(data).encode()
    conn = http.client.HTTPSConnection(host, timeout=180)
    try:
        conn.request(method, "/repos/" + REPO + endpoint, body=data, headers=headers)
        response = conn.getresponse()
        raw = response.read()
        check(200 <= response.status < 300,
              f"GitHub 返回 HTTP {response.status}，请检查仓库写入权限、网络和同名草稿。")
        return json.loads(raw)
    finally:
        conn.close()


def publish_package(token, tag, title, notes, commit, asset, digest):
    data = asset.read_bytes()
    check(hashlib.sha256(data).hexdigest() == digest, "安装包在确认后发生变化，已停止。")
    draft = request(token, "POST", "/releases", {
        "tag_name": tag, "target_commitish": commit, "name": title, "body": notes, "draft": True})
    endpoint = f"/releases/{draft['id']}"
    print("已创建草稿。若上传中断，请在这里检查草稿和附件：", draft["html_url"])
    uploaded = request(token, "POST", endpoint + "/assets?name=" + asset.name, data)
    check(uploaded["state"] == "uploaded" and uploaded["size"] == len(data)
          and uploaded["name"] == asset.name and uploaded["digest"] == "sha256:" + digest,
          "上传校验失败，已保留草稿。")
    check(not git("ls-remote", "origin", "refs/tags/" + tag), "标签已被占用，已保留草稿。")
    release = request(token, "PATCH", endpoint, {"draft": False})
    check(not release["draft"] and release["tag_name"] == tag, "请检查 GitHub 发布状态。")
    print("发布成功", release["html_url"])


def main(platform):
    os.chdir(ROOT)
    label = "macOS" if platform == "mac" else "iOS"
    files = VERSIONS[platform]
    current, number = read_version(Path(files[0]).read_bytes())
    major, minor, patch = version_tuple(current)
    print(f"\n睡睡输入法 · {label}　当前版本 {current}（构建 {number}）")
    print(NOTICE[platform])
    mode = input("\n1  只打包到本机（默认）\n2  打包并发布到 GitHub\n0  退出\n请选择 [1]：").strip() or "1"
    if mode == "0":
        return
    check(mode in ("1", "2"), "请选择 1、2 或 0。")
    publish = mode == "2"
    default = f"{major}.{minor}.{patch + 1}" if publish else current
    version = input(f"版本号，回车使用 {default}：").strip() or default
    check(version_tuple(version) >= version_tuple(current), "请输入当前或更高版本号。")
    expected = (version, str(int(number) + int(version != current)))
    tag = f"{platform}-v{version}"
    title = f"睡睡输入法 {label} v{version}"
    head = git("rev-parse", "HEAD")
    if publish:
        print(f"将检查 {URL}，不会覆盖已有标签。")
        preflight(tag, head)
        notes = input("本次更新说明：").strip()
        check(notes, "发布需要填写更新说明。")
    paths = changes(platform, publish)
    selected = sorted(set(paths + files))
    before = {name: fingerprint(ROOT / name) for name in selected}
    with tempfile.TemporaryDirectory(prefix="ShuiShui-release-") as work:
        src = Path(work) / "source"
        src.mkdir()
        snapshot(src, head, paths)
        for name in files:
            set_version(src / name, expected)
        changeset = sorted(set(paths + [name for name in files
                                        if before[name] != fingerprint(src / name)]))
        asset = build(src, platform, expected)
        if not publish:
            print("仅本地打包，未改动源码或 GitHub。")
            if sys.stdin.isatty():
                subprocess.run(["open", "-R", str(asset)])
            return
        digest = fingerprint(asset)[1]
        notes += f"\n\n{NOTICE[platform]}\n\nSHA-256 `{digest}`"
        print("本次涉及的文件（含公共代码和版本文件）：")
        print("\n".join(changeset) or "无改动，直接使用当前提交。")
        print(f"\n{REPO} · main（基于 {head[:10]}）\n{title} · {tag}\n{asset.name}\n{notes}")
        print("将使用 GitHub 登录凭据，提交上列改动、推送 main 并公开发布此附件。")
        if input("输入发布标签确认（其他输入只保留本地包）：").strip() != tag:
            print("已取消发布。")
            return
        preflight(tag, head)
        check(git("rev-parse", "HEAD") == head
              and all(fingerprint(ROOT / name) == old for name, old in before.items()),
              "构建过程中源码或暂存区发生变化，请重新打包。")
        token = github_token()
        check(request(token, "GET", "")["permissions"]["push"], "GitHub 账号没有写入权限。")
        if changeset:
            for name in files:
                if name in changeset:
                    shutil.copyfile(src / name, ROOT / name)
            git("add", "-A", "--", *changeset)
            git("commit", "--only", "-m", title, "--", *changeset)
        commit = git("rev-parse", "HEAD")
        print("发布提交", commit)
        if commit != head:
            git("push", "origin", commit + ":refs/heads/main")
        publish_package(token, tag, title, notes, commit, asset, digest)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("platform", choices=VERSIONS)
    try:
        main(parser.parse_args().platform)
    except (KeyboardInterrupt, EOFError):
        sys.exit("\n已中止。")
    except (ValueError, OSError, KeyError, subprocess.CalledProcessError, http.client.HTTPException,
            zipfile.BadZipFile, plistlib.InvalidFileException) as error:
        sys.exit(f"\n操作未完成。{error}\n若已推送，请先检查 GitHub 上的提交和发布草稿，再决定是否重试。")
