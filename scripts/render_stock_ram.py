#!/usr/bin/env python3

import argparse
import json
import struct
import zlib
from pathlib import Path
from typing import Any


GRAY_WIDTH = 1920
GRAY_HEIGHT = 1080
ARGB_WIDTH = 960
ARGB_HEIGHT = 540
RGB565_FULL_HEIGHT = 1080
IG_WIDTH = 1280
IG_HEIGHT = 720
IG_FRAME_BYTES = IG_WIDTH * IG_HEIGHT * 4
FRAME_BYTES = GRAY_WIDTH * GRAY_HEIGHT


def _png_chunk(kind: bytes, data: bytes) -> bytes:
    return (
        struct.pack(">I", len(data))
        + kind
        + data
        + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
    )


def _write_png(path: Path, width: int, height: int, color_type: int, channels: int, pixels: bytes) -> None:
    row_bytes = width * channels
    expected_size = row_bytes * height
    if len(pixels) != expected_size:
        raise ValueError(f"{path.name}: expected {expected_size} pixel bytes, got {len(pixels)}")

    scanlines = bytearray()
    for row in range(height):
        start = row * row_bytes
        scanlines.append(0)
        scanlines.extend(pixels[start : start + row_bytes])

    header = struct.pack(">IIBBBBB", width, height, 8, color_type, 0, 0, 0)
    png = (
        b"\x89PNG\r\n\x1a\n"
        + _png_chunk(b"IHDR", header)
        + _png_chunk(b"IDAT", zlib.compress(scanlines))
        + _png_chunk(b"IEND", b"")
    )
    path.write_bytes(png)


def _argb_bytes_to_rgba(source: bytes) -> bytes:
    output = bytearray(len(source))
    for offset in range(0, len(source), 4):
        alpha, red, green, blue = source[offset : offset + 4]
        output[offset : offset + 4] = bytes((red, green, blue, alpha))
    return bytes(output)


def _argb8888_le_to_rgba(source: bytes) -> bytes:
    output = bytearray(len(source))
    for offset in range(0, len(source), 4):
        blue, green, red, alpha = source[offset : offset + 4]
        output[offset : offset + 4] = bytes((red, green, blue, alpha))
    return bytes(output)


def _rgb565_to_rgb(source: bytes) -> bytes:
    output = bytearray(len(source) // 2 * 3)
    target = 0
    for offset in range(0, len(source), 2):
        value = source[offset] | (source[offset + 1] << 8)
        red = (value >> 11) & 0x1F
        green = (value >> 5) & 0x3F
        blue = value & 0x1F
        output[target : target + 3] = bytes(
            ((red * 255 + 15) // 31, (green * 255 + 31) // 63, (blue * 255 + 15) // 31)
        )
        target += 3
    return bytes(output)


def _uyvy_to_rgb(source: bytes) -> bytes:
    # Preview assumes limited-range BT.601; the stock VPP color matrix is unknown.
    output = bytearray(len(source) // 2 * 3)
    target = 0
    for offset in range(0, len(source), 4):
        chroma_u, y0, chroma_v, y1 = source[offset : offset + 4]
        for y in (y0, y1):
            c = max(0, y - 16)
            d = chroma_u - 128
            e = chroma_v - 128
            output[target : target + 3] = bytes(
                (
                    min(255, max(0, (298 * c + 409 * e + 128) >> 8)),
                    min(255, max(0, (298 * c - 100 * d - 208 * e + 128) >> 8)),
                    min(255, max(0, (298 * c + 516 * d + 128) >> 8)),
                )
            )
            target += 3
    return bytes(output)


def _layout_base(layout: dict[str, Any]) -> int:
    base = layout.get("base")
    if isinstance(base, str):
        return int(base, 0)
    if isinstance(base, int) and not isinstance(base, bool):
        return base
    raise ValueError("layout base must be an integer or a base-prefixed string")


def _render_layout(raw_path: Path, output_dir: Path, layout: dict[str, Any]) -> None:
    raw = raw_path.read_bytes()
    try:
        width = int(layout["width"])
        height = int(layout["height"])
        stride = int(layout["stride"])
        size = int(layout["size"])
        pixel_format = str(layout["format"]).lower()
        base = _layout_base(layout)
    except (KeyError, TypeError, ValueError) as error:
        raise ValueError(f"{raw_path.name}: invalid layout descriptor: {error}") from error

    if width <= 0 or height <= 0 or stride <= 0 or size <= 0:
        raise ValueError(f"{raw_path.name}: width, height, stride and size must be positive")

    bytes_per_pixel = {
        "gray8": 1,
        "argb8888-le": 4,
        "rgb565": 2,
        "uyvy": 2,
    }.get(pixel_format)
    if bytes_per_pixel is None:
        raise ValueError(f"{raw_path.name}: unsupported pixel format {pixel_format!r}")
    if pixel_format == "uyvy" and width % 2:
        raise ValueError(f"{raw_path.name}: UYVY requires an even width")

    row_bytes = width * bytes_per_pixel
    required_size = stride * height
    if stride < row_bytes or required_size > size or required_size > len(raw):
        raise ValueError(
            f"{raw_path.name}: layout needs {required_size} bytes "
            f"(stride {stride}, row bytes {row_bytes}); descriptor size is {size}, "
            f"capture size is {len(raw)}"
        )

    if pixel_format == "gray8":
        output_channels = 1
    elif pixel_format in ("rgb565", "uyvy"):
        output_channels = 3
    else:
        output_channels = 4
    pixels = bytearray(width * height * output_channels)
    target = 0
    for row_index in range(height):
        start = row_index * stride
        row = raw[start : start + row_bytes]
        if pixel_format == "gray8":
            converted = row
        elif pixel_format == "argb8888-le":
            converted = _argb8888_le_to_rgba(row)
        elif pixel_format == "rgb565":
            converted = _rgb565_to_rgb(row)
        else:
            converted = _uyvy_to_rgb(row)
        pixels[target : target + len(converted)] = converted
        target += len(converted)

    output_dir.mkdir(parents=True, exist_ok=True)
    output_name = f"{raw_path.stem}-layout-{pixel_format}-{width}x{height}.png"
    color_type = 0 if pixel_format == "gray8" else 6 if pixel_format == "argb8888-le" else 2
    _write_png(output_dir / output_name, width, height, color_type, output_channels, bytes(pixels))
    print(f"Rendered {raw_path.name} at physical base 0x{base:x} into {output_dir / output_name}")

    byte_width = 1024
    byte_height = (len(raw) + byte_width - 1) // byte_width
    byte_view = raw.ljust(byte_width * byte_height, b"\0")
    byte_view_name = f"{raw_path.stem}-layout-memory-byteview-1024x{byte_height}.png"
    _write_png(output_dir / byte_view_name, byte_width, byte_height, 0, 1, byte_view)


def render(raw_path: Path, output_dir: Path) -> None:
    raw = raw_path.read_bytes()
    allowed_sizes = (FRAME_BYTES, 2 * 1024 * 1024, IG_FRAME_BYTES)
    if len(raw) not in allowed_sizes and len(raw) < IG_FRAME_BYTES:
        raise ValueError(f"{raw_path}: unexpected capture size {len(raw)}")
    if len(raw) < FRAME_BYTES and len(raw) < IG_FRAME_BYTES:
        raise ValueError(f"{raw_path}: capture is smaller than one supported plane")

    stem = raw_path.stem
    output_dir.mkdir(parents=True, exist_ok=True)
    frame = raw[:FRAME_BYTES]

    _write_png(output_dir / f"{stem}-gray-1920x1080.png", GRAY_WIDTH, GRAY_HEIGHT, 0, 1, frame)
    _write_png(
        output_dir / f"{stem}-argb-bytes-960x540.png",
        ARGB_WIDTH,
        ARGB_HEIGHT,
        6,
        4,
        _argb_bytes_to_rgba(frame),
    )
    _write_png(
        output_dir / f"{stem}-argb8888-le-960x540.png",
        ARGB_WIDTH,
        ARGB_HEIGHT,
        6,
        4,
        _argb8888_le_to_rgba(frame),
    )

    rgb565_small_bytes = ARGB_WIDTH * ARGB_HEIGHT * 2
    _write_png(
        output_dir / f"{stem}-rgb565-960x540.png",
        ARGB_WIDTH,
        ARGB_HEIGHT,
        2,
        3,
        _rgb565_to_rgb(frame[:rgb565_small_bytes]),
    )
    if len(raw) >= IG_FRAME_BYTES:
        ig_frame = raw[:IG_FRAME_BYTES]
        _write_png(
            output_dir / f"{stem}-argb8888-le-1280x720.png",
            IG_WIDTH,
            IG_HEIGHT,
            6,
            4,
            _argb8888_le_to_rgba(ig_frame),
        )


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Render read-only Steam Link RAM snapshots as candidate pixel formats."
    )
    parser.add_argument("capture_dir", type=Path, help="capture directory or its ram/ subdirectory")
    parser.add_argument(
        "--layouts",
        type=Path,
        help="JSON array of confirmed {base,size,width,height,stride,format} buffer layouts",
    )
    args = parser.parse_args()

    ram_dir = args.capture_dir / "ram" if (args.capture_dir / "ram").is_dir() else args.capture_dir
    raw_files = sorted(ram_dir.glob("snapshot*-*.raw"))
    if not raw_files:
        parser.error(f"no snapshot raw files found in {ram_dir}")

    output_dir = ram_dir / "rendered"
    layouts: list[dict[str, Any]] = []
    if args.layouts:
        try:
            value = json.loads(args.layouts.read_text())
        except (OSError, json.JSONDecodeError) as error:
            parser.error(f"could not read layouts from {args.layouts}: {error}")
        if not isinstance(value, list) or not all(isinstance(item, dict) for item in value):
            parser.error("layout JSON must be an array of objects")
        layouts = value

    for raw_path in raw_files:
        try:
            raw_base = int(raw_path.stem.rsplit("-", 1)[1], 0)
        except (IndexError, ValueError):
            raw_base = None
        matching_layouts = [layout for layout in layouts if _layout_base(layout) == raw_base]
        if matching_layouts:
            for layout in matching_layouts:
                _render_layout(raw_path, output_dir, layout)
        else:
            render(raw_path, output_dir)
            print(f"Rendered {raw_path.name} into {output_dir}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
