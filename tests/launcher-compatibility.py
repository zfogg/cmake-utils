#!/usr/bin/env python3
"""Exercise launcher selection and old/invalid version fallback in script mode."""
import os
from pathlib import Path
import subprocess
import tempfile
import shutil


def main():
    module = Path(__file__).resolve().parent.parent
    with tempfile.TemporaryDirectory(prefix="cmake-utils compatibility ") as tmp:
        root = Path(tmp)
        fake = root / ("old-sccache.cmd" if os.name == "nt" else "old-sccache")
        if os.name == "nt":
            fake.write_text("@echo sccache 0.20.0\n")
        else:
            fake.write_text("#!/bin/sh\necho sccache 0.20.0\n")
            fake.chmod(0o755)
        current = root / ("current-sccache.cmd" if os.name == "nt" else "current-sccache")
        prerelease = root / ("prerelease-sccache.cmd" if os.name == "nt" else "prerelease-sccache")
        for path, version in ((current, "0.21.0"), (prerelease, "0.21.0-rc.1")):
            path.write_text(("@echo " if os.name == "nt" else "#!/bin/sh\necho ") + f"sccache {version}\n")
            if os.name != "nt":
                path.chmod(0o755)
        script = root / "test.cmake"
        script.write_text(r'''
cmake_minimum_required(VERSION 3.20)
if(DEFINED SOURCE_ROOT)
  set(CMAKE_SOURCE_DIR "${SOURCE_ROOT}")
endif()
set(USE_SCCACHE_THINLTO OFF)
if(NOT MODE STREQUAL "git")
  set(CMAKE_FIND_USE_SYSTEM_ENVIRONMENT_PATH FALSE)
  set(CMAKE_FIND_USE_CMAKE_SYSTEM_PATH FALSE)
endif()
set(CMAKE_C_COMPILER_LAUNCHER "user-ccache-wrapper" CACHE STRING "")
if(MODE STREQUAL "old")
  set(CMAKE_UTILS_SCCACHE_EXECUTABLE "${FAKE}")
elseif(MODE STREQUAL "prerelease")
  set(CMAKE_UTILS_SCCACHE_EXECUTABLE "${PRERELEASE}")
elseif(MODE STREQUAL "nogit" OR MODE STREQUAL "git" OR MODE STREQUAL "win-clang")
  set(CMAKE_UTILS_SCCACHE_EXECUTABLE "${CURRENT}")
  if(MODE STREQUAL "win-clang")
    set(CMAKE_C_COMPILER_LOADED TRUE)
    set(CMAKE_C_COMPILER_ID "Clang")
    set(CMAKE_C_SIMULATE_ID "MSVC")
    set(CMAKE_C_COMPILER_FRONTEND_VARIANT "GNU")
    set(CMAKE_C_COMPILER_VERSION "23.1.3")
    set(CMAKE_CXX_COMPILER_LOADED TRUE)
    set(CMAKE_CXX_COMPILER_ID "Clang")
    set(CMAKE_CXX_SIMULATE_ID "MSVC")
    set(CMAKE_CXX_COMPILER_FRONTEND_VARIANT "GNU")
    set(CMAKE_CXX_COMPILER_VERSION "23.1.3")
  endif()
elseif(MODE STREQUAL "invalid")
  set(CMAKE_UTILS_SCCACHE_EXECUTABLE "${CMAKE_COMMAND}")
elseif(MODE STREQUAL "win-clang")
  foreach(_lang C CXX)
    if(NOT CMAKE_${_lang}_COMPILE_OPTIONS_MSVC_RUNTIME_LIBRARY_MultiThreaded STREQUAL "-fms-runtime-lib=static" OR
       NOT CMAKE_${_lang}_COMPILE_OPTIONS_MSVC_RUNTIME_LIBRARY_MultiThreadedDebug STREQUAL "-fms-runtime-lib=static_dbg" OR
       NOT CMAKE_${_lang}_COMPILE_OPTIONS_MSVC_RUNTIME_LIBRARY_MultiThreadedDLL STREQUAL "-fms-runtime-lib=dll" OR
       NOT CMAKE_${_lang}_COMPILE_OPTIONS_MSVC_RUNTIME_LIBRARY_MultiThreadedDebugDLL STREQUAL "-fms-runtime-lib=dll_dbg" OR
       NOT "${CMAKE_${_lang}_COMPILE_OPTIONS_MSVC_DEBUG_INFORMATION_FORMAT_Embedded}" STREQUAL "-g;-gcodeview")
      message(FATAL_ERROR "Windows GNU-Clang sccache runtime/debug flags were not rewritten for ${_lang}")
    endif()
  endforeach()
elseif(MODE STREQUAL "ccache")
  set(CMAKE_UTILS_SCCACHE_EXECUTABLE "CMAKE_UTILS_SCCACHE_EXECUTABLE-NOTFOUND")
  set(CMAKE_UTILS_CCACHE_EXECUTABLE "${CMAKE_COMMAND}")
else()
  set(CMAKE_UTILS_SCCACHE_EXECUTABLE "CMAKE_UTILS_SCCACHE_EXECUTABLE-NOTFOUND")
  set(CMAKE_UTILS_CCACHE_EXECUTABLE "CMAKE_UTILS_CCACHE_EXECUTABLE-NOTFOUND")
endif()
include("${MODULE}/CacheLauncher.cmake")
cmake_utils_configure_cache_launcher()
if(NOT CMAKE_C_COMPILER_LAUNCHER STREQUAL "user-ccache-wrapper")
  message(FATAL_ERROR "User-owned launcher was overwritten")
endif()
if(MODE STREQUAL "old" OR MODE STREQUAL "invalid" OR MODE STREQUAL "prerelease")
  if(NOT CMAKE_UTILS_CACHE_TOOL STREQUAL "sccache" OR
     CMAKE_CXX_COMPILER_LAUNCHER MATCHES "cmake-utils-sccache-env")
    message(FATAL_ERROR "Unrecognised sccache version did not retain legacy launcher")
  endif()
elseif(MODE STREQUAL "nogit" OR MODE STREQUAL "git")
  if(NOT CMAKE_CXX_COMPILER_LAUNCHER MATCHES "cmake-utils-sccache-env")
    message(FATAL_ERROR "Missing Git did not enable source-directory fallback")
  endif()
  file(READ "${CMAKE_BINARY_DIR}/CMakeFiles/cmake-utils-sccache-env.cmake" _script)
  if(MODE STREQUAL "git")
    file(TO_CMAKE_PATH "${EXPECT_ROOT}" _source)
  else()
    file(TO_CMAKE_PATH "${CMAKE_SOURCE_DIR}" _source)
  endif()
  string(FIND "${_script}" "${_source}" _found)
  if(_found EQUAL -1)
    message(FATAL_ERROR "Missing Git fallback did not use the source directory")
  endif()
elseif(MODE STREQUAL "win-clang")
  foreach(_lang C CXX)
    if(NOT CMAKE_${_lang}_COMPILE_OPTIONS_MSVC_RUNTIME_LIBRARY_MultiThreaded STREQUAL "-fms-runtime-lib=static" OR
       NOT CMAKE_${_lang}_COMPILE_OPTIONS_MSVC_RUNTIME_LIBRARY_MultiThreadedDebug STREQUAL "-fms-runtime-lib=static_dbg" OR
       NOT CMAKE_${_lang}_COMPILE_OPTIONS_MSVC_RUNTIME_LIBRARY_MultiThreadedDLL STREQUAL "-fms-runtime-lib=dll" OR
       NOT CMAKE_${_lang}_COMPILE_OPTIONS_MSVC_RUNTIME_LIBRARY_MultiThreadedDebugDLL STREQUAL "-fms-runtime-lib=dll_dbg" OR
       NOT "${CMAKE_${_lang}_COMPILE_OPTIONS_MSVC_DEBUG_INFORMATION_FORMAT_Embedded}" STREQUAL "-g;-gcodeview")
      message(FATAL_ERROR "Windows GNU-Clang sccache runtime/debug flags were not rewritten for ${_lang}")
    endif()
  endforeach()
elseif(MODE STREQUAL "ccache")
  if(NOT CMAKE_UTILS_CACHE_TOOL STREQUAL "ccache" OR
     NOT CMAKE_CXX_COMPILER_LAUNCHER STREQUAL CMAKE_COMMAND)
    message(FATAL_ERROR "ccache fallback failed")
  endif()
elseif(DEFINED CMAKE_CXX_COMPILER_LAUNCHER)
  message(FATAL_ERROR "A launcher was installed when no cache was available")
endif()
''')
        env = os.environ.copy()
        env["SCCACHE_DIR"] = str(root / "cache")
        for mode in ("old", "prerelease", "invalid", "nogit", "win-clang", "ccache", "missing"):
            subprocess.run(["cmake", f"-DMODE={mode}", f"-DMODULE={module}",
                            f"-DFAKE={fake}", f"-DPRERELEASE={prerelease}",
                            f"-DCURRENT={current}", "-P", str(script)], cwd=root,
                           env=env, check=True)
            print(f"passed {mode} launcher selection", flush=True)
        repo = root / "repository"
        nested = repo / "nested"
        nested.mkdir(parents=True)
        subprocess.run([shutil.which("git"), "init", str(repo)], env=env,
                       stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True)
        sources = [nested]
        alias = root / "repository link"
        try:
            alias.symlink_to(repo, target_is_directory=True)
            sources.append(alias / "nested")
        except OSError:
            print("directory symlink unavailable; skipping symlink case", flush=True)
        for source in sources:
            subprocess.run(["cmake", "-DMODE=git", f"-DMODULE={module}",
                            f"-DCURRENT={current}", f"-DSOURCE_ROOT={source}",
                            f"-DEXPECT_ROOT={repo}", "-P", str(script)],
                           cwd=root, env=env, check=True)
        print("passed nested Git root discovery", flush=True)


if __name__ == "__main__":
    main()
