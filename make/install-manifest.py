#!/usr/bin/env python3
"""Record and resolve preserved CMake install manifests for make/cmake.mk."""

from __future__ import annotations

import argparse
import os
from pathlib import Path
import subprocess
import sys
import tempfile

RECORD_HEADER = "=== CMAKE_UTILS_INSTALL_MANIFEST ==="
BEGIN_MANIFEST = "--- BEGIN_MANIFEST ---"
END_MANIFEST = "--- END_MANIFEST ---"


def normalize_target(raw_prefix: str, raw_destdir: str) -> tuple[str, str]:
    if raw_destdir:
        destdir = str(Path(raw_destdir).resolve())
        prefix = os.path.normpath(raw_prefix)
        return (prefix, destdir)
    return (str(Path(raw_prefix).resolve()), "")


def normalize_build_dir(raw_build_dir: str) -> str:
    return str(Path(raw_build_dir).resolve())


def parse_manifest_store(store_path: Path) -> list[dict[str, object]]:
    if not store_path.is_file():
        return []
    records: list[dict[str, object]] = []
    current: dict[str, object] | None = None
    in_manifest = False
    for line in store_path.read_text(encoding="utf-8").splitlines():
        if line == RECORD_HEADER:
            current = {"build_dir": "", "prefix": "", "destdir": "", "paths": []}
            in_manifest = False
            continue
        if current is None:
            continue
        if not in_manifest:
            if line == BEGIN_MANIFEST:
                in_manifest = True
            elif line.startswith("BUILD_DIR="):
                current["build_dir"] = line[len("BUILD_DIR=") :]
            elif line.startswith("PREFIX="):
                current["prefix"] = line[len("PREFIX=") :]
            elif line.startswith("DESTDIR="):
                current["destdir"] = line[len("DESTDIR=") :]
        else:
            if line == END_MANIFEST:
                records.append(current)
                current = None
                in_manifest = False
            elif line.startswith("PATH="):
                path_val = line[len("PATH=") :]
                if path_val:
                    current["paths"].append(path_val)
    return records


def select_store_path(
    build_dir: str, build_root: str, explicit_build_dir: bool
) -> Path:
    root_path = Path(build_root)
    if not explicit_build_dir and root_path.is_dir():
        return root_path / ".cmake-utils-install-manifests"
    return Path(build_dir) / ".cmake-utils-install-manifests"


def record_manifest(
    store_path: Path,
    build_dir: str,
    prefix: str,
    destdir: str,
    manifest_path: Path,
) -> int:
    if not manifest_path.is_file():
        return 0
    lines = [
        line
        for line in manifest_path.read_text(encoding="utf-8").splitlines()
        if line
    ]
    store_path.parent.mkdir(parents=True, exist_ok=True)
    with store_path.open("a", encoding="utf-8", newline="\n") as fh:
        fh.write(f"{RECORD_HEADER}\n")
        fh.write(f"BUILD_DIR={build_dir}\n")
        fh.write(f"PREFIX={prefix}\n")
        fh.write(f"DESTDIR={destdir}\n")
        fh.write(f"{BEGIN_MANIFEST}\n")
        for path in lines:
            fh.write(f"PATH={path}\n")
        fh.write(f"{END_MANIFEST}\n")
    return 0


def resolve_preserved_manifest(
    store_paths: list[Path],
    build_dir: str,
    prefix: str,
    destdir: str,
    explicit_mode: bool,
) -> list[str] | None:
    want_target = normalize_target(prefix, destdir)
    want_build_dir = normalize_build_dir(build_dir)
    unique_existing: list[Path] = []
    seen: set[Path] = set()
    for store_path in store_paths:
        if not store_path.is_file():
            continue
        resolved_store = store_path.resolve()
        if resolved_store in seen:
            continue
        seen.add(resolved_store)
        unique_existing.append(store_path)
    unique_existing.sort(key=lambda p: p.stat().st_mtime_ns)

    matched: list[str] | None = None
    for store_path in unique_existing:
        for rec in parse_manifest_store(store_path):
            rec_target = normalize_target(str(rec["prefix"]), str(rec["destdir"]))
            if rec_target != want_target:
                continue
            if explicit_mode:
                rec_build_dir = normalize_build_dir(str(rec["build_dir"]))
                if rec_build_dir != want_build_dir:
                    continue
            matched = list(rec["paths"])
    return matched


def run_uninstall(
    uninstall_script: str,
    build_dir: str,
    build_root: str,
    prefix: str,
    destdir: str,
    explicit_mode: bool,
) -> int:
    store_paths = [
        Path(build_root) / ".cmake-utils-install-manifests",
        Path(build_dir) / ".cmake-utils-install-manifests",
    ]
    preserved = resolve_preserved_manifest(
        store_paths=store_paths,
        build_dir=build_dir,
        prefix=prefix,
        destdir=destdir,
        explicit_mode=explicit_mode,
    )

    def invoke(effective_build_dir: str) -> int:
        cmd = [
            sys.executable,
            uninstall_script,
            "--build-dir",
            effective_build_dir,
            "--prefix",
            prefix,
        ]
        if destdir:
            cmd.extend(["--destdir", destdir])
        return subprocess.run(cmd, check=False).returncode

    if preserved is None:
        return invoke(build_dir)

    with tempfile.TemporaryDirectory(prefix="cmake-utils-manifest-") as tmpdir:
        manifest_file = Path(tmpdir) / "install_manifest.txt"
        content = "".join(f"{line}\n" for line in preserved)
        manifest_file.write_text(content, encoding="utf-8")
        return invoke(tmpdir)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)

    rec = sub.add_parser("record", help="Preserve an install manifest record")
    rec.add_argument("--store", default="")
    rec.add_argument("--build-dir", required=True)
    rec.add_argument("--build-root", default="")
    rec.add_argument("--explicit-build-dir", default="0")
    rec.add_argument("--prefix", required=True)
    rec.add_argument("--destdir", default="")
    rec.add_argument("--manifest", required=True)

    uninst = sub.add_parser(
        "uninstall", help="Resolve preserved manifest and invoke uninstall script"
    )
    uninst.add_argument("--uninstall-script", required=True)
    uninst.add_argument("--build-dir", required=True)
    uninst.add_argument("--build-root", required=True)
    uninst.add_argument("--prefix", required=True)
    uninst.add_argument("--destdir", default="")
    uninst.add_argument("--explicit-mode", default="0")

    args = parser.parse_args(argv)
    if args.command == "record":
        store_path = (
            Path(args.store)
            if args.store
            else select_store_path(
                args.build_dir,
                args.build_root or args.build_dir,
                args.explicit_build_dir == "1",
            )
        )
        return record_manifest(
            store_path=store_path,
            build_dir=args.build_dir,
            prefix=args.prefix,
            destdir=args.destdir,
            manifest_path=Path(args.manifest),
        )
    return run_uninstall(
        uninstall_script=args.uninstall_script,
        build_dir=args.build_dir,
        build_root=args.build_root,
        prefix=args.prefix,
        destdir=args.destdir,
        explicit_mode=args.explicit_mode == "1",
    )


if __name__ == "__main__":
    raise SystemExit(main())
