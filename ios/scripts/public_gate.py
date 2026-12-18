"""Fail closed before building or uploading. Never log a matched value."""
import plistlib
import re
import struct
import sys
import zipfile
from pathlib import Path

IDENTITY = re.compile(rb'(?i)gh[pousr]_[a-z0-9]{25,}|github_pat_[a-z0-9_]{25,}|-----BEGIN [\w ]*PRIVATE KEY|eyJ[\w-]{10,}\.[\w-]{10,}\.[\w-]{8,}|(?:api[_-]?key|access[_-]?token|refresh[_-]?token|password|client[_-]?secret)[ "\x27:=]+[a-z0-9/+=_-]{16,}')
HEX = re.compile(rb'(?<![0-9a-fA-F])[0-9a-fA-F]{32}(?![0-9a-fA-F])')


def require(ok):
    if not ok:
        raise ValueError("public artifact policy violation")


def check_text(data):
    require(not IDENTITY.search(data) and not HEX.search(data))
    require(not re.search(rb"(?i)PrismMovieKey|PRISM_BUILD_KEY|TMDB_API_KEY", data))


def check_workflow(workflow):
    require(not re.search(rb"(?i)\bsecrets\b|TMDB_API_KEY|PRISM_BUILD_KEY|PrismMovieKey", workflow))
    require(b"persist-credentials: false" in workflow)
    require(b"scripts/public_gate.py source" in workflow)
    for artifact in (b"screenshots", b"cold-proof", b"unsigned"):
        gate = b"archive" if artifact == b"unsigned" else b"images"
        before, marker, _ = workflow.partition(b"name: Prism4K-" + artifact)
        require(marker and b"scripts/public_gate.py " + gate in before)


def config(data):
    info = plistlib.loads(data)
    require("PrismMovieKey" not in info and info.get("Pan115ClientID") in (None, "", "$(PAN115_CLIENT_ID)"))
    check_text(data)
    # Binary plists can store non-ASCII keys and strings in UTF-16.
    check_text(plistlib.dumps(info))


def source():
    config(Path("Info.plist").read_bytes())
    workflow = Path("../.github/workflows/ios-build.yml").read_bytes()
    check_workflow(workflow)
    check_text(Path("project.yml").read_bytes())
    for folder in ("Prism4K", "PrismCloudDriveKit", "Prism4KTests", "Prism4KUITests"):
        for path in Path(folder).rglob("*.swift"):
            require(not path.is_symlink())
            data = path.read_bytes()
            check_text(data)


def image(data):
    require(data.startswith(b"\x89PNG\r\n\x1a\n"))
    pos = 8
    while pos + 12 <= len(data):
        size, kind = struct.unpack_from(">I4s", data, pos)
        require(pos + 12 + size <= len(data))
        if kind in (b"iTXt", b"tEXt", b"zTXt", b"eXIf"):
            part = data[pos+8:pos+8+size]
            check_text(part)
            require(b"://" not in part and kind != b"zTXt")
        pos += size + 12
        if kind == b"IEND":
            require(pos == len(data))
            return
    require(False)


def gate(stage):
    if stage == "source":
        source()
    elif stage == "images":
        files = list(Path("Screenshots").glob("*.png"))
        require(len(files) == 16)
        for path in files + [Path("Cold-offline-bundled.png")]:
            require(path.is_file() and not path.is_symlink())
            image(path.read_bytes())
    elif stage == "archive":
        with zipfile.ZipFile("Prism4K-unsigned.ipa") as z:
            config(z.read("Payload/Prism4K.app/Info.plist"))
            for item in z.infolist():
                require(item.filename.startswith("Payload/") and ".." not in item.filename.split("/"))
                require(not re.search(r'(^|/)(\.env|\.local|sim-)|\.(log|xcconfig|pem|p12|swift|mobileprovision)$', item.filename))
                require(not item.is_dir() or item.file_size == 0)
                require((item.external_attr >> 16) & 0o170000 != 0o120000)
                raw = z.read(item)
                if item.filename.lower().endswith((".strings", ".json", ".txt", ".xml", ".yaml", ".yml", ".config")):
                    check_text(raw)
                if item.filename.endswith("Info.plist"):
                    config(raw)
                if item.filename.endswith("/Prism4K"):
                    require(b"PrismMovieKey" not in raw and b"PRISM_BUILD_KEY" not in raw and b"TMDB_API_KEY" not in raw)
                    # Look for embedded literal keys without flagging unrelated codec tables.
                    require(not re.search(rb"\x00[a-f0-9]{32}\x00", raw))
                    require(not IDENTITY.search(raw))
    else:
        require(False)


if __name__ == "__main__":
    try:
        gate(sys.argv[1])
    except Exception:
        sys.exit("Public build safety check failed; inspect locally.")
    print("Public build checks passed")
