# Apple ld-prime (Xcode 15+ default Mach-O linker).
#
# On Xcode 15+, Apple's `ld` is ld_prime (identified by `PROJECT:dyld-` or
# `PROJECT:ld-` rather than `PROJECT:ld64-` in `ld -v`). Selecting it maps to
# CMake's `SYSTEM` linker type so the compiler invokes Apple's default ld_prime
# without `-ld_classic`.

function(_cmake_utils_find_apple_ld output)
  set(_ld "")
  if(APPLE OR CMAKE_SYSTEM_NAME STREQUAL "Darwin" OR
     (NOT CMAKE_SYSTEM_NAME AND CMAKE_HOST_APPLE))
    find_program(_cmake_utils_xcrun NAMES xcrun)
    if(_cmake_utils_xcrun)
      execute_process(COMMAND "${_cmake_utils_xcrun}" -f ld
        OUTPUT_VARIABLE _xcrun_ld OUTPUT_STRIP_TRAILING_WHITESPACE ERROR_QUIET
        RESULT_VARIABLE _rc)
      if(_rc EQUAL 0 AND _xcrun_ld AND EXISTS "${_xcrun_ld}")
        set(_ld "${_xcrun_ld}")
      endif()
    endif()
    unset(_cmake_utils_xcrun CACHE)
    if(NOT _ld)
      find_program(_cmake_utils_apple_ld NAMES ld)
      if(_cmake_utils_apple_ld AND EXISTS "${_cmake_utils_apple_ld}")
        set(_ld "${_cmake_utils_apple_ld}")
      endif()
      unset(_cmake_utils_apple_ld CACHE)
    endif()
  endif()
  set(${output} "${_ld}" PARENT_SCOPE)
endfunction()

function(cmake_utils_probe_linker_LD_PRIME output)
  set(_found "")
  if(APPLE OR CMAKE_SYSTEM_NAME STREQUAL "Darwin" OR
     (NOT CMAKE_SYSTEM_NAME AND CMAKE_HOST_APPLE))
    _cmake_utils_find_apple_ld(_ld)
    if(_ld)
      execute_process(COMMAND "${_ld}" -v
        OUTPUT_VARIABLE _out ERROR_VARIABLE _err
        RESULT_VARIABLE _rc TIMEOUT 5)
      set(_banner "${_out}\n${_err}")
      # Xcode 15+ ld_prime reports PROJECT:dyld-... or PROJECT:ld-... (or ld_prime),
      # whereas pre-Xcode 15 classic ld64 reports PROJECT:ld64-...
      if(_banner MATCHES "ld_prime|PROJECT:dyld-[0-9]|PROJECT:ld-[0-9]" AND
         NOT _banner MATCHES "PROJECT:ld64-")
        set(_found "${_ld}")
      endif()
    endif()
  endif()
  set(${output} "${_found}" PARENT_SCOPE)
endfunction()

function(cmake_utils_linker_LD_PRIME out_type out_flag)
  cmake_utils_probe_linker_LD_PRIME(_ld_prime)
  if(NOT _ld_prime)
    message(FATAL_ERROR "LD_PRIME requires Apple ld_prime (Xcode 15+ on macOS)")
  endif()
  set(${out_type} SYSTEM PARENT_SCOPE)
  set(${out_flag} "" PARENT_SCOPE)
endfunction()
