"""Validate the final Prism4K device IPA, without extracting or executing it."""
import plistlib
import posixpath as path
import re
import struct
import sys
import uuid
import zipfile
from pathlib import Path
from dataclasses import dataclass, field

APP = "Payload/Prism4K.app"
MAIN = APP + "/Prism4K"
ARM64 = 0x0100000C
EXECUTE, DYLIB = 2, 6
LOAD, ID, WEAK, REEXPORT, LAZY, UPWARD = 12, 13, 0x80000018, 0x8000001F, 32, 0x80000023
RPATH = 0x8000001C


@dataclass
class Image:
    minimum: int = 0
    identifier: str = ""
    uuid: str = ""
    rpaths: list = field(default_factory=list)
    loads: list = field(default_factory=list)
    text_size: int = 0


def parse(data, name):
    # This target ships one arm64 slice, either thin or in a universal wrapper.
    if data[:4] == b"\xca\xfe\xba\xbe":
        count, cpu, subtype, start, size, _ = struct.unpack_from(">6I", data, 4)
        if (count, cpu, subtype) != (1, ARM64, 0) or start + size > len(data):
            raise ValueError(f"{name}: expected one arm64 device slice")
        data = data[start:start + size]
    magic, cpu, subtype, kind, count, length = struct.unpack_from("<6I", data)
    expected = EXECUTE if name == MAIN else DYLIB
    if (magic, cpu, subtype, kind) != (0xFEEDFACF, ARM64, 0, expected):
        raise ValueError(f"{name}: not an arm64 Mach-O of type {expected}")
    image = Image()
    pos = 32
    for _ in range(count):
        cmd, size = struct.unpack_from("<II", data, pos)
        if size < 8 or pos + size > min(len(data), 32 + length):
            raise ValueError(f"{name}: invalid load command at {pos:#x}")
        block = data[pos:pos + size]
        if cmd == 0x32:  # LC_BUILD_VERSION
            platform, image.minimum = struct.unpack_from("<II", block, 8)
            if platform != 2:
                raise ValueError(f"{name}: expected iOS device, got platform {platform}")
        elif cmd == 0x1B:
            image.uuid = str(uuid.UUID(bytes=block[8:24])).upper()
        elif cmd == 0x19:  # LC_SEGMENT_64
            for index in range(struct.unpack_from("<I", block, 64)[0]):
                section, _, length64 = struct.unpack_from("<16s24sQ", block, 72 + index * 80)
                if section.rstrip(b"\0") == b"__text":
                    image.text_size = length64
        elif cmd in (LOAD, WEAK, REEXPORT, LAZY, UPWARD, ID, RPATH):
            offset = struct.unpack_from("<I", block, 8)[0]
            value = block[offset:block.index(b"\0", offset)].decode()
            if cmd == ID:
                image.identifier = value
            elif cmd == RPATH:
                image.rpaths.append(value)
            else:
                image.loads.append((cmd, value))
        pos += size
    if pos != 32 + length or not image.minimum or not image.uuid or (kind == DYLIB and not image.identifier):
        raise ValueError(f"{name}: incomplete Mach-O metadata")
    return image


def closure(images):
    visited = set()

    def visit(name, inherited):
        if name in visited:
            return
        visited.add(name)
        image = images[name]
        if image.minimum > images[MAIN].minimum or not image.text_size:
            raise ValueError(f"{name}: incompatible minimum OS or empty executable code")

        def expand(value):
            return path.normpath(value.replace("@executable_path", APP)
                                 .replace("@loader_path", path.dirname(name)))

        # Resolve each rpath in the declaring loader's context before inheriting it.
        roots = [expand(r) for r in image.rpaths] + inherited
        for cmd, load in image.loads:
            if load.startswith(("/System/Library/Frameworks/", "/usr/lib/")):
                continue  # Supplied by the OS, not the IPA.
            if load.startswith("@rpath/"):
                suffix = load[len("@rpath/"):]
                if "/usr/lib/swift" in roots and suffix == "libswift_Concurrency.dylib":
                    continue
                candidates = [path.normpath(path.join(root, suffix)) for root in roots]
            else:
                candidates = [expand(load)]
            target = next((p for p in candidates if p in images), None)
            if not target:
                if cmd == WEAK:
                    continue
                raise ValueError(f"{name}: missing {load}; tried {candidates}")
            if load.startswith("@rpath/") and images[target].identifier != load:
                raise ValueError(f"{target}: wrong install name for {load}")
            visit(target, roots)

    visit(MAIN, [])
    return visited


def verify(ipa):
    images = {}
    with zipfile.ZipFile(ipa) as z:
        info = plistlib.loads(z.read(APP + "/Info.plist"))
        if (info["CFBundleShortVersionString"], info["CFBundleVersion"]) != ("4.6.1", "47"):
            raise ValueError("unexpected release version")
        if info.get("CFBundleDisplayName") != "Prism":
            raise ValueError("unexpected display name")
        if info["NSAppTransportSecurity"] != {"NSAllowsLocalNetworking": True}:
            raise ValueError("unexpected transport security policy")
        if "PrismMovieKey" in info or info.get("Pan115ClientID"):
            raise ValueError("unexpected private configuration in public build")
        if info.get("UIBackgroundModes") != ["audio"] or not info.get("CFBundleDocumentTypes"):
            raise ValueError("missing system media declarations")
        if z.read(APP + "/Anime4K.glsl") != (Path(__file__).parents[1] / "Prism4K/Player/Anime4K.glsl").read_bytes():
            raise ValueError("shader does not match source")
        car = z.read(APP + "/Assets.car")
        if not car:
            raise ValueError("empty attribution asset catalog")
        icons = info.get("CFBundleIcons") or {}
        primary = icons.get("CFBundlePrimaryIcon") or {}
        if primary.get("CFBundleIconName") != "AppIcon" or b"AppIcon" not in car:
            raise ValueError("missing compiled AppIcon asset catalog entry")
        # Zero-secret source policy: no credential material or build secret may
        # be checked into the source snapshot shipped alongside the project.
        source_root = Path(__file__).parents[1] / "Prism4K"
        for source in source_root.rglob("*.swift"):
            text = source.read_text(encoding="utf-8", errors="ignore")
            if re.search(r"(TMDB_API_KEY|PRISM_BUILD_KEY|ghp_[A-Za-z0-9]{20,}|client_secret\s*=\s*\"[A-Za-z0-9]{16,}\")", text):
                raise ValueError(f"secret-like literal in {source.name}")
        for i in range(12):
            name = f"prism-art-{i}.jpg"
            content = z.read(APP + "/" + name)
            if not content.startswith(b"\xff\xd8") or content != (Path(__file__).parents[1] / "Seed" / name).read_bytes():
                raise ValueError(f"{name}: incorrect artwork")
        if len(set(n.casefold() for n in z.namelist())) != len(z.namelist()):
            raise ValueError("duplicate or case-conflicting ZIP entries")
        for name in z.namelist():
            if name.endswith((".app/Info.plist", ".framework/Info.plist")):
                info = plistlib.loads(z.read(name))
                executable = path.join(path.dirname(name), info["CFBundleExecutable"])
            elif name.endswith(".dylib"):
                executable = name
            else:
                continue
            if not (z.getinfo(executable).external_attr >> 16 & 0o111):
                raise ValueError(f"{executable}: not executable")
            images[executable] = parse(z.read(executable), executable)
    ids = [i.identifier for i in images.values() if i.identifier]
    if len(ids) != len(set(ids)):
        raise ValueError("duplicate LC_ID_DYLIB")
    reached = closure(images)
    if APP + "/Frameworks/AMSMB2.framework/AMSMB2" not in reached:
        raise ValueError("expected linked and embedded AMSMB2")
    for name, image in images.items():
        # Xcode 16 injects unused, zero-code iOS 100 stubs for static XCFrameworks.
        # They are never valid substitutes for a dependency in the load graph.
        if name not in reached and (image.text_size or image.minimum != 100 << 16):
            raise ValueError(f"{name}: unexpected unreferenced image")
    print(f"Verified arm64 iOS load graph: {sorted(reached)}; {len(images)-len(reached)} unused stubs")


if __name__ == "__main__":
    try:
        verify(sys.argv[1])
    except (ValueError, KeyError, struct.error, zipfile.BadZipFile) as error:
        sys.exit(f"IPA check failed: {error}")
