include_guard(GLOBAL)

# Probe whether the selected non-system macOS linker (e.g. mold-macho or
# ld64.lld) can link Objective-C Foundation class-message stub symbols
# (_objc_msgSendClass$...) archived in a static library. Falls back to Apple
# ld (ld-prime / ld64 via SYSTEM) when the probe fails.

include("${CMAKE_CURRENT_LIST_DIR}/LinkerSummary.cmake")

function(cmake_utils_verify_macos_objc_linker)
  cmake_parse_arguments(_arg "IPO_ENABLED" "" "EXTRA_LINK_TARGETS" ${ARGN})
  if(NOT APPLE)
    return()
  endif()
  if(NOT CMAKE_LINKER_TYPE OR CMAKE_LINKER_TYPE MATCHES "^(APPLE_CLASSIC|SYSTEM|LD|DEFAULT)$")
    return()
  endif()

  _cmake_utils_summary_compiler_family(_family _compiler)
  if(NOT _compiler)
    return()
  endif()
  set(_objc_compiler "${_compiler}")
  if(CMAKE_OBJC_COMPILER AND EXISTS "${CMAKE_OBJC_COMPILER}")
    set(_objc_compiler "${CMAKE_OBJC_COMPILER}")
  endif()
  set(_ar "${CMAKE_AR}")
  if(NOT _ar)
    find_program(_ar NAMES llvm-ar ar)
  endif()
  if(NOT _ar)
    return()
  endif()

  _cmake_utils_summary_probe_binary("${CMAKE_LINKER_TYPE}" "${_family}" "${_compiler}" _ld_path)
  _cmake_utils_summary_metadata("${CMAKE_LINKER_TYPE}" "${_family}" "${_ld_path}" "" _ld_name _ld_flag)
  set(_use_lto OFF)
  if(_arg_IPO_ENABLED OR CMAKE_INTERPROCEDURAL_OPTIMIZATION)
    set(_use_lto ON)
  endif()

  string(
    SHA256 _probe_key
    "${CMAKE_LINKER_TYPE}|${_objc_compiler}|${_ld_flag}|${_use_lto}|${CMAKE_OSX_SYSROOT}|${CMAKE_OSX_ARCHITECTURES}"
  )
  string(SUBSTRING "${_probe_key}" 0 16 _probe_key)

  if(NOT DEFINED CMAKE_UTILS_MACOS_OBJC_LINKER_PROBE_${_probe_key}_OK)
    set(_probe_dir "${CMAKE_BINARY_DIR}/CMakeFiles/cmake-utils-macos-objc-probe/${_probe_key}")
    file(REMOVE_RECURSE "${_probe_dir}")
    file(MAKE_DIRECTORY "${_probe_dir}")
    file(
      WRITE
      "${_probe_dir}/objc_lib.m"
      "#import <Foundation/Foundation.h>\n"
      "int cmake_utils_objc_probe(void) {\n"
      "  @autoreleasepool {\n"
      "    NSMutableArray *arr = [NSMutableArray array];\n"
      "    NSString *key = @\"k\";\n"
      "    NSString *val = @\"v\";\n"
      "    NSDictionary *dict = [NSDictionary dictionaryWithObjects:&val forKeys:&key count:1];\n"
      "    return (arr != nil && dict != nil) ? 0 : 1;\n"
      "  }\n"
      "}\n")
    file(WRITE "${_probe_dir}/main.c"
         "extern int cmake_utils_objc_probe(void);\n"
         "int main(void) { return cmake_utils_objc_probe(); }\n")

    set(_common_args -O2)
    if(_use_lto)
      list(APPEND _common_args -flto=thin)
    endif()
    if(CMAKE_OSX_SYSROOT)
      list(APPEND _common_args -isysroot "${CMAKE_OSX_SYSROOT}")
    endif()
    foreach(_arch IN LISTS CMAKE_OSX_ARCHITECTURES)
      if(_arch)
        list(APPEND _common_args -arch "${_arch}")
      endif()
    endforeach()

    set(_probe_ok FALSE)
    set(_probe_err "")
    execute_process(
      COMMAND "${_objc_compiler}" ${_common_args} -fobjc-arc -c "${_probe_dir}/objc_lib.m" -o "${_probe_dir}/objc_lib.o"
      RESULT_VARIABLE _rc1 OUTPUT_VARIABLE _o1 ERROR_VARIABLE _e1)
    if(_rc1 EQUAL 0)
      execute_process(
        COMMAND "${_ar}" rcs "${_probe_dir}/libobjc_probe.a" "${_probe_dir}/objc_lib.o"
        RESULT_VARIABLE _rc2 OUTPUT_VARIABLE _o2 ERROR_VARIABLE _e2)
      if(_rc2 EQUAL 0)
        execute_process(
          COMMAND "${_compiler}" ${_common_args} -c "${_probe_dir}/main.c" -o "${_probe_dir}/main.o"
          RESULT_VARIABLE _rc3 OUTPUT_VARIABLE _o3 ERROR_VARIABLE _e3)
        if(_rc3 EQUAL 0)
          set(_link_cmd "${_compiler}" ${_common_args})
          if(_ld_flag)
            list(APPEND _link_cmd "${_ld_flag}")
          endif()
          list(APPEND _link_cmd "${_probe_dir}/main.o" "${_probe_dir}/libobjc_probe.a" -framework Foundation -o "${_probe_dir}/probe")
          execute_process(
            COMMAND ${_link_cmd}
            RESULT_VARIABLE _rc4 OUTPUT_VARIABLE _o4 ERROR_VARIABLE _e4)
          if(_rc4 EQUAL 0)
            set(_probe_ok TRUE)
          else()
            string(STRIP "${_o4}\n${_e4}" _probe_err)
          endif()
        else()
          string(STRIP "${_o3}\n${_e3}" _probe_err)
        endif()
      else()
        string(STRIP "${_o2}\n${_e2}" _probe_err)
      endif()
    else()
      string(STRIP "${_o1}\n${_e1}" _probe_err)
    endif()

    file(REMOVE_RECURSE "${_probe_dir}")
    set(CMAKE_UTILS_MACOS_OBJC_LINKER_PROBE_${_probe_key}_OK "${_probe_ok}"
        CACHE INTERNAL "Cached macOS Objective-C linker probe result" FORCE)
    set(CMAKE_UTILS_MACOS_OBJC_LINKER_PROBE_${_probe_key}_ERR "${_probe_err}"
        CACHE INTERNAL "Cached macOS Objective-C linker probe error" FORCE)
  endif()

  if(NOT CMAKE_UTILS_MACOS_OBJC_LINKER_PROBE_${_probe_key}_OK)
    set(_failed_type "${CMAKE_LINKER_TYPE}")
    set(_err_text "${CMAKE_UTILS_MACOS_OBJC_LINKER_PROBE_${_probe_key}_ERR}")
    string(REGEX REPLACE "\r?\n.*" "" _err_line "${_err_text}")
    set(CMAKE_LINKER_TYPE "SYSTEM" CACHE STRING "Linker type" FORCE)
    set(CMAKE_LINKER_TYPE "SYSTEM" PARENT_SCOPE)
    set(CMAKE_UTILS_INTERNAL_LINKER_TYPE "SYSTEM" CACHE INTERNAL "Linker selected by cmake-utils" FORCE)
    set(CMAKE_UTILS_SELECTED_LINKER_FAMILY "LD_PRIME" CACHE INTERNAL "Linker family selected by cmake-utils" FORCE)
    set(CMAKE_UTILS_SELECTED_LINKER_PATH "" CACHE INTERNAL "Linker binary selected by cmake-utils" FORCE)

    set(_resolve_args "")
    if(_arg_IPO_ENABLED)
      list(APPEND _resolve_args IPO_ENABLED)
    endif()
    if(_arg_EXTRA_LINK_TARGETS)
      list(APPEND _resolve_args EXTRA_LINK_TARGETS ${_arg_EXTRA_LINK_TARGETS})
    endif()
    cmake_utils_resolve_effective_linker(${_resolve_args})
    message(
      STATUS
        "Linker ${_failed_type} failed macOS Objective-C Foundation probe (${_err_line}); falling back to Apple ld (SYSTEM)"
    )
  endif()
endfunction()
