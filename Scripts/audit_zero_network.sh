#!/usr/bin/env bash
# Keep the original command for CI. Only the opt-in client may use URLSession.
set -euo pipefail
cd "$(dirname "$0")/.."
python3 - <<'PY'
from pathlib import Path
import re

roots = [Path("Packages/ShuiShuiLogic/Sources"), Path("Packages/ShuiShuiKit/Sources"),
         Path("ShuiShuiInputApp"), Path("ShuiShuiKeyboard"), Path("Mac")]
client = roots[0] / "ShuiShuiCloudSuggestions/BaiduSuggestionClient.swift"
lexicon_dl = Path("ShuiShuiInputApp/OfflineLexiconPackManager.swift")
clipboard = roots[0] / "ShuiShuiLogic/Clipboard"
local = clipboard / "LocalLink.swift"
cloud = clipboard / "CloudHistory.swift"
network = re.compile(r"NSURLConnection|CFNetwork|WKWebView|Alamofire|https?://")
private = re.compile(r"documentContext|UIPasteboard|UserDefaults|print\(|NSLog\(|Logger\(")
failures = []
for root in roots:
    if not root.is_dir():
        raise SystemExit(f"Missing source directory: {root}")
    for path in root.rglob("*"):
        if path.suffix not in {".swift", ".m", ".mm", ".h", ".c", ".cpp"} or not path.is_file():
            continue
        for n, line in enumerate(path.read_text().splitlines(), 1):
            if (network.search(line) or (path not in {client, lexicon_dl} and "URLSession" in line)
                    or (path != local and re.search(r"import Network\b|NWConnection|NWBrowser|NWListener", line))
                    or (path != cloud and re.search(r"CKContainer|CKDatabase|CKRecordZone", line))
                    or (clipboard in path.parents and re.search(r"print\(|NSLog\(|Logger\(|BaiduSuggestionClient", line))
                    or (path.parent == client.parent and private.search(line))):
                failures.append(f"{path}:{n} {line.strip()}")
source = client.read_text()
if re.findall(r'url\.host\s*=\s*(.+)', source) != ['"olimenew.baidu.com"', '"suggestion.baidu.com"']:
    failures.append("Unexpected cloud host configuration")
if re.findall(r'url\.scheme\s*=\s*(.+)', source) != ['"https"']:
    failures.append("Expected HTTPS only")
dl_source = lexicon_dl.read_text()
if 'components.scheme = "https"' not in dl_source or 'components.host = "github.com"' not in dl_source:
    failures.append("Unexpected lexicon downloader host/scheme configuration")
if failures:
    raise SystemExit("\n".join(failures))
print("PASS: Transport APIs isolated to opt-in clipboard, suggestion, and host-app lexicon downloader clients. HTTPS hosts match the allowlist.")
PY
