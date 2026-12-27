# cmake-utils

Reusable CMake utilities shared by zfogg projects.

## DependencyCache.cmake

Include after `project()` and use `DEPENDENCY_CACHE_DIR`,
`DEPENDENCY_CACHE_SRC_DIR`, and `DEPENDENCY_CACHE_BUILD_DIR` for the current
configuration. The default layout is `.cmake-cache/Debug/src/Windows-amd64-clang`
and `.cmake-cache/Debug/build/Windows-amd64-clang`. Set
`DEPENDENCY_CACHE_DIR_NAME` to change `.cmake-cache`, for example to
`.deps-cache`. Docker and WSL caches live under `docker/<distribution>` or
`wsl/<distribution>` before the build configuration; Ubuntu, Arch, Fedora,
and Debian names are normalized automatically. Set
`DEPENDENCY_CACHE_HOST_ENVIRONMENT` and `DEPENDENCY_CACHE_HOST_DISTRO` to
override detection. Target architecture comes from
the CMake toolchain. Emscripten uses `wasm32`; set
`DEPENDENCY_CACHE_SANITIZERS` when dependencies themselves are instrumented
and `DEPENDENCY_CACHE_MUSL` for musl targets. These add `-sanitizers` and
`-musl` to the platform name. The detected compiler (`clang`, `gcc`, or
`msvc`) is appended last; script-mode consumers with no compiler omit it.
iOS simulator builds use `iOS-simulator` to distinguish them from device
builds, which can otherwise have the same architecture and compiler.
Set `DEPENDENCY_CACHE_SOURCE_DIR`, `DEPENDENCY_CACHE_ROOT`, `DEPENDENCY_CACHE_DIR`,
`DEPENDENCY_CACHE_PLATFORM`, `DEPENDENCY_CACHE_SRC_DIR`, or
`DEPENDENCY_CACHE_BUILD_DIR` to override the defaults.

The directory layout does not establish binary compatibility by itself.
Consumers must also isolate or validate compiler, generator, toolchain,
sanitizer set and dependency options before reusing compiled artifacts.

Use `dependency_cache_declare(name ...)` followed by
`dependency_cache_makeavailable(name)` (or `dependency_cache_populate(name)`
for legacy populate-then-patch flows) to store completed FetchContent sources
under `DEPENDENCY_CACHE_SRC_DIR`. A declaration and patch-script fingerprint
prevents a second build directory from downloading the same source again;
different pins or patch scripts cause a fresh population.

When the root is needed before `project()`, set
`DEPENDENCY_CACHE_DEFER_TARGET_CONFIGURATION` to `ON` before including the
module, then call `cmake_utils_dependency_cache_configure()` after `project()`
has loaded the target toolchain and compiler.

## CacheLauncher.cmake

Include `CacheLauncher.cmake` after `project()` and call:

```cmake
include(${CMAKE_CURRENT_LIST_DIR}/deps/cmake-utils/CacheLauncher.cmake)
cmake_utils_configure_cache_launcher()
```

The utility prefers `sccache` when it is on `PATH`, falls back to `ccache`,
and otherwise leaves compiler launchers unset. On Windows, sccache uses
`%LOCALAPPDATA%\\Temp\\sccache`; on Unix it uses `$XDG_CACHE_HOME/sccache`
or `$HOME/.cache/sccache`. Set `SCCACHE_DIR` in the environment to override it.

### Worktree sharing

With CMake 3.20 or newer and sccache 0.21.0 or newer,
`USE_SCCACHE_WORKTREE_SHARING` defaults to
`ON`. At configure time, Git identifies the root of this checkout once; if
Git or repository metadata is unavailable the top-level CMake source
directory is used. Each build supplies its own `SCCACHE_BASEDIRS` to each
compiler invocation, so a worktree created after the server started works
without a server restart. Submodules keep their paths relative to that root.
No worktrees are enumerated. Earlier CMake versions and older or unrecognised
sccache versions keep the existing launcher behavior. Set
`USE_SCCACHE_WORKTREE_SHARING=OFF` to remove
the module's automatic settings on the next configuration.

An existing build tree configured by an older version of this module has no
launcher ownership marker, so its cached launcher is treated as user-owned.
To adopt the new launcher in that build tree, clear the relevant cached
`CMAKE_<LANG>_COMPILER_LAUNCHER` entries when reconfiguring, for example with
`cmake -U CMAKE_C_COMPILER_LAUNCHER -U CMAKE_CXX_COMPILER_LAUNCHER ...`.

For unusual layouts, set `CMAKE_UTILS_SCCACHE_BASEDIRS` to a CMake list of
existing absolute directories. For example:

```sh
cmake -S . -B /tmp/project-build -G Ninja \
  '-DCMAKE_UTILS_SCCACHE_BASEDIRS=/home/me/project;/tmp/project-build'
```

The source and build directories must have equivalent relative layouts in
each checkout. Adding a separate build root can improve hits for generated
files, but can also make unrelated files appear equivalent: only use roots
whose corresponding contents really are interchangeable. The module does
not automatically add external build roots. Filesystem roots, relative paths,
and paths that cannot be represented in the host's path list are rejected.
Paths are resolved through symlinks; when the source directory uses a symlink
to the repository root, its equivalent spelling is included as well. Windows
matches are case insensitive in sccache. Explicit CMake directories take
precedence over the environment.
Otherwise, an existing `SCCACHE_BASEDIRS` in the build environment, including
an empty value, wins over a configure-time environment value and the discovered
root, in that order. The per-compile value overrides
the server's TOML `basedirs` for that compilation. It does not change global
configuration or restart the server. Other environment settings, including
remote-cache settings and a build-time `SCCACHE_DIR`, are inherited.

Sharing forces `SCCACHE_DIRECT=false` by default. sccache's direct mode records
headers actually opened, not missing candidates earlier in the include search
path. A newly added or removed header, or a header shadowing another between
checkouts, can therefore return stale objects. `USE_SCCACHE_WORKTREE_DIRECT_MODE=ON`
is an explicit opt-in to that risk. This module does not relax header-content,
timestamp, time-macro, or system-header checks.

Cache-key normalization does not rewrite debug information, `__FILE__`,
coverage metadata, dependency files, or LLVM bitcode. A cache hit can otherwise
return a different checkout's `__FILE__` string even in Release. For unmapped
compilations the launcher runs a preprocessing safety check: if an expanded
path under a base directory or a source-location builtin appears in the
preprocessed code, it disables sharing for that compilation. It also falls
back to unshared caching if the compiler, command form, or preprocessing
cannot be checked safely. This adds a preprocessor invocation on a cache hit.
By default automatic sharing is disabled for Debug, Dev and RelWithDebInfo,
and when debug or coverage flags are detected. Target-specific flags that the
launcher cannot recognize may still require disabling sharing. An
empty `SCCACHE_BASEDIRS` is passed for those configurations, also overriding a
server-level value. To opt into changing compiler output paths, set
`USE_SCCACHE_REPRODUCIBLE_PATHS=ON`. Supported GCC, Clang, AppleClang, MSVC,
and clang-cl flags are probed before use; source and build paths are mapped
to `/cmake-utils/source1` and `/cmake-utils/build`. Coverage remains excluded
when coverage flags are detected. LLVM bitcode may still contain paths that
these flags do not map; cache hits on the frontend are needed for cross-tree
ThinLTO backend hits. With sccache 0.21.0, MSVC's `/pathmap` options can make
the invocation non-cacheable even though the compiler accepts the mapping.
For source debugging, configure GDB with
`set substitute-path /cmake-utils/source1 /actual/source/root` or LLDB with
`settings set target.source-map /cmake-utils/source1 /actual/source/root`.
When using multiple explicit roots, later roots use `source2`, `source3`, etc.

Compiler and linker launchers are supported by the Ninja and Makefile
generators. Other generators may ignore them. User-specified compiler
launchers are left alone. The module uses a small CMake environment launcher;
no additional installed runtime is required.

With sccache supporting `--dtlto` and matching Clang, LLD and llvm-ar 21 or
newer on supported ELF and Windows targets, the launcher enables ThinLTO and
routes backend compilations through sccache. An explicitly chosen CMake IPO
setting, compiler launcher, or non-LLD linker takes precedence. Set
`USE_SCCACHE_THINLTO=OFF` to disable this integration. musl and Apple targets
retain their existing settings. The build uses thin archives so backend jobs
can be cached across links; installed copies are converted to self-contained
archives. As with any IPO build, consumers need a compatible LLVM linker to
link installed LLVM bitcode. The link command itself is not cached. On CMake
3.27 and newer an environment-only linker launcher passes the sharing settings
to lld and its backend distributor. CMake 3.21–3.26 supports this for
single-configuration generators; CMake 3.20 uses a link command prefix for
those generators. Earlier multi-configuration generators do not receive the
same configuration-specific backend settings. Set `SCCACHE_DTLTO_JOBS` to
limit backend parallelism.

Run `cmake -DTEST_SCCACHE=/path/to/sccache -P tests/thinlto.cmake` with a
matching Clang toolchain to exercise a thin-archive build and an installed
consumer. On Windows, add `-DTEST_C=clang-cl -DTEST_CXX=clang-cl`.
Run `python tests/worktree-sharing.py` for the private-server Git worktree
integration test. It requires Git, Ninja, a working C compiler, and sccache
0.21.0 or later; it never stops the ordinary server or deletes its cache.

For MSVC, it configures embedded debug information (`/Z7`) so object files
remain cacheable. CMake 3.25 and newer use `CMAKE_MSVC_DEBUG_INFORMATION_FORMAT`
with policy CMP0141; older CMake versions replace `/Zi` in the debug flags.


## CxxApi.cmake

Use explicit export annotations in your library headers (for example with
CMake's `GenerateExportHeader`). Apply hidden visibility to each target that
compiles library sources, including any object libraries.

```cmake
include(deps/cmake-utils/CxxApi.cmake)
cmake_utils_set_explicit_api(my_library)
cmake_utils_assert_exports(my_library_exports
  TARGET my_library
  CONFIGURATIONS Release RelWithDebInfo
  REQUIRED my_library_open my_library_close
  FORBIDDEN my_library_private_helper)
add_dependencies(my_app my_library_exports)
```

The check reads the PE, ELF, or Mach-O dynamic export table. Pass exact export
names. For Mach-O, omit the leading object-format underscore. For ELF, omit
the symbol version suffix. The PE inspector requires `llvm-readobj` on PATH.
The Unix inspector uses the toolchain's `CMAKE_NM`.

An export failure leaves no success stamp. Rebuilding checks the library again
before a dependent application can link. Successful checks are reused until
the library, check script, or list of symbols changes. Omit `CONFIGURATIONS`
to check every configuration or pass `EXCLUDE_FROM_ALL` to run the check only
when explicitly requested or when a consumer depends on it.

## Unified toolchain setup (`Toolchain.cmake`)

For most C/C++ projects, include `Toolchain.cmake` and call two functions
around `project()`:

```cmake
include("${CMAKE_CURRENT_SOURCE_DIR}/deps/cmake-utils/Toolchain.cmake")
cmake_utils_toolchain_pre_project()
project(my_project VERSION 0.1.0 LANGUAGES C CXX)
cmake_utils_toolchain_post_project()
```

`cmake_utils_toolchain_pre_project()` selects OS-specific compiler and linker
defaults (top-level builds only unless `FORCE` is passed; optional
`LEGACY_LLD_OPTION <var>` preserves `*_PREFER_LLD=OFF` opt-outs).
`cmake_utils_toolchain_post_project()` configures compiler caching
(`sccache -> ccache -> none`), optionally probes LTO linker compatibility
(`ENABLE_LTO_PROBE` / `LTO_MIXED_LINK`), and registers a deferred
end-of-configure toolchain summary (`NO_SUMMARY` disables it).

## Compiler and linker selection

Include `build_system/Multiple.cmake` and call
`cmake_utils_select_build_system()` before the top-level `project()` call (or
use `Toolchain.cmake` above):

```cmake
include(deps/cmake-utils/build_system/Multiple.cmake)
cmake_utils_select_build_system()
project(my_project LANGUAGES C CXX)
```

With both `CMAKE_UTILS_COMPILER` and `CMAKE_UTILS_LINKER` set to `AUTO` (the
default), the first available complete compiler suite and compatible linker are
selected using OS-specific default orders:

- **Compiler order (`CMAKE_UTILS_BUILD_SYSTEM_ORDER`)** — `llvm -> gnu -> msvc`:
  - **Linux / macOS / other Unix**: `LLVM;GNU` (`clang -> gcc`)
  - **Windows / MSYS / CYGWIN**: `LLVM;GNU;MSVC` (`clang -> gcc -> cl.exe`)
- **Linker order (`CMAKE_UTILS_LINKER_ORDER`)** — `wild -> mold -> lld -> gold -> ld-prime -> ld64 -> ld -> link.exe`:
  - **Linux / other Unix**: `WILD;MOLD;LLVM;GOLD;MATCHING;LD;SYSTEM` (`wild -> mold -> lld -> gold -> bfd/ld`; `gold` automatically skips musl targets)
  - **macOS (`Darwin`)**: `MOLD;LLVM;LD_PRIME;LD64;LD;SYSTEM` (`ld64.mold -> ld64.lld -> Apple ld-prime -> Apple ld64 / ld-classic -> ld`)
  - **Windows / MSYS / CYGWIN**: `LLVM;LD;MSVC;SYSTEM` (`lld-link / ld.lld -> MinGW ld -> MSVC link.exe -> system`)

`wild` is used for native Linux ELF targets (Clang or GCC 16+, including
native-arch Linux musl triples); `mold` supports native Linux ELF (`ld.mold`,
Clang or GCC 12.1+) and macOS (`ld64.mold`); `gold` supports non-musl native
Linux ELF targets (`ld.gold`); `LD_PRIME` detects Xcode 15+ Apple `ld_prime`
and `LD64` selects Apple classic `ld64` (`APPLE_CLASSIC` / `-Wl,-ld_classic` on
Xcode 15+, or `SYSTEM` on older Xcode). Incompatible choices are skipped. Set
`CMAKE_UTILS_BUILD_SYSTEM_ORDER` or `CMAKE_UTILS_LINKER_ORDER` explicitly to
override these defaults. `cmake_utils_select_linker()` runs linker-only
selection for toolchains where the compiler is already fixed.

### Host tool linkers (`build_system/HostLinker.cmake`)

For host-side code generators and build tools (`ExternalProject_Add` or Cargo
host binaries like `recast` and `raplace`), include
`build_system/HostLinker.cmake`:

```cmake
include(deps/cmake-utils/build_system/HostLinker.cmake)
cmake_utils_host_linker_cmake_args(_host_linker_args)
# Pass ${_host_linker_args} to ExternalProject_Add(... CMAKE_ARGS ...)
```

`cmake_utils_host_linker(out_type out_flag out_path)` selects the fastest
available host linker (`WILD -> MOLD -> LLD -> GOLD -> SYSTEM` on Linux,
`MOLD -> LLD -> SYSTEM` on macOS, `LLD -> SYSTEM` on Windows) independently of
any target cross-compilation flags. `cmake_utils_host_cargo_linker_env()`
returns the `CARGO_TARGET_<TRIPLE>_LINKER` and `_RUSTFLAGS` values needed to
link host Rust tools with Clang and the selected fast linker.

### Effective linker introspection (`build_system/LinkerSummary.cmake`)

Include `build_system/LinkerSummary.cmake` after `project()` and
`cmake_utils_configure_cache_launcher()` to inspect the active linker and print
a concise toolchain summary (top-level builds only by default; pass `ALWAYS`
to log from subprojects):

```cmake
include(deps/cmake-utils/build_system/LinkerSummary.cmake)
cmake_utils_log_toolchain_summary()
```

`cmake_utils_resolve_effective_linker()` exports
`CMAKE_UTILS_EFFECTIVE_LINKER_{TYPE,NAME,EXECUTABLE,FLAG,VERSION}` and
`CMAKE_UTILS_IPO_SUMMARY`.

### LTO / ThinLTO and Apple Objective-C linker probes

When a project enables IPO/ThinLTO (for example in `Release` or
`RelWithDebInfo`), a linker that passes `--version` (such as Wild 0.11.0 or
mold without a linker plugin on mixed non-IPO targets) may still reject LLVM IR
bitcode objects at link time. Include `build_system/LtoLinker.cmake` after
`project()` to run a real LTO compile-and-link probe and automatically fall
back to a proven LTO-capable linker (such as `LLD` on Linux Clang or Apple `ld`
on macOS) while keeping fast linkers (`WILD`/`MOLD`) for non-LTO builds:

```cmake
include(deps/cmake-utils/build_system/LtoLinker.cmake)
cmake_utils_select_lto_linker(_lto_ok MIXED_LINK ALLOW_FALLBACK OUT_ERROR _lto_err)
```

For macOS projects that archive Objective-C Foundation objects into static
libraries, `build_system/AppleObjcLinker.cmake` provides
`cmake_utils_verify_macos_objc_linker()` to probe non-system Mach-O linkers and
fall back to Apple `ld` (`SYSTEM`) if stub symbols fail to link.

Select explicitly with `CMAKE_UTILS_COMPILER` and `CMAKE_UTILS_LINKER`, for
example `-DCMAKE_UTILS_COMPILER=GNU -DCMAKE_UTILS_LINKER=MOLD`. Linker values
include `WILD`, `MOLD`, `LLVM`, `GOLD`, `LD_PRIME`, `LD64`, `GNU`, `LD`,
`MSVC`, and `SYSTEM`; native CMake `CMAKE_LINKER_TYPE` also accepts supported
CMake linker types. `wild` requires `ld.wild`/`wild`, `mold` requires `ld.mold`
(Linux) or `ld64.mold` (macOS), and `gold` requires `ld.gold`. On CMake
3.29–4.3, `WILD` automatically populates `CMAKE_<LANG>_USING_LINKER_WILD`.
Compatible combinations depend on the platform and ABI.

Native `CMAKE_C_COMPILER`, `CMAKE_CXX_COMPILER`, `CC`, and `CXX` settings
take precedence over compiler selection. A specified `CMAKE_LINKER_TYPE`
takes precedence over the linker option. Toolchain files and IDE generator
toolset selections remain authoritative, and automatic linker selection is
skipped for toolchain files. Set a linker family explicitly if a toolchain
should use it. An initialized MSVC developer environment is required to
discover MSVC with command-line generators. Use a fresh build directory when
changing compilers; CMake caches its compiler choice.

Each family is implemented in its own module. To add a family to the ordered
list, provide `<family>.cmake` alongside `Multiple.cmake`, defining
`cmake_utils_probe_<family>` (three output variables for the C compiler, C++
compiler and linker executable) and `cmake_utils_linker_<family>` (two output
variables for the CMake linker type and the pre-3.29 driver flag). To add a
linker preference, also define `cmake_utils_probe_linker_<family>` returning
an available, compatible linker executable.

Run `cmake -P tests/build-system.cmake` from a scratch directory to exercise
selection, fallbacks and overrides with real Clang, LLD, GCC and Ninja. On
Windows, run it in an MSVC developer environment with those tools on PATH to
exercise MSVC as well. Project-specific dependencies and ABI requirements
still apply.

## make/cmake.mk

Reusable Neovim-style GNU Make driver for CMake projects (`make && sudo make install`).

Include it from a project's top-level `Makefile` after setting any optional overrides:

```makefile
CMAKE_UTILS_SOURCE_DIR ?= .
CMAKE_UTILS_BUILD_DIR_LAYOUT ?= flat        # or by-type -> build/$(BUILD_TYPE)
CMAKE_UTILS_DEFAULT_BUILD_TYPE ?= Release
include deps/cmake-utils/make/cmake.mk
```

Features:

- `make` aliases `make build` (`all: build`).
- `DEBUG=1|0` and `RELEASE=1|0` map to `Debug`/`Release` and reject invalid values or
  conflicting pairs (`DEBUG=1 RELEASE=1`, `DEBUG=0 RELEASE=0`).
- Prefix defaults:
  - Explicit `PREFIX`, `prefix`, `CMAKE_INSTALL_PREFIX`, or `-DCMAKE_INSTALL_PREFIX=...`
    always wins.
  - Windows requires an explicit `PREFIX` on `install` and `uninstall`.
  - Unix without `sudo`/`doas`/root defaults to `$(HOME)/.local`.
  - Unix with `sudo`/`doas`/root defaults to `/usr` on Linux/Unix, `/opt/homebrew` on
    Apple Silicon macOS, and `/usr/local` on Intel macOS.
- Full `DESTDIR` staging support on Unix for fakeroot and packaging installs (explicitly rejected on Windows, where CMake installs directly to `PREFIX`).
- `sudo make install` reuses the existing build and cached `CMAKE_COMMAND` without
  rebuilding as root, restores `install_manifest.txt` ownership to `SUDO_UID:SUDO_GID`,
  and preserves the exact manifest used for installation so flagless `sudo make uninstall`
  removes the installed files even after a `by-type` fallback install.
- Explicit `DEBUG`, `RELEASE`, `BUILD_TYPE`, and `CMAKE_BUILD_TYPE` settings are treated as
  explicit build modes and do not fall back to another build type on elevated install or
  uninstall.
- Prints `Install prefix`, optional `Staging DESTDIR`, and installed primary target paths
  (`.dll`, `.so`, `.a`, `.dylib`, `.lib`, executables) after installation.
- Provides `uninstall` via `make/uninstall.py` with `--prefix` and `--destdir` validation.
