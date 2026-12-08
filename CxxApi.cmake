# The build invokes this module directly in script mode to inspect the linked library.
if(CMAKE_SCRIPT_MODE_FILE STREQUAL CMAKE_CURRENT_LIST_FILE)
  cmake_minimum_required(VERSION 3.20)
endif()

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

# Visual Studio and standalone Build Tools may be installed outside PATH.
function(_cmake_utils_find_pe_inspector tool_out format_out)
  find_program(readobj NAMES llvm-readobj NO_CACHE)
  if(readobj)
    set(${tool_out} "${readobj}" PARENT_SCOPE)
    set(${format_out} PE_LLVM PARENT_SCOPE)
    return()
  endif()

  get_filename_component(linker_dir "${CMAKE_LINKER}" DIRECTORY)
  find_program(dumpbin NAMES dumpbin HINTS "${linker_dir}" NO_CACHE)
  if(NOT dumpbin)
    find_program(vswhere NAMES vswhere NO_CACHE HINTS
      "$ENV{ProgramFiles\(x86\)}/Microsoft Visual Studio/Installer"
      "$ENV{ProgramFiles}/Microsoft Visual Studio/Installer")
    if(vswhere)
      execute_process(COMMAND "${vswhere}" -latest -products * -prerelease
        -find "VC/Tools/MSVC/**/bin/Host*/*/dumpbin.exe"
        RESULT_VARIABLE result OUTPUT_VARIABLE paths OUTPUT_STRIP_TRAILING_WHITESPACE)
      if(result STREQUAL "0" AND paths)
        string(REGEX MATCH "^[^\r\n]+" dumpbin "${paths}")
        file(TO_CMAKE_PATH "${dumpbin}" dumpbin)
      endif()
    endif()
  endif()
  if(dumpbin)
    set(${tool_out} "${dumpbin}" PARENT_SCOPE)
    set(${format_out} PE_MSVC PARENT_SCOPE)
    return()
  endif()

  find_program(objdump NAMES objdump x86_64-w64-mingw32-objdump i686-w64-mingw32-objdump
    aarch64-w64-mingw32-objdump HINTS "${linker_dir}" NO_CACHE)
  set(${tool_out} "${objdump}" PARENT_SCOPE)
  set(${format_out} PE_GNU PARENT_SCOPE)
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
    _cmake_utils_find_pe_inspector(tool format)
    if(NOT tool)
      message(FATAL_ERROR "Windows export assertions require llvm-readobj, Visual Studio dumpbin, or GNU objdump")
    endif()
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

  set(script "${CMAKE_CURRENT_FUNCTION_LIST_FILE}")
  set(stamp "${CMAKE_CURRENT_BINARY_DIR}/${check}/$<CONFIG>/exports.ok")
  set(manifest "${CMAKE_CURRENT_BINARY_DIR}/${check}/symbols.cmake")
  file(CONFIGURE OUTPUT "${manifest}" CONTENT
    "set(required [==[@ARG_REQUIRED@]==])\nset(forbidden [==[@ARG_FORBIDDEN@]==])\n" @ONLY)

  set(enabled 1)
  if(ARG_CONFIGURATIONS)
    string(REPLACE ";" "," configurations "${ARG_CONFIGURATIONS}")
    set(enabled "$<CONFIG:${configurations}>")
  endif()
  add_custom_command(OUTPUT "${stamp}"
    COMMAND "${CMAKE_COMMAND}" "-Dlibrary=$<TARGET_FILE:${ARG_TARGET}>"
      "-Denabled=${enabled}" "-Dformat=${format}" "-Dtool=${tool}" "-Dstamp=${stamp}"
      "-Dmanifest=${manifest}" -P "${script}"
    DEPENDS "${ARG_TARGET}" "${tool}" "${script}" "${manifest}"
    COMMENT "Checking dynamic exports of ${ARG_TARGET}"
    VERBATIM)

  set(default_target ALL)
  if(ARG_EXCLUDE_FROM_ALL)
    unset(default_target)
  endif()
  add_custom_target("${check}" ${default_target} DEPENDS "${stamp}")
endfunction()

function(_cmake_utils_check_exports library enabled format tool stamp manifest)
  # Multi-config generators can schedule this output for every configuration.
  # Stamp inactive configurations without invoking the symbol inspection tool.
  if(NOT enabled)
    file(TOUCH "${stamp}")
    return()
  endif()

  # A failed check must not leave an up-to-date output, even if it was run
  # following a previously successful check.
  file(REMOVE "${stamp}")
  include("${manifest}")

  if(format STREQUAL "PE_LLVM")
    set(arguments --coff-exports)
  elseif(format STREQUAL "PE_MSVC")
    set(arguments /nologo /exports)
  elseif(format STREQUAL "PE_GNU")
    set(arguments -p)
  elseif(format STREQUAL "MACHO")
    set(arguments -gU -j)
  elseif(format STREQUAL "ELF")
    set(arguments -D --defined-only -g -P)
  else()
    message(FATAL_ERROR "Unsupported dynamic export format: ${format}")
  endif()

  execute_process(COMMAND "${CMAKE_COMMAND}" -E env LC_ALL=C "${tool}" ${arguments} "${library}"
    RESULT_VARIABLE result OUTPUT_VARIABLE output ERROR_VARIABLE error)
  if(NOT result STREQUAL "0")
    message(FATAL_ERROR "Cannot read exports of ${library}: ${result}\n${error}")
  endif()

  string(REPLACE "\r" "" output "${output}")
  string(REPLACE "\n" ";" lines "${output}")
  set(exports)
  foreach(line IN LISTS lines)
    if(format STREQUAL "PE_LLVM")
      if(NOT line MATCHES "^ +Name: ([^ ]+)$")
        continue()
      endif()
      set(symbol "${CMAKE_MATCH_1}")
    elseif(format STREQUAL "PE_MSVC")
      if(NOT line MATCHES "^[ \t]+[0-9]+[ \t]+[0-9A-Fa-f]+[ \t]+([0-9A-Fa-f]+[ \t]+)?([^ \t]+)")
        continue()
      endif()
      set(symbol "${CMAKE_MATCH_2}")
    elseif(format STREQUAL "PE_GNU")
      if(line MATCHES "^\\[Ordinal/Name Pointer\\] Table")
        set(in_name_table TRUE)
      elseif(in_name_table AND line STREQUAL "")
        break()
      endif()
      # Newer binutils prints the ordinal and hint before each name.
      if(NOT in_name_table OR NOT line MATCHES
          "^[ \t]*\\[[ \t]*[0-9]+\\][ \t]+(\\+base\\[[ \t]*[0-9]+\\][ \t]+[0-9A-Fa-f]+[ \t]+)?([^ \t]+)")
        continue()
      endif()
      set(symbol "${CMAKE_MATCH_2}")
    elseif(format STREQUAL "MACHO")
      if(NOT line MATCHES "^_([^ ]+)$")
        continue()
      endif()
      set(symbol "${CMAKE_MATCH_1}")
    else()
      if(NOT line MATCHES "^([^ @]+)(@[^ ]+)? +[A-Za-z] ")
        continue()
      endif()
      set(symbol "${CMAKE_MATCH_1}")
    endif()
    list(APPEND exports "${symbol}")
  endforeach()

  set(missing)
  foreach(symbol IN LISTS required)
    if(NOT symbol IN_LIST exports)
      list(APPEND missing "${symbol}")
    endif()
  endforeach()
  set(unexpected)
  foreach(symbol IN LISTS forbidden)
    if(symbol IN_LIST exports)
      list(APPEND unexpected "${symbol}")
    endif()
  endforeach()
  if(missing OR unexpected)
    string(JOIN ", " missing ${missing})
    string(JOIN ", " unexpected ${unexpected})
    message(FATAL_ERROR "Unexpected export table in ${library}\n  Missing: ${missing}\n  Forbidden: ${unexpected}")
  endif()
  file(TOUCH "${stamp}")
endfunction()

if(CMAKE_SCRIPT_MODE_FILE STREQUAL CMAKE_CURRENT_LIST_FILE)
  _cmake_utils_check_exports("${library}" "${enabled}" "${format}" "${tool}" "${stamp}" "${manifest}")
endif()
