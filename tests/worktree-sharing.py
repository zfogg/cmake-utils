#!/usr/bin/env python3
"""Integration test using a private sccache server and real Git worktrees.

Run with Python 3, Git, CMake, Ninja, a C compiler, and sccache >= 0.21.
The server port, config, and cache directory are unique to this invocation.
"""
import json
from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
import shutil
import socket
import statistics
import subprocess
import sys
import tempfile
import time


MODULE = Path(__file__).resolve().parent.parent


def run(*args, cwd=None, env=None):
    p = subprocess.run([str(a) for a in args], cwd=cwd, env=env,
                       text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if p.returncode:
        raise RuntimeError(f"{args} failed ({p.returncode}):\n{p.stdout}")
    return p.stdout


def count(stats, group):
    return sum(stats["stats"][group].get("counts", {}).values())


def main():
    sccache = shutil.which("sccache")
    if not sccache:
        raise RuntimeError("sccache not found")
    with tempfile.TemporaryDirectory(prefix="cmake-utils test ") as tmp:
        root = Path(tmp)
        env = os.environ.copy()
        env.update(GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1")
        # Prevent an inherited remote backend or socket from touching a user's
        # cache/server. The port belongs only to this test's private server.
        for key in list(env):
            if key.upper().startswith("SCCACHE_"):
                del env[key]
        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0))
            port = sock.getsockname()[1]
        config = root / "sccache.toml"
        config.write_text("", encoding="utf-8")
        generator = env.get("CMAKE_UTILS_TEST_GENERATOR", "Ninja")
        env.update(SCCACHE_DIR=str(root / "cache"), SCCACHE_CONF=str(config),
                   SCCACHE_SERVER_PORT=str(port), SCCACHE_IDLE_TIMEOUT="0")
        repo, b, c = (root / x for x in ("worktree a", "worktree b", "worktree c"))
        sub = root / "submodule origin"
        sub.mkdir()
        run("git", "init", cwd=sub, env=env)
        run("git", "config", "user.name", "Test", cwd=sub, env=env)
        run("git", "config", "user.email", "test@example.invalid", cwd=sub, env=env)
        (sub / "subvalue.h").write_text('#define SUBVALUE 0\n')
        run("git", "add", ".", cwd=sub, env=env)
        run("git", "commit", "-m", "submodule fixture", cwd=sub, env=env)
        repo.mkdir()
        run("git", "init", cwd=repo, env=env)
        run("git", "config", "user.name", "Test", cwd=repo, env=env)
        run("git", "config", "user.email", "test@example.invalid", cwd=repo, env=env)
        (repo / "high").mkdir()
        (repo / "high" / ".gitkeep").write_text("")
        (repo / "low").mkdir()
        run("git", "-c", "protocol.file.allow=always", "submodule", "add", sub,
            "deps/sub", cwd=repo, env=env)
        (repo / "low" / "choice.h").write_text('#define VALUE 1\n')
        (repo / "generated.h.in").write_text('#define GENERATED 0\n')
        (repo / "main.c").write_text('#include <stdio.h>\n#include "choice.h"\n#include "subvalue.h"\n#include "generated.h"\nint main(void) { printf("%d\\n", VALUE + SUBVALUE + GENERATED); return 0; }\n')
        (repo / "path.c").write_text('#include <stdio.h>\nint main(void) { puts(__FILE__); return 0; }\n')
        (repo / "generated.c.in").write_text('#include <stdio.h>\nint main(void) { puts(__FILE__); return 0; }\n')
        (repo / "CMakeLists.txt").write_text('''cmake_minimum_required(VERSION 3.20)
project(cache_test C)
include("${MODULE}/CacheLauncher.cmake")
cmake_utils_configure_cache_launcher()
configure_file(generated.h.in generated.h COPYONLY)
configure_file(generated.c.in generated.c COPYONLY)
add_executable(cache_test main.c)
add_executable(path_test EXCLUDE_FROM_ALL path.c)
add_executable(generated_path EXCLUDE_FROM_ALL "${CMAKE_BINARY_DIR}/generated.c")
target_include_directories(cache_test PRIVATE high low deps/sub "${CMAKE_BINARY_DIR}")
''')
        run("git", "add", ".", cwd=repo, env=env)
        run("git", "commit", "-m", "fixture", cwd=repo, env=env)
        run("git", "worktree", "add", "--detach", b, cwd=repo, env=env)
        run("git", "-c", "protocol.file.allow=always", "submodule", "update", "--init", cwd=b, env=env)

        def stats():
            return json.loads(run(sccache, "--show-stats", "--stats-format=json", env=env))

        def configure(tree):
            run("cmake", "-S", tree, "-B", tree / "build", "-G", generator,
                "-DCMAKE_BUILD_TYPE=Release", f"-DMODULE={MODULE}",
                f"-DCMAKE_UTILS_SCCACHE_EXECUTABLE={sccache}",
                "-DUSE_SCCACHE_THINLTO=OFF", env=env)

        def build(tree, expected, clean=False):
            if clean:
                run("cmake", "--build", tree / "build", "--target", "clean", env=env)
            run("cmake", "--build", tree / "build", env=env)
            exe = tree / "build" / ("cache_test.exe" if os.name == "nt" else "cache_test")
            actual = run(exe, env=env).strip()
            assert actual == str(expected), (tree, expected, actual)

        started = False
        try:
            startup = run(sccache, "--start-server", env=env)
            if "already" in startup.lower():
                raise RuntimeError(f"Private server port was already in use: {startup}")
            started = True
            before = stats()
            configure(repo)
            build(repo, 1)
            a = stats()
            assert count(a, "cache_misses") > count(before, "cache_misses"), a
            configure(b)
            build(b, 1)
            after_b = stats()
            assert count(after_b, "cache_hits") > count(a, "cache_hits"), after_b
            (b / "low" / "choice.h").write_text('#define VALUE 2\n')
            build(b, 2)
            changed = stats()
            assert count(changed, "cache_misses") > count(after_b, "cache_misses"), changed
            (b / "low" / "choice.h").write_text('#define VALUE 1\n')
            build(b, 1)
            restored = stats()
            assert count(restored, "cache_hits") > count(changed, "cache_hits"), restored
            (b / "high" / "choice.h").write_text('#define VALUE 3\n')
            build(b, 3, clean=True)
            (b / "high" / "choice.h").unlink()
            build(b, 1, clean=True)
            (b / "deps" / "sub" / "subvalue.h").write_text('#define SUBVALUE 10\n')
            prior = stats()
            build(b, 11)
            assert count(stats(), "cache_misses") > count(prior, "cache_misses")
            (b / "deps" / "sub" / "subvalue.h").write_text('#define SUBVALUE 0\n')
            build(b, 1)
            (b / "generated.h.in").write_text('#define GENERATED 20\n')
            build(b, 21)
            (b / "generated.h.in").write_text('#define GENERATED 0\n')
            build(b, 1)
            build(repo, 1, clean=True)
            run("git", "worktree", "add", "--detach", c, cwd=repo, env=env)
            run("git", "-c", "protocol.file.allow=always", "submodule", "update", "--init", cwd=c, env=env)
            configure(c)
            previous = stats()
            build(c, 1)
            final = stats()
            assert count(final, "cache_hits") > count(previous, "cache_hits"), final
            with ThreadPoolExecutor(max_workers=2) as pool:
                futures = [pool.submit(build, tree, 1, True) for tree in (repo, b)]
                for future in futures:
                    future.result()
            aliases = [root / "alias a", root / "alias b"]
            try:
                for alias, tree in zip(aliases, (repo, b)):
                    alias.symlink_to(tree, target_is_directory=True)
            except OSError:
                aliases = []
                print("directory symlinks unavailable; skipping symlink build", flush=True)
            if aliases:
                for alias in aliases:
                    run("cmake", "-S", alias, "-B", alias / "symlink-build", "-G", generator,
                        "-DCMAKE_BUILD_TYPE=Release", f"-DMODULE={MODULE}",
                        f"-DCMAKE_UTILS_SCCACHE_EXECUTABLE={sccache}",
                        "-DUSE_SCCACHE_THINLTO=OFF", env=env)
                previous = stats()
                for alias in aliases:
                    run("cmake", "--build", alias / "symlink-build", env=env)
                    exe = alias / "symlink-build" / ("cache_test.exe" if os.name == "nt" else "cache_test")
                    assert run(exe, env=env).strip() == "1"
                assert count(stats(), "cache_hits") > count(previous, "cache_hits")
            release_paths = []
            for tree in (repo, b):
                run("cmake", "--build", tree / "build", "--target", "path_test", env=env)
                exe = tree / "build" / ("path_test.exe" if os.name == "nt" else "path_test")
                release_paths.append(run(exe, env=env).strip().replace("\\", "/"))
            if "worktree a" in release_paths[0]:
                assert "worktree b" in release_paths[1], release_paths
            else:
                # Some MSVC modes emit only the input filename for __FILE__.
                assert release_paths[0] == release_paths[1] and release_paths[0].endswith("path.c"), release_paths
            def path_build(tree, mapped):
                directory = tree / ("mapped-build" if mapped else "debug-build")
                source_arg = tree
                build_arg = directory
                if mapped and os.name == "nt":
                    # Exercise Windows' 8.3 spelling, which may differ from
                    # Git's and CMake's canonical spelling of the same root.
                    import ctypes
                    buffer = ctypes.create_unicode_buffer(32768)
                    if ctypes.windll.kernel32.GetShortPathNameW(str(tree), buffer, len(buffer)):
                        source_arg = Path(buffer.value)
                        build_arg = source_arg / "mapped-build"
                configuration = run("cmake", "-S", source_arg, "-B", build_arg, "-G", generator,
                    "-DCMAKE_BUILD_TYPE=Debug", f"-DMODULE={MODULE}",
                    f"-DCMAKE_UTILS_SCCACHE_EXECUTABLE={sccache}",
                    "-DUSE_SCCACHE_THINLTO=OFF",
                    f"-DUSE_SCCACHE_REPRODUCIBLE_PATHS={'ON' if mapped else 'OFF'}", env=env)
                if mapped:
                    print(configuration, flush=True)
                build_output = run("cmake", "--build", directory, "--target", "path_test", "--verbose", env=env)
                if mapped:
                    print(build_output, flush=True)
                    print((directory / "CMakeFiles" / "cmake-utils-sccache-env.cmake").read_text().splitlines()[3], flush=True)
                exe = directory / ("path_test.exe" if os.name == "nt" else "path_test")
                return run(exe, env=env).strip().replace("\\", "/")

            path_a = path_build(repo, False)
            path_b = path_build(b, False)
            if "worktree a" in path_a:
                assert path_a != path_b and "worktree b" in path_b, (path_a, path_b)
            else:
                assert path_a == path_b and path_a.endswith("path.c"), (path_a, path_b)
            mapped_a = path_build(repo, True)
            mapped_b = path_build(b, True)
            assert mapped_a == mapped_b and ("/cmake-utils/source1/" in mapped_a or
                                              (not Path(mapped_a).is_absolute() and mapped_a.endswith("path.c"))), (mapped_a, mapped_b)
            if os.name != "nt" and shutil.which("readelf"):
                obj = repo / "mapped-build" / "CMakeFiles" / "path_test.dir" / "path.c.o"
                dwarf = run("readelf", "--debug-dump=info", "--debug-dump=decodedline", obj, env=env)
                assert "/cmake-utils/" in dwarf and str(repo) not in dwarf, dwarf
            generated_paths = []
            for tree in (repo, b):
                directory = tree / "mapped-build"
                run("cmake", "--build", directory, "--target", "generated_path", env=env)
                exe = directory / ("generated_path.exe" if os.name == "nt" else "generated_path")
                generated_paths.append(run(exe, env=env).strip().replace("\\", "/"))
            assert generated_paths[0] == generated_paths[1], generated_paths
            assert "/cmake-utils/build/" in generated_paths[0] or not Path(generated_paths[0]).is_absolute(), generated_paths
            # Compare actual warm cache hits with and without the environment
            # launcher. Both use exactly the same compiler command and cache.
            compiler = shutil.which(env.get("CC", "cc"))
            if compiler and Path(compiler).name.lower() not in ("cl", "cl.exe", "clang-cl", "clang-cl.exe"):
                bench_env = env.copy()
                bench_env.update(SCCACHE_BASEDIRS=str(repo), SCCACHE_DIRECT="false", CARGO_INCREMENTAL="0")
                command = [sccache, compiler, "-c", str(repo / "main.c"),
                           "-I", str(repo / "high"), "-I", str(repo / "low"),
                           "-I", str(repo / "deps" / "sub"), "-I", str(repo / "build"),
                           "-o", str(root / "benchmark.o")]
                wrapper = ["cmake", "-DCMAKE_UTILS_SCCACHE_ACTIVE=1", "-DCMAKE_UTILS_SCCACHE_FRONTEND=1", "-P",
                           str(repo / "build" / "CMakeFiles" / "cmake-utils-sccache-env.cmake"), "--"]
                run(*command, env=bench_env)
                baseline = ["cmake", "-E", "env", f"SCCACHE_DIR={env['SCCACHE_DIR']}",
                            "CARGO_INCREMENTAL=0"]
                samples = {"direct": [], "previous_launcher": [], "launcher": []}
                before_benchmark = stats()
                for iteration in range(5):
                    for name, prefix in (("direct", []), ("previous_launcher", baseline), ("launcher", wrapper)):
                        # Do not replace the same file repeatedly on Windows:
                        # scanners and other processes can briefly hold it open.
                        command[-1] = str(root / f"benchmark-{name}-{iteration}.o")
                        start = time.perf_counter()
                        run(*prefix, *command, env=bench_env)
                        samples[name].append((time.perf_counter() - start) * 1000)
                assert count(stats(), "cache_hits") >= count(before_benchmark, "cache_hits") + 15
                print("warm-hit median milliseconds:",
                      {name: round(statistics.median(values), 1) for name, values in samples.items()})
            print("cold:", json.dumps(a["stats"]["cache_misses"]))
            print("second worktree:", json.dumps(after_b["stats"]["cache_hits"]))
            print("final:", json.dumps({k: final["stats"][k] for k in ("cache_hits", "cache_misses")}))
            # Explicit lists beat build-time environment values; without an
            # explicit list, even an empty build-time override is preserved.
            extra = root / "external build root"
            extra.mkdir()
            explicit = f"{c.as_posix()};{extra.as_posix()}"
            run("cmake", "-S", c, "-B", c / "build",
                f"-DCMAKE_UTILS_SCCACHE_BASEDIRS={explicit}", env=env)
            previous = stats()
            build(c, 1, clean=True)
            assert count(stats(), "cache_hits") > count(previous, "cache_hits")
            wrapper_file = c / "build" / "CMakeFiles" / "cmake-utils-sccache-env.cmake"
            override_env = env.copy()
            override_env.update(SCCACHE_BASEDIRS="runtime override", SCCACHE_DIRECT="true")
            probe = ["cmake", "-DCMAKE_UTILS_SCCACHE_ACTIVE=1", "-P", wrapper_file,
                     "--", sys.executable, "-c",
                     'import os,json;print(json.dumps([os.getenv("SCCACHE_BASEDIRS"),os.getenv("SCCACHE_DIRECT"),os.getenv("CARGO_INCREMENTAL")]))']
            values = json.loads(run(*probe, env=override_env))
            actual_roots = [os.path.normcase(os.path.realpath(x)) for x in values[0].split(os.pathsep)]
            expected_roots = [os.path.normcase(os.path.realpath(x)) for x in (c, extra)]
            assert actual_roots == expected_roots and values[1:] == ["false", "0"], values
            arguments = ["C:\\path with spaces\\", "semi;colon", "", "]==]"]
            argument_probe = ["cmake", "-DCMAKE_UTILS_SCCACHE_ACTIVE=1", "-P", wrapper_file,
                              "--", sys.executable, "-c", "import json,sys;print(json.dumps(sys.argv[1:]))",
                              *arguments]
            assert json.loads(run(*argument_probe, env=env)) == arguments
            configure_env = env.copy()
            configure_env["SCCACHE_BASEDIRS"] = extra.as_posix()
            run("cmake", "-S", c, "-B", c / "build", "-DCMAKE_UTILS_SCCACHE_BASEDIRS=", env=configure_env)
            assert json.loads(run(*probe, env=env))[0] == extra.as_posix()
            override_env["SCCACHE_BASEDIRS"] = ""
            assert json.loads(run(*probe, env=override_env))[0] == ""
            run("cmake", "-S", c, "-B", c / "build", "-DUSE_SCCACHE_WORKTREE_DIRECT_MODE=ON", env=env)
            assert json.loads(run(*probe, env=override_env))[1] == "true"
            run("cmake", "-S", c, "-B", c / "build", "-DUSE_SCCACHE_WORKTREE_DIRECT_MODE=OFF", env=env)
            if os.name != "nt":
                run("cmake", "-S", c, "-B", c / "build", "-DCMAKE_C_FLAGS=--coverage", env=env)
                cache = (c / "build" / "CMakeCache.txt").read_text()
                line = next(x for x in cache.splitlines() if x.startswith("CMAKE_C_COMPILER_LAUNCHER:"))
                assert "CMAKE_UTILS_SCCACHE_ACTIVE=0" in line, line
                run("cmake", "-S", c, "-B", c / "build", "-DCMAKE_C_FLAGS=", env=env)
            # Reconfiguration updates managed launchers, but never takes over
            # a launcher explicitly supplied by the caller.
            run("cmake", "-S", b, "-B", b / "build",
                "-DCMAKE_C_COMPILER_LAUNCHER=my-ccache-wrapper", env=env)
            cache = (b / "build" / "CMakeCache.txt").read_text()
            assert "CMAKE_C_COMPILER_LAUNCHER:UNINITIALIZED=my-ccache-wrapper" in cache or \
                   "CMAKE_C_COMPILER_LAUNCHER:STRING=my-ccache-wrapper" in cache
            run("cmake", "-S", b, "-B", b / "build", "-DUSE_SCCACHE_WORKTREE_SHARING=OFF", env=env)
            assert "my-ccache-wrapper" in (b / "build" / "CMakeCache.txt").read_text()
            run("cmake", "-S", c, "-B", c / "build", "-DUSE_SCCACHE_WORKTREE_SHARING=OFF", env=env)
            cache = (c / "build" / "CMakeCache.txt").read_text()
            line = next(x for x in cache.splitlines() if x.startswith("CMAKE_C_COMPILER_LAUNCHER:"))
            assert "cmake-utils-sccache-env.cmake" not in line, line
        finally:
            if started:
                run(sccache, "--stop-server", env=env)


if __name__ == "__main__":
    main()
