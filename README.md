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
