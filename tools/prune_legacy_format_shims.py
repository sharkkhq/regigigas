#!/usr/bin/env python3
"""List or remove marked legacy format shims in assembly and Hydro sources."""

import argparse
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
START = b"// LEGACY_FORMAT_SHIM_START"
END = b"// LEGACY_FORMAT_SHIM_END"


def strip_blocks(path, data):
    kept = []
    blocks = []
    start = None
    for number, line in enumerate(data.splitlines(keepends=True), 1):
        marker = line.strip()
        if marker == START:
            if start is not None:
                raise ValueError(f"{path}:{number}: nested shim inside block at {start}")
            start = number
        elif marker == END:
            if start is None:
                raise ValueError(f"{path}:{number}: unmatched shim end")
            blocks.append((start, number))
            start = None
        elif start is None:
            kept.append(line)
    if start is not None:
        raise ValueError(f"{path}:{start}: unterminated shim")
    return blocks, b"".join(kept)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--check", action="store_true", help="exit 1 if shims remain")
    mode.add_argument("--list", action="store_true", help="list shim locations")
    mode.add_argument("--apply", action="store_true", help="remove all marked blocks")
    args = parser.parse_args()
    changes = {}
    try:
        for folder in ("src", "tests"):
            for path in sorted((ROOT / folder).rglob("*")):
                if path.suffix not in {".asm", ".hydro"} or path.is_symlink() or not path.is_file():
                    continue
                relative = path.relative_to(ROOT)
                blocks, cleaned = strip_blocks(relative, path.read_bytes())
                if blocks:
                    changes[path] = cleaned
                    for start, end in blocks:
                        print(f"{relative}:{start}-{end}")
        # Validate every marker pair before writing any file.
        if args.apply:
            for path, cleaned in changes.items():
                path.write_bytes(cleaned)
    except (OSError, ValueError) as error:
        parser.error(str(error))
    return int(args.check and bool(changes))


if __name__ == "__main__":
    raise SystemExit(main())
