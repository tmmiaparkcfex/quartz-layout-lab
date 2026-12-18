import plistlib
import struct
import unittest
from pathlib import Path
from uuid import uuid4

import public_gate as gate


class PublicGateTests(unittest.TestCase):
    def test_plist_injection_rejected_in_both_formats(self):
        for fmt in (plistlib.FMT_XML, plistlib.FMT_BINARY):
            for payload in ({"PrismMovieKey": ""}, {"Meta": {"Name": uuid4().hex}},
                            {"Pan115ClientID": uuid4().hex}):
                with self.assertRaises(ValueError):
                    gate.config(plistlib.dumps(payload, fmt=fmt))

    def test_workflow_no_secret_fetch_and_order(self):
        raw = (Path(__file__).parents[2] / ".github/workflows/ios-build.yml").read_bytes()
        gate.check_workflow(raw)
        for bad in (raw + b"secrets [", raw + b"SECRETS.", raw.replace(b"public_gate.py archive", b"true"),
                    raw.replace(b"public_gate.py images", b"true")):
            with self.assertRaises(ValueError):
                gate.check_workflow(bad)

    def test_image_metadata_fails_closed(self):
        def chunk(field, value):
            return struct.pack(">I", len(value)) + field + value + bytes(4)
        head = b"\x89PNG\r\n\x1a\n"
        tail = chunk(b"IEND", b"")
        for raw in (head + chunk(b"iTXt", uuid4().hex.encode()) + tail,
                    head + chunk(b"zTXt", bytes(12)) + tail, head + tail + bytes(12)):
            with self.assertRaises(ValueError):
                gate.image(raw)
