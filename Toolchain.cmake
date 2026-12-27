include_guard(GLOBAL)

# Unified toolchain configuration facade for C/C++ projects.
#
# Typical top-level CMakeLists.txt usage:
#
#   include("${CMAKE_CURRENT_SOURCE_DIR}/deps/cmake-utils/Toolchain.cmake")
#   cmake_utils_toolchain_pre_project()
#   project(my_project VERSION 0.1.0 LANGUAGES C CXX)
#   cmake_utils_toolchain_post_project()
#
# Provides OS-specific defaults out of the box:
#   - Compilers (llvm -> gnu -> msvc):
#       Linux / Unix: LLVM -> GNU
#       macOS:        LLVM -> GNU
#       Windows:      LLVM -> GNU -> MSVC
#   - Linkers (wild -> mold -> lld -> gold -> ld-prime -> ld64 -> ld -> link.exe):
#       Linux / Unix: WILD -> MOLD -> LLVM (lld) -> GOLD -> MATCHING -> LD -> SYSTEM
#       macOS:        MOLD -> LLVM (ld64.lld) -> LD_PRIME -> LD64 -> LD -> SYSTEM
#       Windows:      LLVM (lld-link / ld.lld) -> LD (MinGW) -> MSVC (link.exe) -> SYSTEM
#   - Compiler cache launcher:
#       sccache -> ccache -> none
#   - Deferred end-of-configure toolchain summary (top-level builds only).

include("${CMAKE_CURRENT_LIST_DIR}/build_system/Multiple.cmake")

# Call before project(). Selects OS-specific compiler and linker defaults for
# top-level builds (no-op when embedded via add_subdirectory / FetchContent,
# unless FORCE is passed).
#
# Options:
#   FORCE                      Run even when included as a subproject.
#   LEGACY_LLD_OPTION <var>    Honor a legacy boolean opt-out (e.g. FOO_PREFER_LLD=OFF)
#                              by setting CMAKE_LINKER_TYPE=DEFAULT when no explicit
#                              CMAKE_LINKER_TYPE or CMAKE_UTILS_LINKER was given.
function(cmake_utils_toolchain_pre_project)
  cmake_parse_arguments(_arg "FORCE" "LEGACY_LLD_OPTION" "" ${ARGN})
  if(NOT _arg_FORCE AND NOT CMAKE_CURRENT_SOURCE_DIR STREQUAL CMAKE_SOURCE_DIR)
    return()
  endif()
  if(_arg_LEGACY_LLD_OPTION
     AND DEFINED "${_arg_LEGACY_LLD_OPTION}"
     AND NOT "${${_arg_LEGACY_LLD_OPTION}}"
     AND NOT DEFINED CMAKE_LINKER_TYPE
     AND NOT DEFINED CMAKE_UTILS_LINKER)
    set(CMAKE_LINKER_TYPE DEFAULT CACHE STRING "Linker type")
  endif()
  cmake_utils_select_build_system()
  foreach(_kind EXE SHARED MODULE)
    if(DEFINED CMAKE_${_kind}_LINKER_FLAGS_INIT)
      set(CMAKE_${_kind}_LINKER_FLAGS_INIT "${CMAKE_${_kind}_LINKER_FLAGS_INIT}" PARENT_SCOPE)
    endif()
  endforeach()
endfunction()

# Call after project(). Configures compiler caching (sccache -> ccache -> none),
# optionally validates LTO linker compatibility, and schedules a concise
# toolchain summary at the end of top-level configure.
#
# Options:
#   FORCE                      Run even when included as a subproject.
#   NO_CACHE_LAUNCHER          Skip cmake_utils_configure_cache_launcher().
#   NO_SUMMARY                 Skip automatic end-of-configure toolchain summary.
#   ENABLE_LTO_PROBE           When CMAKE_INTERPROCEDURAL_OPTIMIZATION is ON,
#                              probe LTO link compatibility and fall back cleanly.
#   LTO_MIXED_LINK             Pass MIXED_LINK to cmake_utils_select_lto_linker().
#   EXTRA_LINK_TARGETS <...>   Additional targets whose INTERFACE_LINK_OPTIONS
#                              should be inspected by LinkerSummary.
function(cmake_utils_toolchain_post_project)
  cmake_parse_arguments(
    _arg
    "FORCE;NO_CACHE_LAUNCHER;NO_SUMMARY;ENABLE_LTO_PROBE;LTO_MIXED_LINK"
    ""
    "EXTRA_LINK_TARGETS"
    ${ARGN})
  if(NOT _arg_FORCE AND NOT CMAKE_CURRENT_SOURCE_DIR STREQUAL CMAKE_SOURCE_DIR)
    return()
  endif()

  if(APPLE
     AND CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT
     AND EXISTS "/opt/homebrew")
    set(CMAKE_INSTALL_PREFIX "/opt/homebrew"
        CACHE PATH "Install path prefix, prepended onto install directories." FORCE)
  endif()

  if(NOT _arg_NO_CACHE_LAUNCHER)
    include("${CMAKE_CURRENT_FUNCTION_LIST_DIR}/CacheLauncher.cmake")
    cmake_utils_configure_cache_launcher()
    # Propagate all launcher/ThinLTO outputs to the caller's directory scope.
    foreach(_var
        CMAKE_UTILS_CACHE_TOOL
        CMAKE_UTILS_CACHE_EXECUTABLE
        CMAKE_UTILS_SCCACHE_THINLTO_ACTIVE
        CMAKE_LINKER_TYPE
        CMAKE_INTERPROCEDURAL_OPTIMIZATION)
      if(DEFINED ${_var})
        set(${_var} "${${_var}}" PARENT_SCOPE)
      endif()
    endforeach()
    foreach(_lang C CXX)
      foreach(_suffix
          LINKER_LAUNCHER
          ARCHIVE_CREATE_IPO
          ARCHIVE_APPEND_IPO
          ARCHIVE_FINISH_IPO
          CREATE_STATIC_LIBRARY_IPO)
        if(DEFINED CMAKE_${_lang}_${_suffix})
          set(CMAKE_${_lang}_${_suffix} "${CMAKE_${_lang}_${_suffix}}" PARENT_SCOPE)
        endif()
      endforeach()
    endforeach()
  endif()

  if(_arg_ENABLE_LTO_PROBE AND CMAKE_INTERPROCEDURAL_OPTIMIZATION)
    include("${CMAKE_CURRENT_FUNCTION_LIST_DIR}/build_system/LtoLinker.cmake")
    set(_lto_args ALLOW_FALLBACK OUT_ERROR _lto_err)
    if(_arg_LTO_MIXED_LINK)
      list(PREPEND _lto_args MIXED_LINK)
    endif()
    cmake_utils_select_lto_linker(_lto_ok ${_lto_args})
    if(DEFINED CMAKE_LINKER_TYPE)
      set(CMAKE_LINKER_TYPE "${CMAKE_LINKER_TYPE}" PARENT_SCOPE)
    endif()
    if(NOT _lto_ok)
      message(STATUS "IPO/LTO disabled: ${_lto_err}")
      set(CMAKE_INTERPROCEDURAL_OPTIMIZATION OFF PARENT_SCOPE)
    endif()
  endif()

  if(NOT _arg_NO_SUMMARY)
    include("${CMAKE_CURRENT_FUNCTION_LIST_DIR}/build_system/LinkerSummary.cmake")
    get_property(_summary_registered GLOBAL PROPERTY CMAKE_UTILS_TOOLCHAIN_SUMMARY_REGISTERED)
    if(NOT _summary_registered)
      set_property(GLOBAL PROPERTY CMAKE_UTILS_TOOLCHAIN_SUMMARY_REGISTERED TRUE)
      set(_summary_args "")
      if(_arg_FORCE)
        list(APPEND _summary_args ALWAYS)
      endif()
      if(_arg_EXTRA_LINK_TARGETS)
        list(APPEND _summary_args EXTRA_LINK_TARGETS ${_arg_EXTRA_LINK_TARGETS})
      endif()
      if(CMAKE_VERSION VERSION_GREATER_EQUAL 3.19)
        cmake_language(DEFER CALL cmake_utils_log_toolchain_summary ${_summary_args})
      else()
        cmake_utils_log_toolchain_summary(${_summary_args})
      endif()
    endif()
  endif()
endfunction()
