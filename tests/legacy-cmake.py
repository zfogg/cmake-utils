#!/usr/bin/env python3
"""Check that pre-3.20 CMake retains a working ordinary cache launcher."""
import os
from pathlib import Path
import shutil
import socket
import subprocess
import tempfile


def run(*args, env):
    result = subprocess.run([str(x) for x in args], env=env, text=True,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if result.returncode:
        raise RuntimeError(f"{args}:\n{result.stdout}")
    return result.stdout


def main():
    cmake = os.environ.get("TEST_CMAKE", "cmake")
    sccache = shutil.which("sccache")
    module = Path(__file__).resolve().parent.parent
    with tempfile.TemporaryDirectory(prefix="cmake-utils old ") as tmp:
        root = Path(tmp)
        env = os.environ.copy()
        for key in list(env):
            if key.upper().startswith("SCCACHE_"):
                del env[key]
        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0))
            port = sock.getsockname()[1]
        (root / "config.toml").write_text("")
        env.update(SCCACHE_DIR=str(root / "cache"), SCCACHE_CONF=str(root / "config.toml"),
                   SCCACHE_SERVER_PORT=str(port), SCCACHE_IDLE_TIMEOUT="0")
        (root / "main.c").write_text('int main(void) { return 0; }\n')
        (root / "CMakeLists.txt").write_text('''cmake_minimum_required(VERSION 3.17)
project(old_cmake C)
include("${MODULE}/CacheLauncher.cmake")
cmake_utils_configure_cache_launcher()
add_executable(example main.c)
''')
        started = False
        try:
            startup = run(sccache, "--start-server", env=env)
            if "already" in startup.lower():
                raise RuntimeError(f"Private server port already in use: {startup}")
            started = True
            run(cmake, "-S", root, "-B", root / "build", "-G", "Ninja",
                "-DCMAKE_BUILD_TYPE=Release", f"-DMODULE={module}",
                f"-DCMAKE_UTILS_SCCACHE_EXECUTABLE={sccache}",
                "-DUSE_SCCACHE_THINLTO=OFF", env=env)
            cache = (root / "build" / "CMakeCache.txt").read_text()
            line = next(x for x in cache.splitlines() if x.startswith("CMAKE_C_COMPILER_LAUNCHER:"))
            assert "cmake-utils-sccache-env.cmake" not in line, line
            run(cmake, "--build", root / "build", env=env)
            exe = root / "build" / ("example.exe" if os.name == "nt" else "example")
            run(exe, env=env)
            print(f"legacy CMake launcher built and ran: {cmake}")
        finally:
            if started:
                run(sccache, "--stop-server", env=env)


if __name__ == "__main__":
    main()
