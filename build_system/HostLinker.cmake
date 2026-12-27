include_guard(GLOBAL)

# Select the fastest working linker for host-side tools (e.g. Recast, Raplace,
# code generators) independently of any target cross-compilation settings.
#
# Host priority (matching target OS defaults):
#   - Linux / Unix: WILD -> MOLD -> LLD -> GOLD -> SYSTEM
#   - macOS:        MOLD -> LLD -> SYSTEM (ld-prime / ld64)
#   - Windows:      LLD -> SYSTEM (link.exe)
function(cmake_utils_host_linker out_type out_flag out_path)
  set(_type "SYSTEM")
  set(_flag "")
  set(_path "")
  set(_hints "")
  if(DEFINED ENV{LLVM_ROOT} AND NOT "$ENV{LLVM_ROOT}" STREQUAL "")
    list(APPEND _hints "$ENV{LLVM_ROOT}/bin")
  endif()
  if(CMAKE_C_COMPILER)
    get_filename_component(_cc_bin "${CMAKE_C_COMPILER}" DIRECTORY)
    if(_cc_bin)
      list(APPEND _hints "${_cc_bin}")
    endif()
  endif()

  if(CMAKE_HOST_APPLE)
    foreach(_cand_type MOLD LLD)
      set(_probe _cmake_utils_host_ld-NOTFOUND)
      if(_cand_type STREQUAL "MOLD")
        find_program(_probe NAMES ld64.mold HINTS ${_hints} "/opt/homebrew/bin" "/usr/local/bin" NO_CMAKE_FIND_ROOT_PATH)
        set(_cand_flag "-fuse-ld=mold")
      else()
        find_program(_probe NAMES ld64.lld HINTS ${_hints} "/opt/homebrew/opt/llvm/bin" "/usr/local/opt/llvm/bin" NO_CMAKE_FIND_ROOT_PATH)
        set(_cand_flag "-fuse-ld=lld")
      endif()
      if(_probe AND EXISTS "${_probe}")
        execute_process(COMMAND "${_probe}" --version RESULT_VARIABLE _rc OUTPUT_QUIET ERROR_QUIET)
        if(_rc EQUAL 0)
          set(_type "${_cand_type}")
          set(_flag "${_cand_flag}")
          set(_path "${_probe}")
          unset(_probe CACHE)
          break()
        endif()
      endif()
      unset(_probe CACHE)
    endforeach()
  elseif(CMAKE_HOST_WIN32)
    set(_probe _cmake_utils_host_ld-NOTFOUND)
    find_program(_probe NAMES lld-link HINTS ${_hints} NO_CMAKE_FIND_ROOT_PATH)
    if(_probe AND EXISTS "${_probe}")
      execute_process(COMMAND "${_probe}" --version RESULT_VARIABLE _rc OUTPUT_QUIET ERROR_QUIET)
      if(_rc EQUAL 0)
        set(_type "LLD")
        set(_flag "-fuse-ld=lld")
        set(_path "${_probe}")
      endif()
    endif()
    unset(_probe CACHE)
  else()
    foreach(_cand_type WILD MOLD LLD GOLD)
      set(_probe _cmake_utils_host_ld-NOTFOUND)
      if(_cand_type STREQUAL "WILD")
        find_program(_probe NAMES ld.wild wild HINTS ${_hints} NO_CMAKE_FIND_ROOT_PATH)
      elseif(_cand_type STREQUAL "MOLD")
        find_program(_probe NAMES ld.mold mold HINTS ${_hints} NO_CMAKE_FIND_ROOT_PATH)
      elseif(_cand_type STREQUAL "LLD")
        find_program(_probe NAMES ld.lld ld.lld-23 ld.lld-22 ld.lld-21 ld.lld-20 ld.lld-19 HINTS ${_hints} NO_CMAKE_FIND_ROOT_PATH)
      else()
        find_program(_probe NAMES ld.gold HINTS ${_hints} NO_CMAKE_FIND_ROOT_PATH)
      endif()
      if(_probe AND EXISTS "${_probe}")
        execute_process(COMMAND "${_probe}" --version RESULT_VARIABLE _rc OUTPUT_QUIET ERROR_QUIET)
        if(_rc EQUAL 0)
          set(_type "${_cand_type}")
          if(_cand_type STREQUAL "WILD")
            set(_flag "--ld-path=${_probe}")
          elseif(_cand_type STREQUAL "MOLD")
            set(_flag "-fuse-ld=mold")
          elseif(_cand_type STREQUAL "GOLD")
            set(_flag "-fuse-ld=gold")
          else()
            set(_flag "-fuse-ld=${_probe}")
          endif()
          set(_path "${_probe}")
          unset(_probe CACHE)
          break()
        endif()
      endif()
      unset(_probe CACHE)
    endforeach()
  endif()

  set(${out_type} "${_type}" PARENT_SCOPE)
  set(${out_flag} "${_flag}" PARENT_SCOPE)
  set(${out_path} "${_path}" PARENT_SCOPE)
endfunction()

# Return CMake -D arguments that configure a host ExternalProject to use the
# fastest host linker, including CMake 3.29-4.3 custom WILD support.
function(cmake_utils_host_linker_cmake_args out_args)
  cmake_utils_host_linker(_type _flag _path)
  set(_args "")
  if(CMAKE_VERSION VERSION_GREATER_EQUAL "3.29")
    list(APPEND _args "-DCMAKE_LINKER_TYPE=${_type}")
    if(_type STREQUAL "WILD" AND CMAKE_VERSION VERSION_LESS "4.4" AND _flag)
      list(
        APPEND
        _args
        "-DCMAKE_C_USING_LINKER_WILD=${_flag}"
        "-DCMAKE_CXX_USING_LINKER_WILD=${_flag}"
        "-DCMAKE_C_USING_LINKER_MODE=FLAG"
        "-DCMAKE_CXX_USING_LINKER_MODE=FLAG")
    endif()
  elseif(_flag)
    list(
      APPEND
      _args
      "-DCMAKE_EXE_LINKER_FLAGS=${_flag}"
      "-DCMAKE_SHARED_LINKER_FLAGS=${_flag}"
      "-DCMAKE_MODULE_LINKER_FLAGS=${_flag}")
  endif()
  set(${out_args} "${_args}" PARENT_SCOPE)
endfunction()

# Compute Cargo target-specific environment variables that steer host Rust
# builds (e.g. Raplace) through clang + the fastest available host linker.
# Outputs are empty when no fast linker or clang driver is available, or on
# Windows hosts where Cargo uses the platform linker directly.
function(cmake_utils_host_cargo_linker_env out_linker_var out_linker_val out_rustflags_var out_rustflags_arg)
  set(_linker_var "")
  set(_linker_val "")
  set(_rustflags_var "")
  set(_rustflags_arg "")

  if(NOT CMAKE_HOST_WIN32)
    cmake_utils_host_linker(_type _flag _path)
    if(_type MATCHES "^(WILD|MOLD|LLD|GOLD)$" AND _flag)
      find_program(_cmake_utils_host_clang NAMES clang-23 clang-22 clang-21 clang NO_CMAKE_FIND_ROOT_PATH)
      find_program(_cmake_utils_host_rustc NAMES rustc NO_CMAKE_FIND_ROOT_PATH)
      if(_cmake_utils_host_clang AND _cmake_utils_host_rustc)
        execute_process(
          COMMAND "${_cmake_utils_host_rustc}" -vV
          OUTPUT_VARIABLE _rustc_vv
          RESULT_VARIABLE _rustc_rc
          ERROR_QUIET)
        if(_rustc_rc EQUAL 0 AND _rustc_vv MATCHES "host:[ \t]+([^\r\n]+)")
          set(_host_triple "${CMAKE_MATCH_1}")
          string(STRIP "${_host_triple}" _host_triple)
          string(TOUPPER "${_host_triple}" _triple_upper)
          string(REPLACE "-" "_" _triple_upper "${_triple_upper}")
          set(_linker_var "CARGO_TARGET_${_triple_upper}_LINKER")
          set(_linker_val "${_cmake_utils_host_clang}")
          set(_rustflags_var "CARGO_TARGET_${_triple_upper}_RUSTFLAGS")
          set(_rustflags_arg "-C link-arg=${_flag}")
        endif()
      endif()
      unset(_cmake_utils_host_clang CACHE)
      unset(_cmake_utils_host_rustc CACHE)
    endif()
  endif()

  set(${out_linker_var} "${_linker_var}" PARENT_SCOPE)
  set(${out_linker_val} "${_linker_val}" PARENT_SCOPE)
  set(${out_rustflags_var} "${_rustflags_var}" PARENT_SCOPE)
  set(${out_rustflags_arg} "${_rustflags_arg}" PARENT_SCOPE)
endfunction()
