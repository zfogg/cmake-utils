cmake_minimum_required(VERSION 3.30)
string(RANDOM LENGTH 12 ALPHABET 0123456789abcdef _nonce)
set(_root "${CMAKE_CURRENT_BINARY_DIR}/build/fetchcontent-test-${_nonce}")
file(MAKE_DIRECTORY "${_root}/archive/source" "${_root}/project")
file(WRITE "${_root}/archive/source/CMakeLists.txt" "add_library(fixture INTERFACE)\n")
execute_process(COMMAND "${CMAKE_COMMAND}" -E tar cf "${_root}/fixture.tar" --format=gnutar source
                WORKING_DIRECTORY "${_root}/archive" COMMAND_ERROR_IS_FATAL ANY)
file(SHA256 "${_root}/fixture.tar" _hash)
file(WRITE "${_root}/project/CMakeLists.txt" [=[
cmake_minimum_required(VERSION 3.30)
if(TEST_OLD_POPULATION)
  cmake_policy(SET CMP0168 OLD)
endif()
project(fetch_cache NONE)
set(CMAKE_BUILD_TYPE Debug)
set(DEPENDENCY_CACHE_ROOT "${SHARED_CACHE}")
include("${CACHE_MODULE}")
dependency_cache_declare(fixture URL "file://${ARCHIVE}" URL_HASH "SHA256=${ARCHIVE_HASH}"
  BINARY_DIR "${DEPENDENCY_BUILD_DIR}")
dependency_cache_makeavailable(fixture)
if(NOT TARGET fixture)
  message(FATAL_ERROR "fixture target missing")
endif()
]=])
set(_command "${CMAKE_COMMAND}" -S "${_root}/project" -G Ninja
    "-DSHARED_CACHE=${_root}/cache" "-DCACHE_MODULE=${CMAKE_CURRENT_LIST_DIR}/../DependencyCache.cmake"
    "-DARCHIVE=${_root}/fixture.tar" "-DARCHIVE_HASH=${_hash}")
execute_process(COMMAND ${_command} -B "${_root}/first"
                "-DDEPENDENCY_BUILD_DIR=${_root}/dependency-first" COMMAND_ERROR_IS_FATAL ANY)
file(RENAME "${_root}/fixture.tar" "${_root}/fixture.offline")
# An existing cache written by the previous module used the full argument list,
# including BINARY_DIR, as its source fingerprint. It must migrate offline.
file(GLOB _markers "${_root}/cache/Debug/src/*/.metadata/fixture.sha256")
list(LENGTH _markers _marker_count)
if(NOT _marker_count EQUAL 1)
  message(FATAL_ERROR "Expected one fixture source marker, found ${_marker_count}")
endif()
list(GET _markers 0 _marker)
get_filename_component(_metadata_dir "${_marker}" DIRECTORY)
get_filename_component(_source_root "${_metadata_dir}" DIRECTORY)
set(_legacy_args URL "file://${_root}/fixture.tar" URL_HASH "SHA256=${_hash}"
    BINARY_DIR "${_root}/dependency-first" SOURCE_DIR "${_source_root}/fixture")
string(SHA256 _legacy_fingerprint "${_legacy_args}")
file(WRITE "${_marker}" "${_legacy_fingerprint}\n")
execute_process(COMMAND ${_command} -B "${_root}/first"
                "-DDEPENDENCY_BUILD_DIR=${_root}/dependency-first" COMMAND_ERROR_IS_FATAL ANY)
file(READ "${_marker}" _migrated_fingerprint)
string(STRIP "${_migrated_fingerprint}" _migrated_fingerprint)
if(_migrated_fingerprint STREQUAL _legacy_fingerprint)
  message(FATAL_ERROR "Legacy source marker was not migrated")
endif()
execute_process(COMMAND ${_command} -B "${_root}/second"
                "-DDEPENDENCY_BUILD_DIR=${_root}/dependency-second" COMMAND_ERROR_IS_FATAL ANY)
# An empty directory left by interrupted cleanup must not be accepted merely
# because its source identity marker survived.
file(REMOVE_RECURSE "${_source_root}/fixture")
file(MAKE_DIRECTORY "${_source_root}/fixture")
file(COPY_FILE "${_root}/fixture.offline" "${_root}/fixture.tar")
execute_process(COMMAND ${_command} -B "${_root}/first"
                "-DDEPENDENCY_BUILD_DIR=${_root}/dependency-first" COMMAND_ERROR_IS_FATAL ANY)
if(NOT EXISTS "${_source_root}/fixture/CMakeLists.txt")
  message(FATAL_ERROR "An empty source directory was not repopulated")
endif()
file(REMOVE "${_root}/fixture.tar")
string(REPEAT "0" 64 _different_hash)
execute_process(COMMAND "${CMAKE_COMMAND}" -S "${_root}/project" -B "${_root}/changed" -G Ninja
    "-DSHARED_CACHE=${_root}/cache" "-DCACHE_MODULE=${CMAKE_CURRENT_LIST_DIR}/../DependencyCache.cmake"
    "-DARCHIVE=${_root}/fixture.tar" "-DARCHIVE_HASH=${_different_hash}"
    "-DDEPENDENCY_BUILD_DIR=${_root}/dependency-changed"
    RESULT_VARIABLE _changed_result OUTPUT_QUIET ERROR_QUIET)
if(_changed_result STREQUAL "0")
  message(FATAL_ERROR "Changed source identity incorrectly reused the cached checkout")
endif()

# Populate-then-patch consumers use the older FetchContent entry point.
file(MAKE_DIRECTORY "${_root}/legacy-project")
file(COPY_FILE "${_root}/fixture.offline" "${_root}/legacy.tar")
file(WRITE "${_root}/legacy-project/CMakeLists.txt" [=[
cmake_minimum_required(VERSION 3.30)
project(fetch_cache NONE)
set(CMAKE_BUILD_TYPE Debug)
set(DEPENDENCY_CACHE_ROOT "${SHARED_CACHE}")
include("${CACHE_MODULE}")
dependency_cache_declare(fixture URL "file://${ARCHIVE}" URL_HASH "SHA256=${ARCHIVE_HASH}")
fetchcontent_getproperties(fixture)
if(NOT fixture_POPULATED)
  dependency_cache_populate(fixture)
endif()
add_subdirectory("${fixture_SOURCE_DIR}" "${fixture_BINARY_DIR}")
]=])
set(_legacy "${CMAKE_COMMAND}" -S "${_root}/legacy-project" -G Ninja
    "-DSHARED_CACHE=${_root}/legacy-cache" "-DCACHE_MODULE=${CMAKE_CURRENT_LIST_DIR}/../DependencyCache.cmake"
    "-DARCHIVE=${_root}/legacy.tar" "-DARCHIVE_HASH=${_hash}")
execute_process(COMMAND ${_legacy} -B "${_root}/legacy-first" COMMAND_ERROR_IS_FATAL ANY)
file(RENAME "${_root}/legacy.tar" "${_root}/legacy.offline")
execute_process(COMMAND ${_legacy} -B "${_root}/legacy-second" COMMAND_ERROR_IS_FATAL ANY)

# Revisit an existing parent after another parent replaced the shared source.
# Parent-local FetchContent stamps must not mask the changed checkout.
file(RENAME "${_root}/fixture.offline" "${_root}/fixture.tar")
file(WRITE "${_root}/archive/source/version.txt" "second\n")
execute_process(COMMAND "${CMAKE_COMMAND}" -E tar cf "${_root}/fixture2.tar" --format=gnutar source
                WORKING_DIRECTORY "${_root}/archive" COMMAND_ERROR_IS_FATAL ANY)
file(SHA256 "${_root}/fixture2.tar" _hash2)
execute_process(COMMAND "${CMAKE_COMMAND}" -S "${_root}/project" -B "${_root}/second" -G Ninja
    "-DSHARED_CACHE=${_root}/cache" "-DCACHE_MODULE=${CMAKE_CURRENT_LIST_DIR}/../DependencyCache.cmake"
    "-DARCHIVE=${_root}/fixture2.tar" "-DARCHIVE_HASH=${_hash2}"
    "-DDEPENDENCY_BUILD_DIR=${_root}/dependency-second" COMMAND_ERROR_IS_FATAL ANY)
if(NOT EXISTS "${_source_root}/fixture/version.txt")
  message(FATAL_ERROR "Changed source was not populated")
endif()
execute_process(COMMAND ${_command} -B "${_root}/first"
                "-DDEPENDENCY_BUILD_DIR=${_root}/dependency-first" COMMAND_ERROR_IS_FATAL ANY)
if(EXISTS "${_source_root}/fixture/version.txt")
  message(FATAL_ERROR "Parent-local stamps retained the wrong shared source version")
endif()

# Older consumers use the ExternalProject population implementation. Its
# sub-build stamps must be invalidated on the same version round-trip.
set(_old_command "${CMAKE_COMMAND}" -S "${_root}/project" -G Ninja
    "-DTEST_OLD_POPULATION=ON" "-DSHARED_CACHE=${_root}/old-cache"
    "-DCACHE_MODULE=${CMAKE_CURRENT_LIST_DIR}/../DependencyCache.cmake")
execute_process(COMMAND ${_old_command} -B "${_root}/old-first"
    "-DARCHIVE=${_root}/fixture.tar" "-DARCHIVE_HASH=${_hash}"
    "-DDEPENDENCY_BUILD_DIR=${_root}/old-dependency-first" COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND ${_old_command} -B "${_root}/old-second"
    "-DARCHIVE=${_root}/fixture2.tar" "-DARCHIVE_HASH=${_hash2}"
    "-DDEPENDENCY_BUILD_DIR=${_root}/old-dependency-second" COMMAND_ERROR_IS_FATAL ANY)
file(GLOB _old_sources "${_root}/old-cache/Debug/src/*/fixture/version.txt")
if(NOT _old_sources)
  message(FATAL_ERROR "Old population did not update the shared source")
endif()
execute_process(COMMAND ${_old_command} -B "${_root}/old-first"
    "-DARCHIVE=${_root}/fixture.tar" "-DARCHIVE_HASH=${_hash}"
    "-DDEPENDENCY_BUILD_DIR=${_root}/old-dependency-first" COMMAND_ERROR_IS_FATAL ANY)
file(GLOB _old_sources "${_root}/old-cache/Debug/src/*/fixture/version.txt")
if(_old_sources)
  message(FATAL_ERROR "Old population retained the wrong shared source version")
endif()
