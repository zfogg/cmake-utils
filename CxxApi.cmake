include_guard(GLOBAL)

# Apply this to the targets that compile the implementation, including object
# libraries that supply sources to a shared library.
function(cmake_utils_set_explicit_api target)
  set_target_properties("${target}" PROPERTIES
    C_VISIBILITY_PRESET hidden
    CXX_VISIBILITY_PRESET hidden
    OBJC_VISIBILITY_PRESET hidden
    OBJCXX_VISIBILITY_PRESET hidden
    VISIBILITY_INLINES_HIDDEN YES
    WINDOWS_EXPORT_ALL_SYMBOLS NO)
endfunction()

# <check> is an ALL target by default. Add it as a dependency of each consumer
# whose link must wait for validation.
function(cmake_utils_assert_exports check)
  cmake_parse_arguments(PARSE_ARGV 1 ARG "EXCLUDE_FROM_ALL" "TARGET" "CONFIGURATIONS;REQUIRED;FORBIDDEN")
  if(ARG_UNPARSED_ARGUMENTS OR ARG_KEYWORDS_MISSING_VALUES OR NOT TARGET "${ARG_TARGET}"
     OR (NOT ARG_REQUIRED AND NOT ARG_FORBIDDEN))
    message(FATAL_ERROR "cmake_utils_assert_exports requires TARGET and REQUIRED and/or FORBIDDEN")
  endif()
  get_target_property(kind "${ARG_TARGET}" TYPE)
  if(NOT kind MATCHES "^(SHARED|MODULE)_LIBRARY$")
    message(FATAL_ERROR "Export assertions require a shared or module library")
  endif()

  # Avoid requiring an inspection tool on a single-config Debug build.
  if(ARG_CONFIGURATIONS AND NOT CMAKE_CONFIGURATION_TYPES)
    string(TOUPPER "${CMAKE_BUILD_TYPE}" build_type)
    string(TOUPPER "${ARG_CONFIGURATIONS}" configurations)
    if(NOT build_type IN_LIST configurations)
      add_custom_target("${check}")
      return()
    endif()
  endif()

  if(WIN32)
    set(format PE)
    find_program(tool NAMES llvm-readobj REQUIRED NO_CACHE)
  elseif(APPLE)
    set(format MACHO)
    set(tool "${CMAKE_NM}")
  elseif(UNIX)
    set(format ELF)
    set(tool "${CMAKE_NM}")
  endif()
  if(NOT tool)
    message(FATAL_ERROR "No dynamic export inspection tool for ${CMAKE_SYSTEM_NAME}")
  endif()

  set(script "${CMAKE_CURRENT_FUNCTION_LIST_DIR}/CxxApiCheck.cmake")
  set(stamp "${CMAKE_CURRENT_BINARY_DIR}/${check}/$<CONFIG>/exports.ok")
  set(manifest "${CMAKE_CURRENT_BINARY_DIR}/${check}/symbols.cmake")
  file(CONFIGURE OUTPUT "${manifest}" CONTENT
    "set(required [==[@ARG_REQUIRED@]==])\nset(forbidden [==[@ARG_FORBIDDEN@]==])\n" @ONLY)

  add_custom_command(OUTPUT "${stamp}"
    COMMAND "${CMAKE_COMMAND}" "-Dlibrary=$<TARGET_FILE:${ARG_TARGET}>"
      "-Dformat=${format}" "-Dtool=${tool}" "-Dstamp=${stamp}"
      "-Dmanifest=${manifest}" -P "${script}"
    DEPENDS "${ARG_TARGET}" "${tool}" "${script}" "${manifest}"
    COMMENT "Checking dynamic exports of ${ARG_TARGET}"
    VERBATIM)

  set(default_target ALL)
  if(ARG_EXCLUDE_FROM_ALL)
    unset(default_target)
  endif()
  set(dependency "${stamp}")
  if(ARG_CONFIGURATIONS)
    string(REPLACE ";" "," configurations "${ARG_CONFIGURATIONS}")
    set(dependency "$<$<CONFIG:${configurations}>:${stamp}>")
  endif()
  add_custom_target("${check}" ${default_target} DEPENDS "${dependency}")
endfunction()
