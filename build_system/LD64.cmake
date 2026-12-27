# Apple classic ld64 (`ld-classic` on Xcode 15+, or default `ld` on older Xcode).
#
# On Xcode 15+, selects CMake's built-in `APPLE_CLASSIC` linker type (passing
# `-Wl,-ld_classic`). On pre-Xcode 15 macOS where `ld` itself is ld64, selects
# `SYSTEM`.

include("${CMAKE_CURRENT_LIST_DIR}/LD_PRIME.cmake")

function(_cmake_utils_probe_apple_ld64 out_path out_needs_classic_flag)
  set(_found "")
  set(_needs_classic FALSE)
  if(APPLE OR CMAKE_SYSTEM_NAME STREQUAL "Darwin" OR
     (NOT CMAKE_SYSTEM_NAME AND CMAKE_HOST_APPLE))
    # First check Xcode 15+ ld-classic.
    find_program(_cmake_utils_xcrun NAMES xcrun)
    if(_cmake_utils_xcrun)
      execute_process(COMMAND "${_cmake_utils_xcrun}" -f ld-classic
        OUTPUT_VARIABLE _xcrun_classic OUTPUT_STRIP_TRAILING_WHITESPACE ERROR_QUIET
        RESULT_VARIABLE _rc)
      if(_rc EQUAL 0 AND _xcrun_classic AND EXISTS "${_xcrun_classic}")
        set(_found "${_xcrun_classic}")
        set(_needs_classic TRUE)
      endif()
    endif()
    unset(_cmake_utils_xcrun CACHE)
    if(NOT _found)
      find_program(_cmake_utils_ld_classic NAMES ld-classic)
      if(_cmake_utils_ld_classic AND EXISTS "${_cmake_utils_ld_classic}")
        set(_found "${_cmake_utils_ld_classic}")
        set(_needs_classic TRUE)
      endif()
      unset(_cmake_utils_ld_classic CACHE)
    endif()
    if(NOT _found)
      _cmake_utils_find_apple_ld(_ld)
      if(_ld)
        execute_process(COMMAND "${_ld}" -v
          OUTPUT_VARIABLE _out ERROR_VARIABLE _err
          RESULT_VARIABLE _rc TIMEOUT 5)
        if("${_out}\n${_err}" MATCHES "PROJECT:ld64-")
          set(_found "${_ld}")
          set(_needs_classic FALSE)
        else()
          execute_process(COMMAND "${_ld}" -ld_classic -v
            OUTPUT_VARIABLE _c_out ERROR_VARIABLE _c_err
            RESULT_VARIABLE _c_rc TIMEOUT 5)
          if("${_c_out}\n${_c_err}" MATCHES "PROJECT:ld64-")
            set(_found "${_ld}")
            set(_needs_classic TRUE)
          endif()
        endif()
      endif()
    endif()
  endif()
  set(${out_path} "${_found}" PARENT_SCOPE)
  set(${out_needs_classic_flag} "${_needs_classic}" PARENT_SCOPE)
endfunction()

function(cmake_utils_probe_linker_LD64 output)
  _cmake_utils_probe_apple_ld64(_ld64 _needs_classic)
  set(${output} "${_ld64}" PARENT_SCOPE)
endfunction()

function(cmake_utils_linker_LD64 out_type out_flag)
  _cmake_utils_probe_apple_ld64(_ld64 _needs_classic)
  if(NOT _ld64)
    message(FATAL_ERROR "LD64 requires Apple ld64 or ld-classic on macOS")
  endif()
  if(_needs_classic)
    set(${out_type} APPLE_CLASSIC PARENT_SCOPE)
    set(${out_flag} "-Wl,-ld_classic" PARENT_SCOPE)
  else()
    set(${out_type} SYSTEM PARENT_SCOPE)
    set(${out_flag} "" PARENT_SCOPE)
  endif()
endfunction()
