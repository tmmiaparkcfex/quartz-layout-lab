"""Export only named PNG attachments from the real XCUIScreen run."""
import hashlib
import json
import shutil
import struct
from pathlib import Path

root = Path("Attachments")
out = Path("Screenshots")
out.mkdir(exist_ok=True)
expected = ["00-Launch", "01-Home", "02-Detail", "03-Library", "04-Search", "05-Profile", "06-Player", "07-Orbit", "08-Comments",
            "09-Dashboard", "10-BindCard", "11-HomeScrolled", "12-ProfileDrives", "13-Settings", "14-LiveTV", "15-QRBox"]
attachments = [a for test in json.loads((root / "manifest.json").read_bytes()) for a in test["attachments"]]
seen = set()
for name in expected:
    matches = [a for a in attachments if "Prism-" + name in a["suggestedHumanReadableName"]]
    if len(matches) != 1:
        raise SystemExit(f"{name}: missing or ambiguous attachment")
    src = root / matches[0]["exportedFileName"]
    content = src.read_bytes()
    width, height = struct.unpack(">II", content[16:24])
    digest = hashlib.sha256(content).hexdigest()
    if (not content.startswith(b"\x89PNG\r\n\x1a\n") or len(content) < 50000 or digest in seen
            or min(width, height) < 640 or (width > height) != (name in {"06-Player", "08-Comments", "09-Dashboard"})):
        raise SystemExit(f"{name}: invalid, duplicate or wrong orientation")
    seen.add(digest)
    print(name, width, height, digest)
    shutil.copyfile(src, out / (name + ".png"))

cold = [a for a in attachments if "Cold-offline-bundled" in a["suggestedHumanReadableName"]]
if len(cold) != 1:
    raise SystemExit("missing or ambiguous offline cold-install proof")
shutil.copyfile(root / cold[0]["exportedFileName"], "Cold-offline-bundled.png")
