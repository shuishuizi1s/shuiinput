"""Create explicit development entitlements only for the matching Mac profile."""
import datetime
import plistlib
import sys
from pathlib import Path

profile = plistlib.load(sys.stdin.buffer)
allowed = profile["Entitlements"]
ent = plistlib.loads(Path(__file__).with_name("Clipboard.entitlements").read_bytes())
team = profile["TeamIdentifier"][0]
app_id = allowed.get("com.apple.application-identifier", "")
if (not app_id.endswith(".com.shuishui.input.clipboard")
        or profile["ExpirationDate"] <= datetime.datetime.utcnow()
        or allowed.get("com.apple.developer.aps-environment") != "development"
        or not set(ent["com.apple.developer.icloud-container-identifiers"]).issubset(
            allowed.get("com.apple.developer.icloud-container-identifiers", []))):
    sys.exit("需要睡睡剪贴板有效的 macOS 开发描述文件，含匹配的 iCloud 容器及推送权限")
ent["com.apple.application-identifier"] = app_id
ent["com.apple.developer.team-identifier"] = team
Path(sys.argv[1]).write_bytes(plistlib.dumps(ent))
