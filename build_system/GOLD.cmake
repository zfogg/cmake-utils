include("${CMAKE_CURRENT_LIST_DIR}/NativeELF.cmake")

# GNU gold links ELF objects on Linux; it is not a Windows or Apple linker,
# and is excluded for musl targets where gold breaks static-PIE linking.
function(_cmake_utils_gold_is_musl output)
  set(_is_musl FALSE)
  if(USE_MUSL OR DEPENDENCY_CACHE_MUSL)
    set(_is_musl TRUE)
  elseif(CMAKE_C_COMPILER_TARGET MATCHES "musl" OR
         CMAKE_CXX_COMPILER_TARGET MATCHES "musl" OR
         CMAKE_C_COMPILER MATCHES "musl" OR
         _selected_program MATCHES "musl" OR
         _cc MATCHES "musl")
    set(_is_musl TRUE)
  endif()
  set(${output} "${_is_musl}" PARENT_SCOPE)
endfunction()

function(cmake_utils_probe_linker_GOLD output)
  set(_cmake_utils_gold _cmake_utils_gold-NOTFOUND)
  cmake_utils_native_elf(_native_elf)
  _cmake_utils_gold_is_musl(_is_musl)
  if(_native_elf AND NOT _is_musl)
    find_program(_cmake_utils_gold NAMES ld.gold)
    if(_cmake_utils_gold)
      execute_process(COMMAND "${_cmake_utils_gold}" --version
        RESULT_VARIABLE _result OUTPUT_QUIET ERROR_QUIET)
      if(NOT _result STREQUAL "0")
        set(_cmake_utils_gold "")
      endif()
    endif()
  endif()
  set(${output} "${_cmake_utils_gold}" PARENT_SCOPE)
  unset(_cmake_utils_gold CACHE)
endfunction()

function(cmake_utils_linker_GOLD out_type out_flag)
  cmake_utils_probe_linker_GOLD(_gold)
  if(NOT _gold)
    message(FATAL_ERROR "GNU gold requires ld.gold on a non-musl native Linux ELF target")
  endif()
  set(${out_type} GOLD PARENT_SCOPE)
  set(${out_flag} "-fuse-ld=gold" PARENT_SCOPE)
endfunction()
