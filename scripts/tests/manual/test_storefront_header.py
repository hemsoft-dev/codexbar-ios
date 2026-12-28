"""Local contract checks for the iOS 27 Product Page Header (21:9); manual only."""

import copy
import hashlib
import importlib.util
from pathlib import Path
import struct
import tempfile
import unittest
import zlib


ROOT = Path(__file__).resolve().parents[3]
SPEC = importlib.util.spec_from_file_location("header_validation", ROOT / "scripts/storefront-assets/validate_header.py")
VALIDATION = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(VALIDATION)


def png_chunk(kind, payload):
    return struct.pack(">I", len(payload)) + kind + payload + struct.pack(">I", zlib.crc32(kind + payload) & 0xffffffff)


def png_bytes(width=3840, height=1646, color_type=2, fill_byte=0x08):
    header = struct.pack(">IIBBBBB", width, height, 8, color_type, 0, 0, 0)
    channels = 4 if color_type == 6 else 3
    row = b"\x00" + bytes([fill_byte]) * (width * channels)
    payload = zlib.compress(row * height, level=1)
    return b"\x89PNG\r\n\x1a\n" + png_chunk(b"IHDR", header) + png_chunk(b"IDAT", payload) + png_chunk(b"IEND", b"")


class StorefrontHeaderValidationTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="header-contract-")
        self.addCleanup(self.temp.cleanup)
        self.folder = Path(self.temp.name)
        self.output = self.folder / "header.png"
        self.raw_png = png_bytes()
        self.output.write_bytes(self.raw_png)
        self.tool = ROOT / "scripts/storefront-assets/render-header.swift"
        self.report = {
            "schema_version": 1,
            "asset_kind": "product_page_header",
            "concept": "three-glowing-bars",
            "renderer": "AppKit / CoreGraphics / sRGB / RGB8",
            "width": 3840,
            "height": 1646,
            "png_color_type": "RGB8",
            "safe_area": {"x": 1097, "y": 493, "width": 1646, "height": 661},
            "bar_endpoints": [
                {"name": "cyan", "x": 2540, "y": 618, "height": 100},
                {"name": "emerald", "x": 2150, "y": 823, "height": 100},
                {"name": "amber", "x": 1680, "y": 1028, "height": 100},
            ],
            "overlay_luminance": {"top_band_mean": 0.0314, "bottom_band_mean": 0.0314},
            "tool_sha256": hashlib.sha256(self.tool.read_bytes()).hexdigest(),
            "output_sha256": hashlib.sha256(self.raw_png).hexdigest(),
            "proof_sha256": None,
            "macos": "Synthetic macOS",
        }

    def test_valid_header_and_report_pass(self):
        result = VALIDATION.validate_header_report(self.report, self.output, tool_path=self.tool)
        self.assertEqual((result["width"], result["height"], result["color_type"]), (3840, 1646, "RGB8"))

    def test_rgba_header_is_rejected(self):
        rgba = png_bytes(color_type=6)
        self.output.write_bytes(rgba)
        report = copy.deepcopy(self.report)
        report["output_sha256"] = hashlib.sha256(rgba).hexdigest()
        with self.assertRaisesRegex(VALIDATION.HeaderValidationError, "opaque RGB8"):
            VALIDATION.validate_header_report(report, self.output, tool_path=self.tool)

    def test_wrong_dimensions_are_rejected(self):
        wrong = png_bytes(width=1920, height=823)
        self.output.write_bytes(wrong)
        report = copy.deepcopy(self.report)
        report["output_sha256"] = hashlib.sha256(wrong).hexdigest()
        with self.assertRaisesRegex(VALIDATION.HeaderValidationError, "dimensions differ"):
            VALIDATION.validate_header_report(report, self.output, tool_path=self.tool)

    def test_bar_endpoint_outside_safe_area_is_rejected(self):
        report = copy.deepcopy(self.report)
        report["bar_endpoints"][0]["x"] = 2900
        with self.assertRaisesRegex(VALIDATION.HeaderValidationError, "escapes safe area"):
            VALIDATION.validate_header_report(report, self.output, tool_path=self.tool)

    def test_bright_overlay_band_is_rejected(self):
        report = copy.deepcopy(self.report)
        report["overlay_luminance"]["bottom_band_mean"] = 0.42
        with self.assertRaisesRegex(VALIDATION.HeaderValidationError, "too bright"):
            VALIDATION.validate_header_report(report, self.output, tool_path=self.tool)

    def test_bright_png_pixels_are_rejected_even_if_report_claims_dark(self):
        bright = png_bytes(fill_byte=0xD0)
        self.output.write_bytes(bright)
        report = copy.deepcopy(self.report)
        report["output_sha256"] = hashlib.sha256(bright).hexdigest()
        with self.assertRaisesRegex(VALIDATION.HeaderValidationError, "too bright in PNG pixels"):
            VALIDATION.validate_header_report(report, self.output, tool_path=self.tool)

    def test_tool_hash_mismatch_is_rejected(self):
        report = copy.deepcopy(self.report)
        report["tool_sha256"] = "0" * 64
        with self.assertRaisesRegex(VALIDATION.HeaderValidationError, "renderer hash differs"):
            VALIDATION.validate_header_report(report, self.output, tool_path=self.tool)


if __name__ == "__main__":
    unittest.main()
