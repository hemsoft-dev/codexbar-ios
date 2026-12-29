#!/usr/bin/env python3
"""Validate CodexBar's iOS 27 App Store Product Page Header (21:9) asset and report."""

import argparse
import hashlib
import json
import math
from pathlib import Path
import struct
import sys
import zlib


HEADER_WIDTH = 3840
HEADER_HEIGHT = 1646
SAFE_AREA = {"x": 1097, "y": 493, "width": 1646, "height": 661}
MAX_OVERLAY_BAND_LUMINANCE = 0.18
REPORT_LUMINANCE_TOLERANCE = 0.01


class HeaderValidationError(ValueError):
    """A Product Page Header image or report violates Apple's creative specification."""


def require(condition, message):
    if not condition:
        raise HeaderValidationError(message)


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def _paeth(left, up, up_left):
    pred = left + up - up_left
    pa = abs(pred - left)
    pb = abs(pred - up)
    pc = abs(pred - up_left)
    if pa <= pb and pa <= pc:
        return left
    if pb <= pc:
        return up
    return up_left


def _decode_rgb8_overlay_luminance(width, height, compressed_idat):
    """Decode a non-interlaced RGB8 PNG stream and measure top/bottom overlay-band luminance."""
    raw = zlib.decompress(compressed_idat)
    stride = width * 3
    expected_len = height * (1 + stride)
    require(len(raw) == expected_len, f"Unexpected decompressed PNG size: {len(raw)} != {expected_len}")

    top_end = SAFE_AREA["y"]
    bottom_start = SAFE_AREA["y"] + SAFE_AREA["height"]
    prev = bytearray(stride)
    top_sum = 0.0
    top_count = 0
    bottom_sum = 0.0
    bottom_count = 0

    for row in range(height):
        offset = row * (1 + stride)
        filt = raw[offset]
        src = raw[offset + 1:offset + 1 + stride]
        if filt == 0:
            cur = bytearray(src)
        elif filt == 1:
            cur = bytearray(stride)
            for idx in range(3):
                cur[idx] = src[idx]
            for idx in range(3, stride):
                cur[idx] = (src[idx] + cur[idx - 3]) & 0xFF
        elif filt == 2:
            cur = bytearray((src[idx] + prev[idx]) & 0xFF for idx in range(stride))
        elif filt == 3:
            cur = bytearray(stride)
            for idx in range(3):
                cur[idx] = (src[idx] + (prev[idx] >> 1)) & 0xFF
            for idx in range(3, stride):
                cur[idx] = (src[idx] + ((cur[idx - 3] + prev[idx]) >> 1)) & 0xFF
        elif filt == 4:
            cur = bytearray(stride)
            for idx in range(3):
                cur[idx] = (src[idx] + _paeth(0, prev[idx], 0)) & 0xFF
            for idx in range(3, stride):
                cur[idx] = (src[idx] + _paeth(cur[idx - 3], prev[idx], prev[idx - 3])) & 0xFF
        else:
            raise HeaderValidationError(f"Unsupported PNG filter type: {filt}")

        if row % 4 == 0 and (row < top_end or row >= bottom_start):
            row_sum = 0.0
            row_count = 0
            for col in range(0, width, 8):
                idx = col * 3
                row_sum += (0.2126 * cur[idx] + 0.7152 * cur[idx + 1] + 0.0722 * cur[idx + 2]) / 255.0
                row_count += 1
            if row < top_end:
                top_sum += row_sum
                top_count += row_count
            else:
                bottom_sum += row_sum
                bottom_count += row_count
        prev = cur

    require(top_count > 0 and bottom_count > 0, "Overlay luminance bands are empty")
    return {
        "top_band_mean": round(top_sum / top_count, 4),
        "bottom_band_mean": round(bottom_sum / bottom_count, 4),
    }


def png_info(path, measure_overlay=False):
    data = path.read_bytes()
    require(data[:8] == b"\x89PNG\r\n\x1a\n", f"Not a PNG: {path}")
    offset = 8
    header = None
    idat_chunks = []
    finished = False
    while offset < len(data):
        require(offset + 12 <= len(data), f"Truncated PNG chunk: {path}")
        length = struct.unpack(">I", data[offset:offset + 4])[0]
        kind = data[offset + 4:offset + 8]
        end = offset + 8 + length
        require(end + 4 <= len(data), f"Truncated PNG payload: {path}")
        payload = data[offset + 8:end]
        checksum = struct.unpack(">I", data[end:end + 4])[0]
        require(zlib.crc32(kind + payload) & 0xffffffff == checksum, f"PNG CRC mismatch: {path}")
        if offset == 8:
            require(kind == b"IHDR" and length == 13, f"Missing PNG header: {path}")
            header = struct.unpack(">IIBBBBB", payload)
        elif kind == b"IHDR":
            raise HeaderValidationError(f"Duplicate PNG header: {path}")
        elif kind == b"IDAT":
            idat_chunks.append(payload)
        elif kind == b"IEND":
            require(length == 0 and end + 4 == len(data), f"Unexpected trailing PNG data: {path}")
            finished = True
        elif kind == b"tRNS":
            raise HeaderValidationError(f"PNG transparency is forbidden: {path}")
        offset = end + 4
    require(header is not None and idat_chunks and finished, f"Incomplete PNG: {path}")
    width, height, depth, color_type, compression, filtering, interlace = header
    require(depth == 8 and color_type == 2, f"Expected opaque RGB8 PNG: {path}")
    require(compression == 0 and filtering == 0 and interlace in (0, 1), f"Unsupported PNG encoding: {path}")
    info = {"width": width, "height": height, "bit_depth": depth, "color_type": "RGB8", "sha256": sha256(path)}
    if measure_overlay:
        require(interlace == 0, f"Interlaced PNG is not supported for pixel verification: {path}")
        require((width, height) == (HEADER_WIDTH, HEADER_HEIGHT), f"Header PNG dimensions differ: {width}x{height}")
        info["measured_overlay_luminance"] = _decode_rgb8_overlay_luminance(width, height, b"".join(idat_chunks))
    return info


def validate_header_report(report, output_path, proof_path=None, tool_path=None):
    require(report.get("schema_version") == 1, "Unsupported header report schema")
    require(report.get("asset_kind") == "product_page_header", "Unexpected asset_kind")
    require(report.get("png_color_type") == "RGB8", "Expected RGB8 pixel format")
    require((report.get("width"), report.get("height")) == (HEADER_WIDTH, HEADER_HEIGHT), "Unexpected header dimensions")
    require(report.get("safe_area") == SAFE_AREA, "Safe area does not match Apple 21:9 header spec")

    if tool_path is not None:
        require(report.get("tool_sha256") == sha256(tool_path), "Header renderer hash differs from report")

    image = png_info(output_path, measure_overlay=True)
    require((image["width"], image["height"]) == (HEADER_WIDTH, HEADER_HEIGHT), "Header PNG dimensions differ")
    require(image["sha256"] == report.get("output_sha256"), "Header PNG hash differs from report")

    if proof_path is not None:
        proof = png_info(proof_path)
        require((proof["width"], proof["height"]) == (HEADER_WIDTH, HEADER_HEIGHT), "Proof PNG dimensions differ")
        require(proof["sha256"] == report.get("proof_sha256"), "Proof PNG hash differs from report")

    endpoints = report.get("bar_endpoints", [])
    require(isinstance(endpoints, list) and len(endpoints) == 3, "Expected exactly three bar endpoints")
    safe_left = SAFE_AREA["x"]
    safe_right = SAFE_AREA["x"] + SAFE_AREA["width"]
    safe_top = SAFE_AREA["y"]
    safe_bottom = SAFE_AREA["y"] + SAFE_AREA["height"]
    for endpoint in endpoints:
        x_val = endpoint.get("x")
        y_val = endpoint.get("y")
        height = endpoint.get("height")
        require(all(isinstance(v, (int, float)) and math.isfinite(v) for v in (x_val, y_val, height)), "Invalid bar endpoint")
        require(height > 0, "Bar height must be positive")
        require(safe_left < x_val < safe_right, f"Bar endpoint x escapes safe area: {endpoint}")
        require(y_val - height / 2 >= safe_top and y_val + height / 2 <= safe_bottom, f"Bar y escapes safe area: {endpoint}")

    measured = image["measured_overlay_luminance"]
    reported = report.get("overlay_luminance", {})
    for field in ("top_band_mean", "bottom_band_mean"):
        measured_val = measured[field]
        require(0 <= measured_val <= MAX_OVERLAY_BAND_LUMINANCE,
                f"Overlay band too bright in PNG pixels for Apple text overlays: {field}={measured_val}")
        reported_val = reported.get(field)
        require(isinstance(reported_val, (int, float)) and math.isfinite(reported_val), f"Missing luminance metric: {field}")
        require(0 <= reported_val <= MAX_OVERLAY_BAND_LUMINANCE,
                f"Overlay band too bright in report for Apple text overlays: {field}={reported_val}")
        require(abs(measured_val - reported_val) <= REPORT_LUMINANCE_TOLERANCE,
                f"Reported {field}={reported_val} does not match PNG pixels {measured_val}")

    return image


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--report", required=True, type=Path)
    parser.add_argument("--proof", type=Path)
    args = parser.parse_args()
    try:
        report = json.loads(args.report.read_text())
        image = validate_header_report(
            report,
            args.output,
            proof_path=args.proof,
            tool_path=Path(__file__).with_name("render-header.swift"),
        )
        print(json.dumps({"status": "passed", "header": image, "visual_inspection": "Separate human inspection required"}, indent=2))
        return 0
    except (OSError, ValueError, KeyError, TypeError) as error:
        print(f"Header validation failed: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
