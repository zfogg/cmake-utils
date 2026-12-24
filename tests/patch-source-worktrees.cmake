cmake_minimum_required(VERSION 3.30)
string(RANDOM LENGTH 12 ALPHABET 0123456789abcdef _nonce)
set(_root "${CMAKE_CURRENT_BINARY_DIR}/build/patch-worktrees-${_nonce}")
file(MAKE_DIRECTORY "${_root}/archive/source")
file(WRITE "${_root}/archive/source/CMakeLists.txt" "add_library(fixture INTERFACE)\n")
execute_process(COMMAND "${CMAKE_COMMAND}" -E tar cf "${_root}/fixture.tar" --format=gnutar source
                WORKING_DIRECTORY "${_root}/archive" COMMAND_ERROR_IS_FATAL ANY)
file(SHA256 "${_root}/fixture.tar" _hash)
foreach(_checkout IN ITEMS first second)
  file(MAKE_DIRECTORY "${_root}/${_checkout}")
  file(WRITE "${_root}/${_checkout}/patch.cmake"
       "file(APPEND \"\${SOURCE}/patch-count.txt\" \"patched\\n\")\n")
  file(WRITE "${_root}/${_checkout}/CMakeLists.txt" [=[
cmake_minimum_required(VERSION 3.30)
project(patch_worktrees NONE)
set(CMAKE_BUILD_TYPE Debug)
set(DEPENDENCY_CACHE_SOURCE_DIR "${CMAKE_SOURCE_DIR}")
set(DEPENDENCY_CACHE_ROOT "${SHARED_CACHE}")
include("${CACHE_MODULE}")
dependency_cache_declare(fixture URL "file://${ARCHIVE}" URL_HASH "SHA256=${ARCHIVE_HASH}"
  PATCH_COMMAND "${CMAKE_COMMAND}" "-DSOURCE=<SOURCE_DIR>" -P "${CMAKE_SOURCE_DIR}/patch.cmake")
dependency_cache_makeavailable(fixture)
]=])
endforeach()
set(_common -G Ninja "-DSHARED_CACHE=${_root}/cache"
    "-DCACHE_MODULE=${CMAKE_CURRENT_LIST_DIR}/../DependencyCache.cmake"
    "-DARCHIVE=${_root}/fixture.tar" "-DARCHIVE_HASH=${_hash}")
execute_process(COMMAND "${CMAKE_COMMAND}" -S "${_root}/first" -B "${_root}/build-first" ${_common}
                COMMAND_ERROR_IS_FATAL ANY)
file(RENAME "${_root}/fixture.tar" "${_root}/fixture.offline")
execute_process(COMMAND "${CMAKE_COMMAND}" -S "${_root}/second" -B "${_root}/build-second" ${_common}
                COMMAND_ERROR_IS_FATAL ANY)
file(GLOB _patched "${_root}/cache/Debug/src/*/fixture/patch-count.txt")
list(LENGTH _patched _count)
if(NOT _count EQUAL 1)
  message(FATAL_ERROR "Expected one cached patched source")
endif()
list(GET _patched 0 _patch_count)
file(READ "${_patch_count}" _content)
if(NOT _content STREQUAL "patched\n")
  message(FATAL_ERROR "Patch was unexpectedly repeated: ${_content}")
endif()
file(APPEND "${_root}/second/patch.cmake" "# changed patch\n")
execute_process(COMMAND "${CMAKE_COMMAND}" -S "${_root}/second" -B "${_root}/build-third" ${_common}
                RESULT_VARIABLE _changed_result OUTPUT_QUIET ERROR_QUIET)
if(_changed_result EQUAL 0)
  message(FATAL_ERROR "Changing the patch must invalidate the cached source")
endif()
