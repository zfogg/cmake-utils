#!/usr/bin/env python3
"""End-to-end tests for make/cmake.mk and make/uninstall.py."""

import importlib.util
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest

CMAKE_UTILS_ROOT = Path(__file__).resolve().parent.parent
CMAKE_MK = CMAKE_UTILS_ROOT / "make" / "cmake.mk"
UNINSTALL_PY = CMAKE_UTILS_ROOT / "make" / "uninstall.py"
MAKE = shutil.which("make")


def write_sample_project(root: Path, layout: str = "flat") -> None:
    (root / "CMakeLists.txt").write_text(
        """cmake_minimum_required(VERSION 3.20)
project(sample VERSION 1.2.3 LANGUAGES C)
include(GNUInstallDirs)
add_library(sample_static STATIC sample.c)
set_target_properties(sample_static PROPERTIES OUTPUT_NAME sample)
add_library(sample_shared SHARED sample.c)
set_target_properties(sample_shared PROPERTIES OUTPUT_NAME sample VERSION 1.2.3 SOVERSION 1)
add_executable(sample-cli main.c)
target_link_libraries(sample-cli PRIVATE sample_static)
install(TARGETS sample_static sample_shared
  ARCHIVE DESTINATION ${CMAKE_INSTALL_LIBDIR}
  LIBRARY DESTINATION ${CMAKE_INSTALL_LIBDIR}
  RUNTIME DESTINATION ${CMAKE_INSTALL_BINDIR})
install(TARGETS sample-cli RUNTIME DESTINATION ${CMAKE_INSTALL_BINDIR})
install(FILES sample.h DESTINATION ${CMAKE_INSTALL_INCLUDEDIR})
""",
        encoding="utf-8",
    )
    (root / "sample.h").write_text("int sample_value(void);\n", encoding="utf-8")
    (root / "sample.c").write_text(
        '#include "sample.h"\nint sample_value(void) { return 42; }\n',
        encoding="utf-8",
    )
    (root / "main.c").write_text(
        '#include "sample.h"\nint main(void) { return sample_value() == 42 ? 0 : 1; }\n',
        encoding="utf-8",
    )
    (root / "Makefile").write_text(
        f"""CMAKE_UTILS_BUILD_DIR_LAYOUT := {layout}
include {CMAKE_MK}

.PHONY: print-vars
print-vars:
\t@echo "DEBUG=$(DEBUG)"
\t@echo "RELEASE=$(RELEASE)"
\t@echo "BUILD_TYPE=$(BUILD_TYPE)"
\t@echo "BUILD_DIR=$(BUILD_DIR)"
\t@echo "PREFIX=$(PREFIX)"
\t@echo "DESTDIR=$(DESTDIR)"
""",
        encoding="utf-8",
    )


def run_make(cwd: Path, *args, env=None, check=True):
    merged_env = os.environ.copy()
    for key in (
        "PREFIX",
        "prefix",
        "CMAKE_INSTALL_PREFIX",
        "DESTDIR",
        "DEBUG",
        "RELEASE",
        "BUILD_TYPE",
        "CMAKE_BUILD_TYPE",
        "SUDO_USER",
        "SUDO_UID",
        "SUDO_GID",
        "DOAS_USER",
        "UNAME_S",
        "UNAME_M",
        "HOMEBREW_PREFIX_CANDIDATE",
    ):
        merged_env.pop(key, None)
    if env:
        merged_env.update(env)
    return subprocess.run(
        [MAKE, *args],
        cwd=cwd,
        env=merged_env,
        text=True,
        capture_output=True,
        check=check,
    )


def parse_vars(output: str) -> dict[str, str]:
    result = {}
    for line in output.splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            result[k.strip()] = v.strip()
    return result


@unittest.skipUnless(
    MAKE and os.name != "nt", "POSIX make tests require GNU Make on Unix"
)
class CMakeMakefileTests(unittest.TestCase):
    def test_debug_release_flags_and_conflicts(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            write_sample_project(root)

            # Default is Release
            v = parse_vars(run_make(root, "print-vars").stdout)
            self.assertEqual(v["BUILD_TYPE"], "Release")
            self.assertEqual(v["DEBUG"], "0")
            self.assertEqual(v["RELEASE"], "1")

            # Valid single and consistent flags
            for args, expected_type in (
                (["DEBUG=1"], "Debug"),
                (["DEBUG=0"], "Release"),
                (["RELEASE=1"], "Release"),
                (["RELEASE=0"], "Debug"),
                (["DEBUG=1", "RELEASE=0"], "Debug"),
                (["DEBUG=0", "RELEASE=1"], "Release"),
            ):
                with self.subTest(args=args):
                    v = parse_vars(run_make(root, "print-vars", *args).stdout)
                    self.assertEqual(v["BUILD_TYPE"], expected_type)

            # Conflicting and invalid flags must fail
            for bad in (
                ["DEBUG=1", "RELEASE=1"],
                ["DEBUG=0", "RELEASE=0"],
                ["DEBUG=2"],
                ["RELEASE=true"],
            ):
                with self.subTest(bad=bad):
                    res = run_make(root, "print-vars", *bad, check=False)
                    self.assertNotEqual(res.returncode, 0)

    def test_prefix_resolution_rules(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            write_sample_project(root)

            # Non-sudo Linux -> $HOME/.local
            v = parse_vars(
                run_make(
                    root, "print-vars", "UNAME_S=Linux", env={"HOME": "/home/alice"}
                ).stdout
            )
            self.assertEqual(v["PREFIX"], "/home/alice/.local")

            # Sudo Linux -> /usr
            v = parse_vars(
                run_make(
                    root, "print-vars", "UNAME_S=Linux", env={"SUDO_USER": "alice"}
                ).stdout
            )
            self.assertEqual(v["PREFIX"], "/usr")

            # Sudo macOS ARM -> /opt/homebrew
            hb = root / "opt-homebrew"
            hb.mkdir()
            v = parse_vars(
                run_make(
                    root,
                    "print-vars",
                    "UNAME_S=Darwin",
                    "UNAME_M=arm64",
                    f"HOMEBREW_PREFIX_CANDIDATE={hb}",
                    env={"SUDO_USER": "alice"},
                ).stdout
            )
            self.assertEqual(v["PREFIX"], str(hb))

            # Sudo macOS Intel -> /usr/local
            missing = root / "no-homebrew"
            v = parse_vars(
                run_make(
                    root,
                    "print-vars",
                    "UNAME_S=Darwin",
                    "UNAME_M=x86_64",
                    f"HOMEBREW_PREFIX_CANDIDATE={missing}",
                    env={"SUDO_USER": "alice"},
                ).stdout
            )
            self.assertEqual(v["PREFIX"], "/usr/local")

            # Windows requires PREFIX on install
            win = run_make(root, "install", "UNAME_S=Windows_NT", check=False)
            self.assertNotEqual(win.returncode, 0)
            self.assertIn("PREFIX is required on Windows", win.stderr)

            # Windows rejects DESTDIR staging on install and uninstall
            for target in ("install", "uninstall"):
                with self.subTest(target=target):
                    win_staged = run_make(
                        root,
                        target,
                        "UNAME_S=Windows_NT",
                        "PREFIX=C:/install",
                        "DESTDIR=C:/stage",
                        check=False,
                    )
                    self.assertNotEqual(win_staged.returncode, 0)
                    self.assertIn(
                        "DESTDIR staging is not supported on Windows",
                        win_staged.stderr,
                    )

    def test_real_build_install_uninstall_with_and_without_destdir(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            write_sample_project(root)

            # Bare `make` aliases `make build`
            run_make(root)
            self.assertTrue((root / "build" / "CMakeCache.txt").is_file())

            # 1) Install with fake PREFIX (no DESTDIR)
            prefix = root / "fake-prefix"
            res = run_make(root, "install", f"PREFIX={prefix}")
            self.assertIn(f"Install prefix: {prefix}", res.stdout)
            self.assertNotIn("Staging DESTDIR:", res.stdout)
            self.assertIn(str(prefix / "bin" / "sample-cli"), res.stdout)
            self.assertTrue((prefix / "bin" / "sample-cli").is_file())
            self.assertTrue((prefix / "include" / "sample.h").is_file())

            # Uninstall without DESTDIR
            run_make(root, "uninstall", f"PREFIX={prefix}")
            self.assertFalse((prefix / "bin" / "sample-cli").exists())

            # 2) Install with fake PREFIX + DESTDIR (simulating sudo fakeroot install)
            destdir = root / "stage"
            res_staged = run_make(
                root,
                "install",
                "PREFIX=/usr",
                f"DESTDIR={destdir}",
                env={"SUDO_USER": "alice"},
            )
            self.assertIn("Install prefix: /usr", res_staged.stdout)
            self.assertIn(f"Staging DESTDIR: {destdir}", res_staged.stdout)
            self.assertIn(str(destdir / "usr" / "bin" / "sample-cli"), res_staged.stdout)
            self.assertTrue((destdir / "usr" / "bin" / "sample-cli").is_file())
            self.assertTrue((destdir / "usr" / "include" / "sample.h").is_file())

            # Uninstall with DESTDIR
            run_make(root, "uninstall", "PREFIX=/usr", f"DESTDIR={destdir}")
            self.assertFalse((destdir / "usr" / "bin" / "sample-cli").exists())

            # 3) Switching build mode from Release to Debug reconfigures automatically
            res_debug = run_make(root, "build", "DEBUG=1")
            cache_text = (root / "build" / "CMakeCache.txt").read_text(encoding="utf-8")
            self.assertIn("CMAKE_BUILD_TYPE:STRING=Debug", cache_text)

    def test_sudo_install_skips_rebuild_and_uses_cached_cmake(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            write_sample_project(root)
            build_dir = root / "build"
            build_dir.mkdir()
            (build_dir / "cmake_install.cmake").write_text("# stub\n", encoding="utf-8")
            (build_dir / "install_manifest.txt").write_text(
                "/usr/bin/sample-cli\n/usr/lib/libsample.so.1.2.3\n",
                encoding="utf-8",
            )
            log_file = root / "cmake.log"
            fake_cmake = root / "custom-cmake"
            fake_cmake.write_text(
                f'#!/bin/sh\nprintf "%s|%s\\n" "${{DESTDIR:-}}" "$*" >> "{log_file}"\n',
                encoding="utf-8",
            )
            fake_cmake.chmod(fake_cmake.stat().st_mode | stat.S_IXUSR)
            (build_dir / "CMakeCache.txt").write_text(
                f"CMAKE_COMMAND:INTERNAL={fake_cmake}\n", encoding="utf-8"
            )

            minimal_bin = root / "minimal-bin"
            minimal_bin.mkdir()
            for tool in ("sh", "env", "sed", "head", "id", "printf"):
                found = shutil.which(tool)
                if found:
                    (minimal_bin / tool).symlink_to(found)

            res = run_make(
                root,
                "install",
                "DESTDIR=/tmp/stage",
                env={"SUDO_USER": "alice", "PATH": str(minimal_bin)},
            )
            self.assertEqual(res.returncode, 0, res.stderr)
            self.assertEqual(
                log_file.read_text(encoding="utf-8").splitlines(),
                ["/tmp/stage|--install build --prefix /usr"],
            )
            self.assertIn("Install prefix: /usr", res.stdout)
            self.assertIn("Staging DESTDIR: /tmp/stage", res.stdout)
            self.assertIn("/tmp/stage/usr/bin/sample-cli", res.stdout)
            self.assertIn("/tmp/stage/usr/lib/libsample.so.1.2.3", res.stdout)


def load_uninstall_module(script: Path):
    prev_dont_write = sys.dont_write_bytecode
    sys.dont_write_bytecode = True
    try:
        spec = importlib.util.spec_from_file_location("cmake_utils_uninstall", script)
        assert spec is not None and spec.loader is not None
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        return module
    finally:
        sys.dont_write_bytecode = prev_dont_write


class UninstallScriptTests(unittest.TestCase):
    def run_uninstall(self, *args, check=True):
        return subprocess.run(
            [sys.executable, str(UNINSTALL_PY), *args],
            check=check,
            capture_output=True,
            text=True,
        )

    def test_direct_prefix_uninstall_and_outside_rejection(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            build_dir = root / "build"
            build_dir.mkdir()

            # Direct prefix install/uninstall works on both Unix and Windows.
            prefix = root / "prefix"
            installed = prefix / "bin" / "sample-cli"
            installed.parent.mkdir(parents=True)
            installed.write_text("bin", encoding="utf-8")
            (build_dir / "install_manifest.txt").write_text(
                f"{installed}\n", encoding="utf-8"
            )
            self.run_uninstall(
                "--build-dir",
                str(build_dir),
                "--prefix",
                str(prefix),
            )
            self.assertFalse(installed.exists())

            # Path outside prefix must be rejected on direct-prefix uninstall.
            outside = root / "outside" / "should-stay"
            outside.parent.mkdir(parents=True)
            outside.write_text("keep", encoding="utf-8")
            (build_dir / "install_manifest.txt").write_text(
                f"{outside}\n", encoding="utf-8"
            )
            failed = self.run_uninstall(
                "--build-dir",
                str(build_dir),
                "--prefix",
                str(prefix),
                check=False,
            )
            self.assertNotEqual(failed.returncode, 0)
            self.assertIn("Refusing to remove a path outside", failed.stderr)
            self.assertTrue(outside.exists())

            # Non-absolute manifest entries must be rejected.
            (build_dir / "install_manifest.txt").write_text(
                "bin/sample-cli\n", encoding="utf-8"
            )
            non_abs = self.run_uninstall(
                "--build-dir",
                str(build_dir),
                "--prefix",
                str(prefix),
                check=False,
            )
            self.assertNotEqual(non_abs.returncode, 0)
            self.assertIn("Refusing to remove a non-absolute path", non_abs.stderr)

    @unittest.skipIf(os.name == "nt", "DESTDIR staging is Unix-only")
    def test_unix_destdir_uninstall_and_outside_rejection(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            build_dir = root / "build"
            build_dir.mkdir()

            destdir = root / "stage"
            staged_file = destdir / "usr" / "local" / "bin" / "sample-cli"
            staged_file.parent.mkdir(parents=True)
            staged_file.write_text("bin", encoding="utf-8")
            (build_dir / "install_manifest.txt").write_text(
                "/usr/local/bin/sample-cli\n", encoding="utf-8"
            )
            self.run_uninstall(
                "--build-dir",
                str(build_dir),
                "--prefix",
                "/usr/local",
                "--destdir",
                str(destdir),
            )
            self.assertFalse(staged_file.exists())

            outside = destdir / "etc" / "should-stay"
            outside.parent.mkdir(parents=True)
            outside.write_text("keep", encoding="utf-8")
            (build_dir / "install_manifest.txt").write_text(
                "/etc/should-stay\n", encoding="utf-8"
            )
            failed = self.run_uninstall(
                "--build-dir",
                str(build_dir),
                "--prefix",
                "/usr/local",
                "--destdir",
                str(destdir),
                check=False,
            )
            self.assertNotEqual(failed.returncode, 0)
            self.assertIn("Refusing to remove a path outside", failed.stderr)
            self.assertTrue(outside.exists())

            rel_failed = self.run_uninstall(
                "--build-dir",
                str(build_dir),
                "--prefix",
                "usr/local",
                "--destdir",
                str(destdir),
                check=False,
            )
            self.assertNotEqual(rel_failed.returncode, 0)
            self.assertIn(
                "PREFIX must be absolute when DESTDIR is set", rel_failed.stderr
            )

    def test_windows_destdir_staging_is_rejected(self):
        module = load_uninstall_module(UNINSTALL_PY)
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            build_dir = root / "build"
            build_dir.mkdir()
            prefix = root / "prefix"
            destdir = root / "stage"
            staged_file = destdir / "usr" / "local" / "bin" / "sample-cli"
            staged_file.parent.mkdir(parents=True)
            staged_file.write_text("bin", encoding="utf-8")
            (build_dir / "install_manifest.txt").write_text(
                f"{prefix / 'bin' / 'sample-cli'}\n", encoding="utf-8"
            )

            for prefix_arg in (str(prefix), "/usr/local"):
                with self.subTest(mode="module", prefix=prefix_arg):
                    with self.assertRaises(SystemExit) as ctx:
                        module.uninstall(
                            build_dir,
                            prefix_arg,
                            str(destdir),
                            is_windows=True,
                        )
                    self.assertIn(
                        "DESTDIR staging is not supported on Windows",
                        str(ctx.exception),
                    )
                    self.assertTrue(staged_file.exists())

                if os.name == "nt":
                    with self.subTest(mode="cli", prefix=prefix_arg):
                        failed = self.run_uninstall(
                            "--build-dir",
                            str(build_dir),
                            "--prefix",
                            prefix_arg,
                            "--destdir",
                            str(destdir),
                            check=False,
                        )
                        self.assertNotEqual(failed.returncode, 0)
                        self.assertIn(
                            "DESTDIR staging is not supported on Windows",
                            failed.stderr,
                        )
                        self.assertTrue(staged_file.exists())


if __name__ == "__main__":
    unittest.main()
