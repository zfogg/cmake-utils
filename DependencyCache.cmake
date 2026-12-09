include_guard(GLOBAL)
set(DEPENDENCY_CACHE_ROOT "${PROJECT_SOURCE_DIR}/.deps-cache"
    CACHE PATH "Persistent dependency cache")
set(DEPENDENCY_CACHE_PLATFORM "" CACHE STRING "Override host cache platform")
if(NOT DEPENDENCY_CACHE_PLATFORM)
  if(DEFINED ENV{CXX_TEMPLATE_DOCKER_DISTRO}
     AND NOT "$ENV{CXX_TEMPLATE_DOCKER_DISTRO}" STREQUAL "")
    string(TOLOWER "$ENV{CXX_TEMPLATE_DOCKER_DISTRO}" distro)
    if(NOT distro MATCHES "^[a-z0-9_-]+$")
      message(
        FATAL_ERROR
          "CXX_TEMPLATE_DOCKER_DISTRO must be a simple distribution identifier")
    endif()
    set(DEPENDENCY_CACHE_PLATFORM "Docker/${distro}")
  elseif(CMAKE_HOST_WIN32)
    set(DEPENDENCY_CACHE_PLATFORM Windows)
  elseif(CMAKE_HOST_APPLE)
    set(DEPENDENCY_CACHE_PLATFORM macOS)
  elseif(EXISTS "/.dockerenv")
    set(distro unknown)
    if(EXISTS "/etc/os-release")
      file(STRINGS "/etc/os-release" distro_line REGEX "^ID=")
      if(distro_line MATCHES "^ID=\"?([A-Za-z0-9_-]+)")
        string(TOLOWER "${CMAKE_MATCH_1}" distro)
      endif()
    endif()
    set(DEPENDENCY_CACHE_PLATFORM "Docker/${distro}")
  elseif(DEFINED ENV{WSL_DISTRO_NAME})
    string(TOLOWER "$ENV{WSL_DISTRO_NAME}" distro)
    string(REGEX REPLACE "[^a-z0-9_-]" "-" distro "${distro}")
    if(distro MATCHES "^ubuntu")
      set(distro ubuntu)
    elseif(distro MATCHES "^arch")
      set(distro arch)
    endif()
    set(DEPENDENCY_CACHE_PLATFORM "WSL/${distro}")
  else()
    set(DEPENDENCY_CACHE_PLATFORM Linux)
  endif()
endif()
if(NOT DEPENDENCY_CACHE_PLATFORM MATCHES "^[A-Za-z0-9_-]+(/[A-Za-z0-9_-]+)?$")
  message(
    FATAL_ERROR
      "DEPENDENCY_CACHE_PLATFORM must be a relative platform or platform/distribution"
  )
endif()
if(NOT CMAKE_BUILD_TYPE)
  message(FATAL_ERROR "Set CMAKE_BUILD_TYPE for the dependency cache")
endif()
if(NOT CMAKE_BUILD_TYPE MATCHES "^[A-Za-z0-9_-]+$")
  message(FATAL_ERROR "CMAKE_BUILD_TYPE must be a simple directory name")
endif()
set(DEPENDENCY_CACHE_SRC_DIR ""
    CACHE PATH "Override dependency sources directory")
set(DEPENDENCY_CACHE_BUILD_DIR ""
    CACHE PATH "Override dependency build directory")
if(NOT DEPENDENCY_CACHE_SRC_DIR)
  set(DEPENDENCY_CACHE_SRC_DIR
      "${DEPENDENCY_CACHE_ROOT}/${CMAKE_BUILD_TYPE}/${DEPENDENCY_CACHE_PLATFORM}/src"
  )
endif()
if(NOT DEPENDENCY_CACHE_BUILD_DIR)
  set(DEPENDENCY_CACHE_BUILD_DIR
      "${DEPENDENCY_CACHE_ROOT}/${CMAKE_BUILD_TYPE}/${DEPENDENCY_CACHE_PLATFORM}/build"
  )
endif()
set(DEPENDENCY_CACHE_EFFECTIVE_BUILD_DIR "${DEPENDENCY_CACHE_BUILD_DIR}"
    CACHE INTERNAL "Resolved dependency build directory" FORCE)
file(MAKE_DIRECTORY "${DEPENDENCY_CACHE_SRC_DIR}"
     "${DEPENDENCY_CACHE_BUILD_DIR}")
message(
  STATUS
    "Dependency cache: ${DEPENDENCY_CACHE_PLATFORM} (${CMAKE_HOST_SYSTEM_PROCESSOR} host, ${CMAKE_SYSTEM_PROCESSOR} target)"
)
