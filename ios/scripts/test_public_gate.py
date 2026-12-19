import hashlib
import plistlib
import struct
import unittest
from pathlib import Path
from uuid import uuid4
from unittest.mock import patch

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

    def test_bundled_service_is_private(self):
        gate.config(plistlib.dumps({"PrismDanmakuBaseURL": "", "PrismTMDBKey": ""}))
        for invalid in ("fixture", 1, b"fixture"):
            with self.assertRaisesRegex(gate.Violation, "^plist_metadata$"):
                gate.config(plistlib.dumps({"PrismTMDBKey": invalid}))
        with self.assertRaisesRegex(gate.Violation, "^plist_service$"):
            gate.config(plistlib.dumps({"PrismDanmakuBaseURL": "http://test.invalid/fixture"}))
        with patch.object(gate, "SERVICE_ORIGIN", hashlib.sha256(b"http://test.invalid").hexdigest()):
            for check in (gate.check_binary, gate.check_text):
                with self.assertRaisesRegex(gate.Violation, "service$"):
                    check(b"http://test.invalid/fixture")

    def test_binary_hex_context_section_and_multiplicity(self):
        literal = uuid4().hex.encode()
        context = b"m" * 128 + b"\0" + literal + b"\0" + b"n" * 128
        pin = hashlib.sha256(context).hexdigest()

        def binary(body, section=b"__cstring"):
            header = struct.pack("<8I", 0xfeedfacf, 0x0100000C, 0, 2, 1, 152, 0, 0)
            segment = struct.pack("<II56xI4x", 25, 152, 1)
            table = struct.pack("<16s16s8xQI28x", section, b"__TEXT", len(body), 184)
            return header + segment + table + body

        with self.assertRaisesRegex(gate.Violation, "^binary_hex32$"):
            gate.check_binary(binary(context))
        with patch.object(gate, "VENDOR_CONTEXTS", {pin: "synthetic_literal"}):
            gate.check_binary(binary(context))
            for bad in (context, binary(context, b"__other"), binary(context * 2),
                        binary(context[:-1] + b"x"), binary(context.replace(literal, uuid4().hex.encode())),
                        binary(context + b"\0" + uuid4().hex.upper().encode() + b"\0")):
                with self.assertRaisesRegex(gate.Violation, "^binary_hex32$"):
                    gate.check_binary(bad)
            with self.assertRaisesRegex(gate.Violation, "^binary_identity$"):
                gate.check_binary(binary(context + b"ghp_" + uuid4().hex.encode()))
            with self.assertRaisesRegex(gate.Violation, "^binary_marker$"):
                gate.check_binary(binary(context + b"PrismMovieKey"))

    def test_adjacent_nul_terminated_literals(self):
        data = b"\0" + uuid4().hex.encode() + b"\0" + uuid4().hex.encode() + b"\0"
        self.assertEqual(len(gate.C_LITERAL.findall(data)), 2)
