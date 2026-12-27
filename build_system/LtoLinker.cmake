include_guard(GLOBAL)

# Real compile-and-link LTO / ThinLTO linker compatibility probe.
#
# Checking `--version` alone is insufficient when IPO/ThinLTO is enabled:
#   - Wild 0.11.0 rejects LLVM IR objects unless a linker plugin is supplied,
#     and fails whenever a non-IPO target (such as a test or benchmark binary)
#     links against ThinLTO library objects without `-flto=thin` on the link line.
#   - mold also requires `-plugin LLVMgold.so` (absent on mixed non-IPO links or
#     minimal installations without LLVMgold.so).
#   - ld.lld consumes LLVM ThinLTO IR natively (even on mixed non-IPO links),
#     but does not consume GCC LTO plugin objects, and ld64.lld + ThinLTO
#     corrupts __DATA on macOS.
#
# Non-LTO builds never need to call this module and keep fast linkers (Wild/mold).

include("${CMAKE_CURRENT_LIST_DIR}/LinkerSummary.cmake")

function(_cmake_utils_lto_probe_driver_flag linker_type family ld_path out_flag)
  set(_flag "")
  if(linker_type STREQUAL "WILD")
    if(family STREQUAL "LLVM")
      if(ld_path)
        set(_flag "--ld-path=${ld_path}")
      else()
        set(_flag "--ld-path=wild")
      endif()
    else()
      set(_flag "-fuse-ld=wild")
    endif()
  elseif(linker_type STREQUAL "MOLD")
    set(_flag "-fuse-ld=mold")
  elseif(linker_type STREQUAL "LLD")
    if(NOT family STREQUAL "MSVC")
      set(_flag "-fuse-ld=lld")
    endif()
  elseif(linker_type STREQUAL "BFD")
    set(_flag "-fuse-ld=bfd")
  elseif(linker_type STREQUAL "GOLD")
    set(_flag "-fuse-ld=gold")
  endif()
  set(${out_flag} "${_flag}" PARENT_SCOPE)
endfunction()

# Probe whether `linker_type` can actually link real LTO/ThinLTO objects produced
# by the active compiler. Runs directly via execute_process so it is unaffected
# by CMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY.
#
# Options:
#   MIXED_LINK      Also verify linking an LTO bitcode object with a plain
#                   (non-IPO) main object without `-flto` on the link line.
#   OUT_OUTPUT var  Receives diagnostic output when the probe fails.
function(cmake_utils_probe_linker_lto linker_type out_supported)
  cmake_parse_arguments(_arg "MIXED_LINK" "OUT_OUTPUT" "" ${ARGN})

  _cmake_utils_summary_compiler_family(_family _compiler)
  if(NOT _compiler)
    set(${out_supported} FALSE PARENT_SCOPE)
    if(_arg_OUT_OUTPUT)
      set(${_arg_OUT_OUTPUT} "No active C or C++ compiler for LTO probe" PARENT_SCOPE)
    endif()
    return()
  endif()

  set(_compiler_id "${CMAKE_C_COMPILER_ID}")
  set(_compiler_ver "${CMAKE_C_COMPILER_VERSION}")
  set(_simulate_id "${CMAKE_C_SIMULATE_ID}")
  set(_compiler_target "${CMAKE_C_COMPILER_TARGET}")
  if(NOT _compiler_id)
    set(_compiler_id "${CMAKE_CXX_COMPILER_ID}")
    set(_compiler_ver "${CMAKE_CXX_COMPILER_VERSION}")
    set(_simulate_id "${CMAKE_CXX_SIMULATE_ID}")
    set(_compiler_target "${CMAKE_CXX_COMPILER_TARGET}")
  endif()

  # Known-bad platform combination: ld64.lld + ThinLTO corrupts __DATA on macOS.
  if((APPLE OR CMAKE_SYSTEM_NAME STREQUAL "Darwin") AND linker_type STREQUAL "LLD")
    set(${out_supported} FALSE PARENT_SCOPE)
    if(_arg_OUT_OUTPUT)
      set(${_arg_OUT_OUTPUT} "ld64.lld + ThinLTO corrupts __DATA on macOS" PARENT_SCOPE)
    endif()
    return()
  endif()

  # Resolve the candidate linker binary first so missing linkers fail fast.
  _cmake_utils_summary_probe_binary("${linker_type}" "${_family}" "${_compiler}" _ld_path)
  if(NOT _ld_path AND NOT linker_type MATCHES "^(SYSTEM|DEFAULT|LD)$")
    set(${out_supported} FALSE PARENT_SCOPE)
    if(_arg_OUT_OUTPUT)
      set(${_arg_OUT_OUTPUT} "Linker ${linker_type} executable not found" PARENT_SCOPE)
    endif()
    return()
  endif()

  # GCC driver version gates for -fuse-ld=wild (>= 16) and -fuse-ld=mold (>= 12.1).
  if(_family STREQUAL "GNU")
    if(linker_type STREQUAL "WILD" AND _compiler_ver AND _compiler_ver VERSION_LESS "16")
      set(${out_supported} FALSE PARENT_SCOPE)
      if(_arg_OUT_OUTPUT)
        set(${_arg_OUT_OUTPUT} "GCC ${_compiler_ver} does not support -fuse-ld=wild (requires GCC >= 16)" PARENT_SCOPE)
      endif()
      return()
    endif()
    if(linker_type STREQUAL "MOLD" AND _compiler_ver AND _compiler_ver VERSION_LESS "12.1")
      set(${out_supported} FALSE PARENT_SCOPE)
      if(_arg_OUT_OUTPUT)
        set(${_arg_OUT_OUTPUT} "GCC ${_compiler_ver} does not support -fuse-ld=mold (requires GCC >= 12.1)" PARENT_SCOPE)
      endif()
      return()
    endif()
  endif()

  string(SHA256 _probe_key
    "${linker_type}|${_compiler}|${_compiler_id}|${_compiler_ver}|${_simulate_id}|${_ld_path}|${_compiler_target}|${CMAKE_SYSROOT}|${CMAKE_OSX_SYSROOT}|${_arg_MIXED_LINK}")
  string(SUBSTRING "${_probe_key}" 0 16 _probe_key)

  if(DEFINED CMAKE_UTILS_LTO_PROBE_${_probe_key}_OK)
    set(${out_supported} "${CMAKE_UTILS_LTO_PROBE_${_probe_key}_OK}" PARENT_SCOPE)
    if(_arg_OUT_OUTPUT)
      set(${_arg_OUT_OUTPUT} "${CMAKE_UTILS_LTO_PROBE_${_probe_key}_ERR}" PARENT_SCOPE)
    endif()
    return()
  endif()

  set(_probe_dir "${CMAKE_BINARY_DIR}/CMakeFiles/cmake-utils-lto-probe/${_probe_key}")
  file(REMOVE_RECURSE "${_probe_dir}")
  file(MAKE_DIRECTORY "${_probe_dir}")

  set(_lib_src "${_probe_dir}/lib.c")
  set(_main_src "${_probe_dir}/main.c")
  file(WRITE "${_lib_src}" "int cmake_utils_lto_helper(int x) { return x + 1; }\n")
  file(WRITE "${_main_src}" "extern int cmake_utils_lto_helper(int x);\nint main(void) { return cmake_utils_lto_helper(0) - 1; }\n")

  set(_ok FALSE)
  set(_err "")

  if(_compiler_id STREQUAL "MSVC")
    # MSVC cl.exe + link.exe (/GL + /LTCG).
    execute_process(
      COMMAND "${_compiler}" /nologo /O2 /GL /c "${_lib_src}" "/Fo${_probe_dir}/lib.obj"
      WORKING_DIRECTORY "${_probe_dir}"
      RESULT_VARIABLE _rc1 OUTPUT_VARIABLE _o1 ERROR_VARIABLE _e1)
    if(_rc1 EQUAL 0)
      execute_process(
        COMMAND "${_compiler}" /nologo /O2 /GL /c "${_main_src}" "/Fo${_probe_dir}/main.obj"
        WORKING_DIRECTORY "${_probe_dir}"
        RESULT_VARIABLE _rc2 OUTPUT_VARIABLE _o2 ERROR_VARIABLE _e2)
      if(_rc2 EQUAL 0)
        execute_process(
          COMMAND "${_compiler}" /nologo "${_probe_dir}/lib.obj" "${_probe_dir}/main.obj" "/Fe${_probe_dir}/probe.exe" /link /LTCG
          WORKING_DIRECTORY "${_probe_dir}"
          RESULT_VARIABLE _rc3 OUTPUT_VARIABLE _o3 ERROR_VARIABLE _e3)
        if(_rc3 EQUAL 0)
          set(_ok TRUE)
        else()
          set(_err "${_o3}\n${_e3}")
        endif()
      else()
        set(_err "${_o2}\n${_e2}")
      endif()
    else()
      set(_err "${_o1}\n${_e1}")
    endif()
  else()
    _cmake_utils_lto_probe_driver_flag("${linker_type}" "${_family}" "${_ld_path}" _ld_flag)
    set(_common_args "")
    if(_compiler_target AND _family STREQUAL "LLVM")
      list(APPEND _common_args "--target=${_compiler_target}")
    endif()
    if(CMAKE_SYSROOT)
      list(APPEND _common_args "--sysroot=${CMAKE_SYSROOT}")
    endif()
    if((APPLE OR CMAKE_SYSTEM_NAME STREQUAL "Darwin") AND CMAKE_OSX_SYSROOT)
      list(APPEND _common_args "-isysroot" "${CMAKE_OSX_SYSROOT}")
    endif()

    set(_lto_flag "-flto")
    set(_lib_extra_flags "")
    if(_family STREQUAL "LLVM")
      set(_lto_flag "-flto=thin")
    elseif(_family STREQUAL "GNU" AND _arg_MIXED_LINK)
      # GCC supports linking LTO objects into non-IPO targets via fat LTO objects.
      set(_lib_extra_flags "-ffat-lto-objects")
    endif()

    set(_ld_args "")
    if(_ld_flag)
      list(APPEND _ld_args "${_ld_flag}")
    endif()

    # Step 1: Compile a real LTO object file.
    execute_process(
      COMMAND "${_compiler}" ${_common_args} -O2 ${_lto_flag} ${_lib_extra_flags} -c "${_lib_src}" -o "${_probe_dir}/lib_lto.o"
      WORKING_DIRECTORY "${_probe_dir}"
      RESULT_VARIABLE _rc1 OUTPUT_VARIABLE _o1 ERROR_VARIABLE _e1)
    if(NOT _rc1 EQUAL 0)
      set(_err "LTO compile failed: ${_o1}\n${_e1}")
    else()
      # Step 2: Compile main with LTO and perform a full LTO executable link.
      execute_process(
        COMMAND "${_compiler}" ${_common_args} -O2 ${_lto_flag} -c "${_main_src}" -o "${_probe_dir}/main_lto.o"
        WORKING_DIRECTORY "${_probe_dir}"
        RESULT_VARIABLE _rc2 OUTPUT_VARIABLE _o2 ERROR_VARIABLE _e2)
      if(NOT _rc2 EQUAL 0)
        set(_err "LTO main compile failed: ${_o2}\n${_e2}")
      else()
        execute_process(
          COMMAND "${_compiler}" ${_common_args} -O2 ${_lto_flag} ${_ld_args} "${_probe_dir}/lib_lto.o" "${_probe_dir}/main_lto.o" -o "${_probe_dir}/probe_lto"
          WORKING_DIRECTORY "${_probe_dir}"
          RESULT_VARIABLE _rc3 OUTPUT_VARIABLE _o3 ERROR_VARIABLE _e3)
        if(NOT _rc3 EQUAL 0)
          string(STRIP "${_o3}\n${_e3}" _combined3)
          set(_err "LTO link failed with ${linker_type}: ${_combined3}")
        elseif(_arg_MIXED_LINK)
          # Step 3: Verify linking the LTO bitcode object into a non-IPO
          # executable (without -flto on the link command line). This catches
          # linkers like Wild 0.11.0 and mold that reject LLVM IR objects when
          # the driver does not pass -plugin LLVMgold.so.
          execute_process(
            COMMAND "${_compiler}" ${_common_args} -O2 -c "${_main_src}" -o "${_probe_dir}/main_plain.o"
            WORKING_DIRECTORY "${_probe_dir}"
            RESULT_VARIABLE _rc4 OUTPUT_VARIABLE _o4 ERROR_VARIABLE _e4)
          if(NOT _rc4 EQUAL 0)
            string(STRIP "${_o4}\n${_e4}" _combined4)
            set(_err "Plain main compile failed: ${_combined4}")
          else()
            execute_process(
              COMMAND "${_compiler}" ${_common_args} -O2 ${_ld_args} "${_probe_dir}/lib_lto.o" "${_probe_dir}/main_plain.o" -o "${_probe_dir}/probe_mixed"
              WORKING_DIRECTORY "${_probe_dir}"
              RESULT_VARIABLE _rc5 OUTPUT_VARIABLE _o5 ERROR_VARIABLE _e5)
            if(_rc5 EQUAL 0)
              set(_ok TRUE)
            else()
              string(STRIP "${_o5}\n${_e5}" _combined5)
              set(_err "Mixed LTO/non-IPO link failed with ${linker_type}: ${_combined5}")
            endif()
          endif()
        else()
          set(_ok TRUE)
        endif()
      endif()
    endif()
  endif()

  file(REMOVE_RECURSE "${_probe_dir}")
  string(STRIP "${_err}" _err)

  set(CMAKE_UTILS_LTO_PROBE_${_probe_key}_OK "${_ok}" CACHE INTERNAL "Cached LTO linker probe result" FORCE)
  set(CMAKE_UTILS_LTO_PROBE_${_probe_key}_ERR "${_err}" CACHE INTERNAL "Cached LTO linker probe error" FORCE)

  set(${out_supported} "${_ok}" PARENT_SCOPE)
  if(_arg_OUT_OUTPUT)
    set(${_arg_OUT_OUTPUT} "${_err}" PARENT_SCOPE)
  endif()
endfunction()

# Ensure the active linker can actually link real LTO/ThinLTO objects.
# When the current auto-selected linker fails the probe (e.g. Wild 0.11.0 with
# Clang ThinLTO), switches CMAKE_LINKER_TYPE to the first fallback linker proven
# to consume the LTO objects (LLD on Linux/Windows Clang, Apple ld on macOS,
# MOLD/BFD on Linux GCC).
#
# Explicit user linker selections (CMAKE_UTILS_LINKER != AUTO or a user-provided
# CMAKE_LINKER_TYPE distinct from CMAKE_UTILS_INTERNAL_LINKER_TYPE) are never
# silently overridden; instead, out_supported is set to FALSE so the caller can
# disable IPO cleanly.
function(cmake_utils_select_lto_linker out_supported)
  cmake_parse_arguments(_arg "MIXED_LINK;ALLOW_FALLBACK" "OUT_TYPE;OUT_ERROR" "" ${ARGN})

  set(_current_type "${CMAKE_LINKER_TYPE}")
  if(NOT _current_type)
    set(_current_type "DEFAULT")
  endif()

  set(_probe_flags "")
  if(_arg_MIXED_LINK)
    list(APPEND _probe_flags MIXED_LINK)
  endif()

  cmake_utils_probe_linker_lto("${_current_type}" _current_ok ${_probe_flags} OUT_OUTPUT _current_err)
  if(_current_ok)
    set(${out_supported} TRUE PARENT_SCOPE)
    if(_arg_OUT_TYPE)
      set(${_arg_OUT_TYPE} "${_current_type}" PARENT_SCOPE)
    endif()
    if(_arg_OUT_ERROR)
      set(${_arg_OUT_ERROR} "" PARENT_SCOPE)
    endif()
    return()
  endif()

  # Respect explicit user linker selection; only fall back for auto-selected linkers.
  set(_user_forced FALSE)
  if(CMAKE_UTILS_LINKER AND NOT CMAKE_UTILS_LINKER STREQUAL "AUTO")
    set(_user_forced TRUE)
  elseif(CMAKE_LINKER_TYPE AND
         DEFINED CMAKE_UTILS_INTERNAL_LINKER_TYPE AND
         NOT CMAKE_LINKER_TYPE STREQUAL CMAKE_UTILS_INTERNAL_LINKER_TYPE)
    set(_user_forced TRUE)
  endif()

  if(NOT _arg_ALLOW_FALLBACK OR _user_forced)
    set(${out_supported} FALSE PARENT_SCOPE)
    if(_arg_OUT_TYPE)
      set(${_arg_OUT_TYPE} "${_current_type}" PARENT_SCOPE)
    endif()
    if(_arg_OUT_ERROR)
      set(${_arg_OUT_ERROR} "${_current_err}" PARENT_SCOPE)
    endif()
    return()
  endif()

  _cmake_utils_summary_compiler_family(_family _compiler)
  if(APPLE OR CMAKE_SYSTEM_NAME STREQUAL "Darwin")
    # Apple ld handles ThinLTO natively; never fall back to ld64.lld for ThinLTO.
    set(_fallbacks SYSTEM)
  elseif(WIN32 OR CMAKE_SYSTEM_NAME STREQUAL "Windows")
    set(_fallbacks LLD MSVC SYSTEM)
  elseif(_family STREQUAL "GNU")
    set(_fallbacks MOLD BFD SYSTEM)
  else()
    # Clang on Linux/Unix: LLD natively consumes ThinLTO bitcode objects.
    set(_fallbacks LLD MOLD BFD SYSTEM)
  endif()

  foreach(_cand IN LISTS _fallbacks)
    if(_cand STREQUAL _current_type)
      continue()
    endif()
    cmake_utils_probe_linker_lto("${_cand}" _cand_ok ${_probe_flags} OUT_OUTPUT _cand_err)
    if(_cand_ok)
      _cmake_utils_summary_probe_binary("${_cand}" "${_family}" "${_compiler}" _cand_path)
      set(_cand_family "${_cand}")
      if(_cand STREQUAL "LLD")
        set(_cand_family "LLVM")
      elseif(_cand STREQUAL "BFD")
        set(_cand_family "GNU")
      endif()
      if(CMAKE_VERSION VERSION_GREATER_EQUAL "3.29")
        set(CMAKE_LINKER_TYPE "${_cand}" CACHE STRING "Linker type" FORCE)
        set(CMAKE_LINKER_TYPE "${_cand}" PARENT_SCOPE)
        set(CMAKE_UTILS_INTERNAL_LINKER_TYPE "${_cand}" CACHE INTERNAL "Linker selected by cmake-utils" FORCE)
      endif()
      set(CMAKE_UTILS_SELECTED_LINKER_FAMILY "${_cand_family}" CACHE INTERNAL "Linker family selected by cmake-utils" FORCE)
      set(CMAKE_UTILS_SELECTED_LINKER_PATH "${_cand_path}" CACHE INTERNAL "Linker binary selected by cmake-utils" FORCE)
      string(REGEX MATCH "^[^\r\n]+" _first_err "${_current_err}")
      message(STATUS "Linker ${_current_type} failed LTO compile-and-link probe (${_first_err}); switching to ${_cand} for IPO/LTO build")
      set(${out_supported} TRUE PARENT_SCOPE)
      if(_arg_OUT_TYPE)
        set(${_arg_OUT_TYPE} "${_cand}" PARENT_SCOPE)
      endif()
      if(_arg_OUT_ERROR)
        set(${_arg_OUT_ERROR} "" PARENT_SCOPE)
      endif()
      return()
    endif()
  endforeach()

  set(${out_supported} FALSE PARENT_SCOPE)
  if(_arg_OUT_TYPE)
    set(${_arg_OUT_TYPE} "${_current_type}" PARENT_SCOPE)
  endif()
  if(_arg_OUT_ERROR)
    set(${_arg_OUT_ERROR} "${_current_err}" PARENT_SCOPE)
  endif()
endfunction()
