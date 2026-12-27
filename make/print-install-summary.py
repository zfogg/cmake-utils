#!/usr/bin/env python3
"""Print the install prefix, optional DESTDIR, and installed primary targets."""

import argparse
import os
from pathlib import Path

PRIMARY_EXTS = (".dll", ".so", ".a", ".dylib", ".lib", ".exe")


def is_primary_target(raw_path: str) -> bool:
    norm = raw_path.replace("\\", "/")
    if "/cmake/" in norm or "/pkgconfig/" in norm:
        return False
    return (
        "/bin/" in norm
        or ".app/Contents/MacOS/" in norm
        or norm.endswith(PRIMARY_EXTS)
        or ".so." in norm
    )


def format_display_path(raw_path: str, destdir: str) -> str:
    if not destdir:
        return raw_path
    stripped_dest = destdir.rstrip("/\\")
    norm = raw_path.replace("\\", "/")
    if len(norm) >= 2 and norm[1] == ":":
        rel = norm[2:].lstrip("/")
        return os.path.join(stripped_dest, rel)
    if norm.startswith("/"):
        return f"{stripped_dest}{raw_path}"
    return os.path.join(stripped_dest, raw_path)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prefix", required=True)
    parser.add_argument("--destdir", default="")
    parser.add_argument("--manifest", required=True)
    args = parser.parse_args()

    print(f"\nInstall prefix: {args.prefix}")
    if args.destdir:
        print(f"Staging DESTDIR: {args.destdir}")

    manifest = Path(args.manifest)
    if not manifest.is_file():
        return 0

    print("Primary targets:")
    lines = [
        line.strip()
        for line in manifest.read_text(encoding="utf-8").splitlines()
        if line.strip()
    ]
    kept = [
        format_display_path(p, args.destdir) for p in lines if is_primary_target(p)
    ]
    if kept:
        for path in kept:
            print(f"  {path}")
    else:
        print(f"  (none recorded in {manifest})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
