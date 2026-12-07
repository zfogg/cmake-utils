# cmake-utils

Reusable CMake utilities shared by zfogg projects.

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
