#!/usr/bin/env python3
"""
Convert a Game Boy or Game Boy Color ROM into an RGBA PNG texture.

Encoding:
    pixel_index = address // 4
    x = pixel_index % texture_width
    y = pixel_index // texture_width
    channel = address % 4

Each pixel stores four consecutive ROM bytes in RGBA order.

Usage:
    python rom_to_png.py path/to/game.gb
    python rom_to_png.py path/to/game.gbc -o game_rom.png
    python rom_to_png.py path/to/game.gbc --width 1024 --height 512

ShaderToy texture settings:
    Filter = Nearest
    Wrap   = Clamp
    VFlip  = OFF

Requires:
    pip install pillow
"""

from __future__ import annotations

import argparse
import pathlib
import sys

try:
    from PIL import Image
except ImportError:
    sys.exit("Pillow is not installed. Run: pip install pillow")


DEFAULT_WIDTH = 1024
DEFAULT_PAD_BYTE = 0xFF


def positive_integer(value: str) -> int:
    """Parse a strictly positive integer."""
    try:
        number = int(value)
    except ValueError as exc:
        raise argparse.ArgumentTypeError(
            f"Expected an integer, got: {value}"
        ) from exc

    if number <= 0:
        raise argparse.ArgumentTypeError("Value must be greater than zero")

    return number


def byte_value(value: str) -> int:
    """Parse a byte value in decimal or hexadecimal form."""
    try:
        number = int(value, 0)
    except ValueError as exc:
        raise argparse.ArgumentTypeError(
            f"Expected a byte value such as 255 or 0xFF, got: {value}"
        ) from exc

    if not 0 <= number <= 0xFF:
        raise argparse.ArgumentTypeError("Byte value must be between 0 and 255")

    return number


def parse_arguments() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Convert a GB/GBC ROM into an RGBA PNG texture."
    )

    parser.add_argument(
        "rom",
        type=pathlib.Path,
        help="Path to the .gb or .gbc ROM",
    )
    parser.add_argument(
        "-o",
        "--output",
        type=pathlib.Path,
        help="Output PNG path; defaults to <rom-name>_rom.png",
    )
    parser.add_argument(
        "--width",
        type=positive_integer,
        default=DEFAULT_WIDTH,
        help=f"Texture width in pixels; default: {DEFAULT_WIDTH}",
    )
    parser.add_argument(
        "--height",
        type=positive_integer,
        help="Fixed texture height; defaults to the minimum required height",
    )
    parser.add_argument(
        "--pad-byte",
        type=byte_value,
        default=DEFAULT_PAD_BYTE,
        help="Padding byte in decimal or hexadecimal; default: 0xFF",
    )

    return parser.parse_args()


def calculate_height(data_size: int, width: int) -> int:
    """Calculate the minimum texture height needed for the ROM."""
    bytes_per_row = width * 4
    return max(1, (data_size + bytes_per_row - 1) // bytes_per_row)


def read_title(data: bytes) -> str | None:
    """Read a best-effort title from the Game Boy cartridge header."""
    if len(data) < 0x144:
        return None

    title_bytes = data[0x134:0x144]
    title_bytes = title_bytes.split(b"\x00", 1)[0]

    title = "".join(
        chr(value) if 32 <= value <= 126 else ""
        for value in title_bytes
    ).strip()

    return title or None


def print_entry_point(data: bytes) -> None:
    """Print the ROM entry-point bytes without assuming a specific game."""
    if len(data) < 0x104:
        print("Entry point unavailable: ROM is smaller than 0x104 bytes")
        return

    entry = data[0x100:0x104]
    formatted = " ".join(f"0x{value:02X}" for value in entry)
    print(f"ROM[0x0100..0x0103] = {formatted}")

    if entry[0] == 0x00 and entry[1] == 0xC3:
        destination = entry[2] | (entry[3] << 8)
        print(f"Entry point: NOP; JP 0x{destination:04X}")
    elif entry[0] == 0xC3:
        destination = entry[1] | (entry[2] << 8)
        print(f"Entry point: JP 0x{destination:04X}")


def verify_round_trip(
    image: Image.Image,
    encoded_data: bytes,
    original_size: int,
    width: int,
) -> None:
    """Verify representative ROM and padding addresses."""
    candidates = {
        0x0000,
        0x0100,
        0x0150,
        0x3FFF,
        0x4000,
        original_size - 1,
        len(encoded_data) - 1,
    }

    for address in sorted(candidates):
        if address < 0 or address >= len(encoded_data):
            continue

        pixel_index = address >> 2
        x = pixel_index % width
        y = pixel_index // width
        channel = address & 3

        actual = image.getpixel((x, y))[channel]
        expected = encoded_data[address]

        if actual != expected:
            raise RuntimeError(
                f"Round-trip mismatch at 0x{address:06X}: "
                f"got 0x{actual:02X}, expected 0x{expected:02X}"
            )


def main() -> None:
    args = parse_arguments()

    rom_path = args.rom.expanduser().resolve()

    if not rom_path.is_file():
        sys.exit(f"ROM not found: {rom_path}")

    if rom_path.suffix.lower() not in {".gb", ".gbc"}:
        print(
            f"Warning: expected a .gb or .gbc file, got: {rom_path.suffix}",
            file=sys.stderr,
        )

    output_path = args.output
    if output_path is None:
        output_path = rom_path.with_name(f"{rom_path.stem}_rom.png")
    else:
        output_path = output_path.expanduser().resolve()

    raw_data = rom_path.read_bytes()

    if not raw_data:
        sys.exit(f"ROM is empty: {rom_path}")

    width = args.width
    minimum_height = calculate_height(len(raw_data), width)
    height = args.height or minimum_height
    capacity = width * height * 4

    if len(raw_data) > capacity:
        required_height = calculate_height(len(raw_data), width)
        sys.exit(
            f"ROM is too large for a {width}x{height} RGBA texture.\n"
            f"ROM size:         {len(raw_data):,} bytes\n"
            f"Texture capacity: {capacity:,} bytes\n"
            f"Use at least --height {required_height}, or omit --height."
        )

    padding_size = capacity - len(raw_data)
    encoded_data = raw_data + bytes([args.pad_byte]) * padding_size

    print(f"ROM:      {rom_path}")
    print(f"ROM size: {len(raw_data):,} bytes")

    title = read_title(raw_data)
    if title:
        print(f"Title:    {title}")

    print(f"Texture:  {width}x{height} RGBA")
    print(f"Capacity: {capacity:,} bytes")

    if padding_size:
        print(
            f"Padding:  {padding_size:,} bytes "
            f"using 0x{args.pad_byte:02X}"
        )

    image = Image.frombytes(
        "RGBA",
        (width, height),
        encoded_data,
    )

    output_path.parent.mkdir(parents=True, exist_ok=True)
    image.save(output_path, format="PNG", optimize=False)

    print_entry_point(raw_data)
    verify_round_trip(
        image=image,
        encoded_data=encoded_data,
        original_size=len(raw_data),
        width=width,
    )

    print("Round-trip verification passed.")
    print(f"Saved: {output_path}")


if __name__ == "__main__":
    main()