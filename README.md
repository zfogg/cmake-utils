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

With sccache supporting `--dtlto` and matching Clang, LLD and llvm-ar 21 or
newer on supported ELF and Windows targets, the launcher enables ThinLTO and
routes backend compilations through sccache. An explicitly chosen CMake IPO
setting, compiler launcher, or non-LLD linker takes precedence. Set
`USE_SCCACHE_THINLTO=OFF` to disable this integration. musl and Apple targets
retain their existing settings. The build uses thin archives so backend jobs
can be cached across links; installed copies are converted to self-contained
archives. As with any IPO build, consumers need a compatible LLVM linker to
link installed LLVM bitcode. Set `SCCACHE_BASEDIRS` for cross-directory cache
sharing, and `SCCACHE_DTLTO_JOBS` to limit backend parallelism.

Run `cmake -DTEST_SCCACHE=/path/to/sccache -P tests/thinlto.cmake` with a
matching Clang toolchain to exercise a thin-archive build and an installed
consumer. On Windows, add `-DTEST_C=clang-cl -DTEST_CXX=clang-cl`.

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

## Compiler and linker selection

Include `build_system/Multiple.cmake` and call
`cmake_utils_select_build_system()` before the top-level `project()` call:

```cmake
include(deps/cmake-utils/build_system/Multiple.cmake)
cmake_utils_select_build_system()
project(my_project LANGUAGES C CXX)
```

The default `CMAKE_UTILS_BUILD_SYSTEM_ORDER` is `LLVM;GNU;MSVC`. Quote a
replacement list in the shell, for example
`-DCMAKE_UTILS_BUILD_SYSTEM_ORDER="GNU;LLVM;MSVC"`. With both
`CMAKE_UTILS_COMPILER` and `CMAKE_UTILS_LINKER` set to `AUTO` (the default),
the first available complete compiler suite is selected. On Windows, the default
`CMAKE_UTILS_LINKER_ORDER` is `MATCHING;SYSTEM;LD`. Elsewhere it is
`MOLD;GOLD;MATCHING;SYSTEM;LD`: prefer mold,
then GNU gold, then the compiler's matching linker (LLD for Clang, BFD for
GCC, or link.exe for MSVC), then the platform linker and finally `ld`. mold
and gold are considered for native Linux ELF targets; incompatible choices
are skipped. Set the order explicitly to override these defaults. A Windows
`ld` fallback is only used with a compatible GNU toolchain.

Select explicitly with `CMAKE_UTILS_COMPILER` and `CMAKE_UTILS_LINKER`, for
example `-DCMAKE_UTILS_COMPILER=GNU -DCMAKE_UTILS_LINKER=MOLD`. Linker values
include `MOLD`, `GOLD`, `LLVM`, `GNU`, `MSVC`, `SYSTEM`, and `LD`; native
CMake `CMAKE_LINKER_TYPE` also accepts supported CMake linker types. mold and
gold require `ld.mold` and `ld.gold`, respectively. Compatible combinations
depend on the platform and ABI.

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
