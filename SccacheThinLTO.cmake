# Configure sccache's distributed ThinLTO backend for supported toolchains.
# This function is called after project() and before targets are created.
function(_cmake_utils_thinlto_collect_targets directory output)
  get_property(_targets DIRECTORY "${directory}" PROPERTY BUILDSYSTEM_TARGETS)
  set(_archives "")
  foreach(_target IN LISTS _targets)
    get_target_property(_type "${_target}" TYPE)
    if(_type STREQUAL "STATIC_LIBRARY")
      string(APPEND _archives "  [==[$<TARGET_FILE:${_target}>]==]\n")
    endif()
  endforeach()
  get_property(_children DIRECTORY "${directory}" PROPERTY SUBDIRECTORIES)
  foreach(_child IN LISTS _children)
    _cmake_utils_thinlto_collect_targets("${_child}" _child_archives)
    string(APPEND _archives "${_child_archives}")
  endforeach()
  set(${output} "${_archives}" PARENT_SCOPE)
endfunction()

function(_cmake_utils_thinlto_install_handler)
  _cmake_utils_thinlto_collect_targets("${CMAKE_CURRENT_SOURCE_DIR}" _thinlto_archives)
  set(_thinlto_ar "${CMAKE_UTILS_THINLTO_AR}")
  set(_template "${CMAKE_CURRENT_BINARY_DIR}/CMakeFiles/cmake-utils-thinlto-install.in")
  configure_file("${CMAKE_CURRENT_FUNCTION_LIST_DIR}/SccacheThinLTOInstall.cmake.in"
                 "${_template}" @ONLY)
  set(_script "${CMAKE_CURRENT_BINARY_DIR}/CMakeFiles/cmake-utils-thinlto-install-$<CONFIG>.cmake")
  file(GENERATE OUTPUT "${_script}" INPUT "${_template}")
  install(SCRIPT "${_script}" ALL_COMPONENTS)
endfunction()

function(cmake_utils_configure_sccache_thinlto sccache)
  if(USE_MUSL OR NOT CMAKE_SYSTEM_NAME MATCHES "^(Linux|Windows|FreeBSD|OpenBSD|NetBSD)$")
    return()
  endif()

  # Respect an explicitly chosen different launcher or linker. In particular,
  # locating sccache on PATH does not mean the caller actually chose it.
  foreach(_lang C CXX)
    if(CMAKE_${_lang}_COMPILER_LOADED)
      string(TOLOWER "${CMAKE_${_lang}_COMPILER_LAUNCHER}" _launcher_lower)
      if(NOT CMAKE_${_lang}_COMPILER_ID STREQUAL "Clang" OR
         CMAKE_${_lang}_COMPILER_VERSION VERSION_LESS 21 OR
         NOT _launcher_lower MATCHES "(^|[/\\\\;])sccache(\\.exe)?($|;)")
        return()
      endif()
      set(_launcher "${CMAKE_${_lang}_COMPILER_LAUNCHER}")
      list(GET _launcher -1 _launcher_program)
      if(NOT IS_ABSOLUTE "${_launcher_program}")
        find_program(_launcher_program_path NAMES "${_launcher_program}")
        if(NOT _launcher_program_path)
          return()
        endif()
        set(_launcher_program "${_launcher_program_path}")
        unset(_launcher_program_path CACHE)
      endif()
      get_filename_component(_launcher_real "${_launcher_program}" REALPATH)
      if(_actual_sccache AND NOT _launcher_real STREQUAL _actual_sccache)
        return()
      endif()
      set(_actual_sccache "${_launcher_real}")
      if(NOT _compiler)
        set(_compiler "${CMAKE_${_lang}_COMPILER}")
        set(_compiler_version "${CMAKE_${_lang}_COMPILER_VERSION}")
        if(CMAKE_${_lang}_SIMULATE_ID STREQUAL "MSVC")
          set(_coff_msvc TRUE)
        endif()
      else()
        if(NOT CMAKE_${_lang}_COMPILER_VERSION VERSION_EQUAL _compiler_version)
          return()
        endif()
      endif()
    endif()
  endforeach()
  if(NOT _compiler)
    return()
  endif()
  set(sccache "${_actual_sccache}")
  if(CMAKE_UTILS_LINKER AND NOT CMAKE_UTILS_LINKER MATCHES "^(AUTO|LLVM)$")
    return()
  endif()
  # Never hijack fast native linkers (WILD / MOLD) back to LLD; sccache --dtlto
  # requires LLD, so only activate it when LLD or no explicit fast linker is active.
  if(CMAKE_LINKER_TYPE MATCHES "^(WILD|MOLD)$")
    return()
  endif()
  if(CMAKE_LINKER_TYPE AND NOT CMAKE_LINKER_TYPE STREQUAL "LLD" AND
     NOT CMAKE_LINKER_TYPE STREQUAL CMAKE_UTILS_INTERNAL_LINKER_TYPE)
    return()
  endif()
  # Do not force ThinLTO in Debug/Dev/Sanitizer single-config builds.
  if(NOT CMAKE_CONFIGURATION_TYPES AND CMAKE_BUILD_TYPE AND
     NOT CMAKE_BUILD_TYPE MATCHES "^(Release|RelWithDebInfo|MinSizeRel)$")
    return()
  endif()

  execute_process(COMMAND "${sccache}" --help OUTPUT_VARIABLE _help ERROR_QUIET
                  RESULT_VARIABLE _help_result)
  if(NOT _help_result EQUAL 0 OR NOT _help MATCHES "--dtlto")
    message(STATUS "sccache does not support --dtlto; ThinLTO backend caching disabled")
    return()
  endif()
  get_filename_component(_compiler_dir "${_compiler}" DIRECTORY)
  if(_coff_msvc)
    find_program(CMAKE_UTILS_THINLTO_LLD NAMES lld-link HINTS "${_compiler_dir}")
    find_program(CMAKE_UTILS_THINLTO_CLANG NAMES clang HINTS "${_compiler_dir}")
    if(NOT CMAKE_UTILS_THINLTO_CLANG)
      return()
    endif()
  else()
    find_program(CMAKE_UTILS_THINLTO_LLD NAMES ld.lld HINTS "${_compiler_dir}")
  endif()
  find_program(CMAKE_UTILS_THINLTO_AR NAMES llvm-ar HINTS "${_compiler_dir}")
  if(NOT CMAKE_UTILS_THINLTO_LLD OR NOT CMAKE_UTILS_THINLTO_AR)
    return()
  endif()
  execute_process(COMMAND "${CMAKE_UTILS_THINLTO_LLD}" --version
                  OUTPUT_VARIABLE _lld_version ERROR_QUIET RESULT_VARIABLE _lld_result)
  execute_process(COMMAND "${CMAKE_UTILS_THINLTO_AR}" --version
                  OUTPUT_VARIABLE _ar_version ERROR_QUIET RESULT_VARIABLE _ar_result)
  string(REGEX MATCH "LLD ([0-9]+\\.[0-9]+\\.[0-9]+)" _lld_match "${_lld_version}")
  set(_lld_release "${CMAKE_MATCH_1}")
  string(REGEX MATCH "LLVM version ([0-9]+\\.[0-9]+\\.[0-9]+)" _ar_match "${_ar_version}")
  set(_ar_release "${CMAKE_MATCH_1}")
  if(NOT _lld_result EQUAL 0 OR NOT _ar_result EQUAL 0 OR
     NOT _lld_match OR NOT _ar_match OR
     NOT _lld_release VERSION_EQUAL _compiler_version OR
     NOT _ar_release VERSION_EQUAL _compiler_version)
    message(STATUS "Matching lld and llvm-ar not found; ThinLTO backend caching disabled (compiler: ${_compiler_version}; lld: ${_lld_version}; llvm-ar: ${_ar_version})")
    return()
  endif()

  # CMake's IPO rules otherwise produce regular archives, whose extracted
  # temporary member names change at every link and defeat backend caching.
  foreach(_lang C CXX)
    if(CMAKE_${_lang}_COMPILER_LOADED)
      set(CMAKE_${_lang}_ARCHIVE_CREATE_IPO
          "\"${CMAKE_UTILS_THINLTO_AR}\" qcT <TARGET> <LINK_FLAGS> <OBJECTS>" PARENT_SCOPE)
      set(CMAKE_${_lang}_ARCHIVE_APPEND_IPO
          "\"${CMAKE_UTILS_THINLTO_AR}\" qT <TARGET> <LINK_FLAGS> <OBJECTS>" PARENT_SCOPE)
      set(CMAKE_${_lang}_ARCHIVE_FINISH_IPO "" PARENT_SCOPE)
      if(_coff_msvc)
        # Windows-Clang uses a one-shot IPO rule instead of archive rules.
        set(CMAKE_${_lang}_CREATE_STATIC_LIBRARY_IPO
            "\"${CMAKE_UTILS_THINLTO_AR}\" qcT <TARGET> <OBJECTS>" PARENT_SCOPE)
      endif()
    endif()
  endforeach()
  set(CMAKE_LINKER_TYPE LLD PARENT_SCOPE)
  set(CMAKE_UTILS_SCCACHE_THINLTO_ACTIVE TRUE PARENT_SCOPE)
  # Respect explicit project or user choices, including per-configuration
  # overrides. Otherwise enable Clang's CMake IPO mode, which is ThinLTO.
  if(NOT DEFINED CMAKE_INTERPROCEDURAL_OPTIMIZATION)
    set(CMAKE_UTILS_THINLTO_DEFAULT_IPO TRUE PARENT_SCOPE)
  endif()
  if(CMAKE_VERSION VERSION_GREATER_EQUAL 3.19)
    get_property(_install_registered DIRECTORY PROPERTY CMAKE_UTILS_THINLTO_INSTALL_REGISTERED)
    if(NOT _install_registered)
      set_property(DIRECTORY PROPERTY CMAKE_UTILS_THINLTO_INSTALL_REGISTERED TRUE)
      cmake_language(DEFER CALL _cmake_utils_thinlto_install_handler)
    endif()
  endif()
  if(CMAKE_VERSION VERSION_LESS 3.29)
    add_link_options("-fuse-ld=lld")
  endif()
  if(_coff_msvc)
    # clang-cl and Clang's MSVC driver do not forward the GNU driver flags.
    add_link_options("LINKER:/thinlto-distributor:${sccache}"
                     "LINKER:/thinlto-distributor-arg:--dtlto"
                     "LINKER:/thinlto-remote-compiler:${CMAKE_UTILS_THINLTO_CLANG}")
  else()
    add_link_options("-fthinlto-distributor=${sccache}"
                     "-Xthinlto-distributor=--dtlto")
  endif()
  message(STATUS "sccache ThinLTO backend caching enabled for Clang IPO targets")
endfunction()
