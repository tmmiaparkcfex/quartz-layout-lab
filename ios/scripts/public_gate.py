"""Fail closed before building or uploading. Never log a matched value."""
import hashlib
import plistlib
import re
import struct
import sys
import zipfile
from pathlib import Path

IDENTITY = re.compile(rb'(?i)gh[pousr]_[a-z0-9]{25,}|github_pat_[a-z0-9_]{25,}|-----BEGIN [\w ]*PRIVATE KEY|eyJ[\w-]{10,}\.[\w-]{10,}\.[\w-]{8,}|(?:api[_-]?key|access[_-]?token|refresh[_-]?token|password|client[_-]?secret)[ "\x27:=]+[a-z0-9/+=_-]{16,}')
HEX = re.compile(rb'(?<![0-9a-fA-F])[0-9a-fA-F]{32}(?![0-9a-fA-F])')


class Violation(ValueError):
    pass


def require(ok, rule="structure"):
    if not ok:
        raise Violation(rule)


# MPVKit 1.1.1 arm64: Libavformat/{mov,utils}.o and Libbluray/libbluray_bdj_bdj.c.o.
# Pin the entire C literal AND 128 surrounding bytes on each side. One occurrence
# each in its exact __TEXT section only. Never exempt a file, a codec or an arbitrary hash.
VENDOR_CONTEXTS = {
    "23d3b287ffc5203474056304494dbca10552e0d01aa4b17f15ac229298ddd9c2": "utils_literal",
    "4f1cb20cf58989cdfdb873264b671751d66faed4317df270ec2a93b9def08783": "mov_literal",
    "7905defbb3796d789a92f63ff649408b8dfe74a701c39064f55579d43ccef854": "bdj_literal",
}
C_LITERAL = re.compile(rb"(?<=\x00)[a-fA-F0-9]{32}(?=\x00)")
SERVICE_ORIGIN = "94b7e2d9f129155a96c0496f1d9e71a147ad01afd124044e8123dc06f01a2039"


def contains_service(data):
    for match in re.finditer(rb"(?i)https?://[a-z0-9.-]+(?::[0-9]+)?", data):
        if hashlib.sha256(match.group().lower()).hexdigest() == SERVICE_ORIGIN:
            return True
    return False


def text_section(data, section):
    if data[:4] != b"\xcf\xfa\xed\xfe" or struct.unpack_from("<I", data, 4)[0] != 0x0100000C:
        return range(0)
    count, length = struct.unpack_from("<II", data, 16)
    pos = 32
    for _ in range(count):
        cmd, size = struct.unpack_from("<II", data, pos)
        require(size >= 8 and pos + size <= min(32 + length, len(data)), "macho_command")
        if cmd == 0x19:
            sections = struct.unpack_from("<I", data, pos + 64)[0]
            require(72 + sections * 80 <= size, "macho_sections")
            for index in range(sections):
                name, seg, n, start = struct.unpack_from("<16s16s8xQI", data, pos + 72 + 80 * index)
                if (name.rstrip(b"\0"), seg.rstrip(b"\0")) == (section, b"__TEXT"):
                    require(start + n <= len(data), "macho_bounds")
                    return range(start, start + n)
        pos += size
    return range(0)


def check_binary(raw):
    require(not re.search(rb"PrismMovieKey|PRISM_BUILD_KEY|TMDB_API_KEY", raw), "binary_marker")
    require(not IDENTITY.search(raw), "binary_identity")
    require(not contains_service(raw), "binary_service")
    seen = set()
    for match in C_LITERAL.finditer(raw):
        start, end = match.start() - 129, match.end() + 129
        rule = VENDOR_CONTEXTS.get(hashlib.sha256(raw[start:end]).hexdigest())
        require(rule and rule not in seen, "binary_hex32")
        section = text_section(raw, b"__const" if rule == "utils_literal" else b"__cstring")
        require(start in section and end - 1 in section, "binary_hex32")
        seen.add(rule)
        print(f"stage=archive rule={rule}")



def check_text(data):
    require(not IDENTITY.search(data), "text_identity")
    require(not HEX.search(data), "text_hex32")
    require(not contains_service(data), "text_service")
    require(not re.search(rb"(?i)PrismMovieKey|PRISM_BUILD_KEY|TMDB_API_KEY", data), "text_marker")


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
    require("PrismMovieKey" not in info and info.get("Pan115ClientID") in (None, "", "$(PAN115_CLIENT_ID)"), "plist_private")
    require(info.get("PrismTMDBKey", "") == "", "plist_metadata")
    require(info.get("PrismDanmakuBaseURL", "") == "", "plist_service")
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
                require(item.filename.startswith("Payload/") and ".." not in item.filename.split("/"), "zip_path")
                require(not re.search(r'(^|/)(\.env|\.local|sim-)|\.(log|xcconfig|pem|p12|swift|mobileprovision)$', item.filename), "zip_private")
                require(not item.is_dir() or item.file_size == 0, "zip_directory")
                require((item.external_attr >> 16) & 0o170000 != 0o120000, "zip_symlink")
                raw = z.read(item)
                if item.filename.lower().endswith((".strings", ".json", ".txt", ".xml", ".yaml", ".yml", ".config")):
                    check_text(raw)
                if item.filename.endswith("Info.plist"):
                    config(raw)
                if item.filename.endswith("/Prism4K"):
                    check_binary(raw)
    else:
        require(False)


if __name__ == "__main__":
    stage = sys.argv[1] if len(sys.argv) == 2 and sys.argv[1] in ("source", "images", "archive") else "invalid"
    try:
        gate(stage)
    except Violation as error:
        sys.exit(f"stage={stage} rule={error}")
    except Exception:
        sys.exit(f"stage={stage} rule=unreadable")
    print(f"stage={stage} rule=passed")
