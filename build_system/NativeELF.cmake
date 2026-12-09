include_guard(GLOBAL)

# mold and gold here are host ELF linkers. Leave cross toolchains in control.
function(cmake_utils_native_elf output)
  set(_native FALSE)
  if(CMAKE_HOST_SYSTEM_NAME STREQUAL "Linux" AND
     (NOT CMAKE_SYSTEM_NAME OR CMAKE_SYSTEM_NAME STREQUAL "Linux") AND
     NOT CMAKE_C_COMPILER_TARGET AND NOT CMAKE_CXX_COMPILER_TARGET)
    set(_native TRUE)
    if(CMAKE_C_COMPILER)
      set(_compiler "${CMAKE_C_COMPILER}")
    elseif(_selected_program)
      set(_compiler "${_selected_program}")
    endif()
    if(_compiler)
      execute_process(COMMAND "${_compiler}" -dumpmachine RESULT_VARIABLE _result
        OUTPUT_VARIABLE _target OUTPUT_STRIP_TRAILING_WHITESPACE ERROR_QUIET)
      if(NOT _result STREQUAL "0" OR NOT _target MATCHES "linux")
        set(_native FALSE)
      elseif(CMAKE_HOST_SYSTEM_PROCESSOR MATCHES "^(x86_64|amd64|AMD64)$" AND NOT _target MATCHES "^(x86_64|amd64)-")
        set(_native FALSE)
      elseif(CMAKE_HOST_SYSTEM_PROCESSOR MATCHES "^(aarch64|arm64|ARM64)$" AND NOT _target MATCHES "^(aarch64|arm64)-")
        set(_native FALSE)
      endif()
    endif()
  endif()
  set(${output} "${_native}" PARENT_SCOPE)
endfunction()
