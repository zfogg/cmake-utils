#!/usr/bin/env python3
"""Verify frontend and distributed ThinLTO backend sharing independently."""
import json
import os
from pathlib import Path
import shutil
import socket
import subprocess
import tempfile


def run(*args, cwd=None, env=None):
    p = subprocess.run([str(x) for x in args], cwd=cwd, env=env, text=True,
                       stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if p.returncode:
        raise RuntimeError(f"{args} failed ({p.returncode}):\n{p.stdout}")
    return p.stdout


def main():
    module = Path(__file__).resolve().parent.parent
    sccache = shutil.which("sccache")
    clang = shutil.which("clang")
    if not sccache or not clang:
        raise RuntimeError("sccache and a matching Clang/LLD/llvm-ar 21+ are required")
    with tempfile.TemporaryDirectory(prefix="cmake-utils thinlto ") as tmp:
        root = Path(tmp)
        env = os.environ.copy()
        for key in list(env):
            if key.upper().startswith("SCCACHE_"):
                del env[key]
        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0))
            port = sock.getsockname()[1]
        config = root / "sccache.toml"
        config.write_text("")
        env.update(SCCACHE_DIR=str(root / "cache"), SCCACHE_CONF=str(config),
                   SCCACHE_SERVER_PORT=str(port), SCCACHE_IDLE_TIMEOUT="0",
                   GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1")
        a, b = root / "tree a", root / "tree b"
        a.mkdir()
        run("git", "init", cwd=a, env=env)
        run("git", "config", "user.name", "Test", cwd=a, env=env)
        run("git", "config", "user.email", "test@example.invalid", cwd=a, env=env)
        (a / "lib.c").write_text("int calculate(int x) { return x + 1; }\n")
        (a / "main.c").write_text('#include <stdio.h>\nextern int calculate(int); int main(void) { printf("%d\\n", calculate(0)); return 0; }\n')
        (a / "CMakeLists.txt").write_text('''cmake_minimum_required(VERSION 3.20)
project(thinlto_test C)
include("${MODULE}/CacheLauncher.cmake")
cmake_utils_configure_cache_launcher()
if(NOT CMAKE_INTERPROCEDURAL_OPTIMIZATION)
  message(FATAL_ERROR "Distributed ThinLTO was not enabled")
endif()
add_library(example STATIC lib.c)
add_executable(example_app main.c)
target_link_libraries(example_app PRIVATE example)
install(TARGETS example ARCHIVE DESTINATION lib)
file(GENERATE OUTPUT "${CMAKE_BINARY_DIR}/archive-name.txt" CONTENT "$<TARGET_FILE_NAME:example>")
''')
        run("git", "add", ".", cwd=a, env=env)
        run("git", "commit", "-m", "fixture", cwd=a, env=env)
        run("git", "worktree", "add", "--detach", b, cwd=a, env=env)

        def stats():
            return json.loads(run(sccache, "--show-stats", "--stats-format=json", env=env))["stats"]

        def count(data, group, language):
            return data[group].get("counts", {}).get(language, 0)

        def build(tree, expected):
            run("cmake", "--build", tree / "build", env=env)
            exe = tree / "build" / ("example_app.exe" if os.name == "nt" else "example_app")
            assert run(exe, env=env).strip() == str(expected)
            return exe

        started = False
        try:
            startup = run(sccache, "--start-server", env=env)
            if "already" in startup.lower():
                raise RuntimeError(f"Private server port already in use: {startup}")
            started = True
            for tree in (a, b):
                run("cmake", "-S", tree, "-B", tree / "build", "-G", "Ninja",
                    "-DCMAKE_BUILD_TYPE=Release", f"-DMODULE={module}",
                    f"-DCMAKE_C_COMPILER={clang}",
                    f"-DCMAKE_UTILS_SCCACHE_EXECUTABLE={sccache}", env=env)
            build(a, 1)
            cold = stats()
            assert count(cold, "cache_misses", "C/C++") >= 2, cold
            assert count(cold, "cache_misses", "LLVM IR") >= 2, cold
            executable = build(b, 1)
            shared = stats()
            assert count(shared, "cache_hits", "C/C++") >= count(cold, "cache_hits", "C/C++") + 2, shared
            assert count(shared, "cache_hits", "LLVM IR") >= count(cold, "cache_hits", "LLVM IR") + 2, shared
            executable.unlink()
            build(b, 1)
            relinked = stats()
            assert count(relinked, "cache_hits", "LLVM IR") >= count(shared, "cache_hits", "LLVM IR") + 2, relinked
            (b / "lib.c").write_text("int calculate(int x) { return x + 2; }\n")
            build(b, 2)
            changed = stats()
            assert count(changed, "cache_misses", "LLVM IR") >= count(relinked, "cache_misses", "LLVM IR") + 2, changed
            prefix = root / "install"
            run("cmake", "--install", a / "build", "--prefix", prefix, env=env)
            archive_name = (a / "build" / "archive-name.txt").read_text().strip()
            archive = prefix / "lib" / archive_name
            assert archive.read_bytes()[:8] == b"!<arch>\n", "installed archive is not self-contained"
            consumer = root / "consumer"
            consumer.mkdir()
            (consumer / "CMakeLists.txt").write_text('''cmake_minimum_required(VERSION 3.20)
project(consumer C)
add_executable(consumer "${SOURCE}")
target_link_libraries(consumer PRIVATE "${ARCHIVE}")
target_link_options(consumer PRIVATE -fuse-ld=lld)
''')
            run("cmake", "-S", consumer, "-B", consumer / "build", "-G", "Ninja",
                f"-DCMAKE_C_COMPILER={clang}", f"-DSOURCE={a / 'main.c'}", f"-DARCHIVE={archive}", env=env)
            run("cmake", "--build", consumer / "build", env=env)
            assert run(consumer / "build" / "consumer", env=env).strip() == "1"
            print("cold:", json.dumps({k: cold[k] for k in ("cache_hits", "cache_misses")}))
            print("shared:", json.dumps({k: shared[k] for k in ("cache_hits", "cache_misses")}))
            print("relinked:", json.dumps({k: relinked[k] for k in ("cache_hits", "cache_misses")}))
            print("changed imported module:", json.dumps({k: changed[k] for k in ("cache_hits", "cache_misses")}))
        finally:
            if started:
                run(sccache, "--stop-server", env=env)


if __name__ == "__main__":
    main()
