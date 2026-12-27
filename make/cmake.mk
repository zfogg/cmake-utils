# Reusable Neovim-style GNU Make driver for CMake projects.
#
# Include from a project's top-level Makefile after setting optional overrides:
#   CMAKE_UTILS_SOURCE_DIR          CMake source dir (default: .)
#   CMAKE_UTILS_BUILD_DIR_LAYOUT    flat (default: build) or by-type (build/$(BUILD_TYPE))
#   CMAKE_UTILS_DEFAULT_BUILD_TYPE  Default CMake build type when DEBUG/RELEASE unset (default: Release)
#   CMAKE_UTILS_CONFIGURE_PREREQS   Prerequisites for configure target (default: empty)
#   CMAKE_UTILS_EXTRA_CONFIGURE_ARGS Extra flags passed to CMake configure (default: empty)
#   CMAKE_UTILS_ENABLE_TEST_TARGET  1 (default) to define `test`, 0 if the project defines its own
#   CMAKE_UTILS_ENABLE_CLEAN_TARGET 1 (default) to define `clean`, 0 if the project defines its own
#   CMAKE_UTILS_UNINSTALL_SCRIPT    Path to uninstall.py (default: $(CMAKE_UTILS_MAKE_DIR)uninstall.py)
#
# Supported user options:
#   DEBUG=1|0 / RELEASE=1|0         Select Debug or Release (conflicting pairs fail)
#   BUILD_TYPE / CMAKE_BUILD_TYPE   Explicit CMake build type
#   BUILD_DIR                       Build directory override
#   PREFIX / prefix / CMAKE_INSTALL_PREFIX
#                                   Install prefix (required on Windows; defaults to
#                                   $(HOME)/.local without sudo, /usr with sudo on Linux,
#                                   /opt/homebrew on Apple Silicon macOS, /usr/local on Intel macOS)
#   DESTDIR                         Staging root prepended to PREFIX for fakeroot/packaging installs
#   JOBS                            Parallel build/test job count (optional)
#   CMAKE_ARGS / CMAKE_EXTRA_FLAGS / EXTRA_CMAKE_ARGS
#                                   Extra arguments forwarded to CMake configure

CMAKE_UTILS_MAKE_DIR := $(dir $(abspath $(lastword $(MAKEFILE_LIST))))
CMAKE_UTILS_SOURCE_DIR ?= .
CMAKE_UTILS_BUILD_DIR_LAYOUT ?= flat
CMAKE_UTILS_DEFAULT_BUILD_TYPE ?= Release
CMAKE_UTILS_CONFIGURE_PREREQS ?=
CMAKE_UTILS_EXTRA_CONFIGURE_ARGS ?=
CMAKE_UTILS_ENABLE_TEST_TARGET ?= 1
CMAKE_UTILS_ENABLE_CLEAN_TARGET ?= 1
CMAKE_UTILS_UNINSTALL_SCRIPT ?= $(CMAKE_UTILS_MAKE_DIR)uninstall.py

# =============================================================================
# Build mode resolution (DEBUG=1|0, RELEASE=1|0, BUILD_TYPE, CMAKE_BUILD_TYPE)
# =============================================================================

_CMAKE_UTILS_RAW_DEBUG := $(strip $(DEBUG))
_CMAKE_UTILS_RAW_RELEASE := $(strip $(RELEASE))
_CMAKE_UTILS_RAW_BUILD_TYPE := $(strip $(BUILD_TYPE))
_CMAKE_UTILS_RAW_CMAKE_BUILD_TYPE := $(strip $(CMAKE_BUILD_TYPE))

ifneq ($(_CMAKE_UTILS_RAW_DEBUG),)
ifeq ($(filter 0 1,$(_CMAKE_UTILS_RAW_DEBUG)),)
$(error DEBUG must be 0 or 1 (got '$(DEBUG)'))
endif
endif
ifneq ($(_CMAKE_UTILS_RAW_RELEASE),)
ifeq ($(filter 0 1,$(_CMAKE_UTILS_RAW_RELEASE)),)
$(error RELEASE must be 0 or 1 (got '$(RELEASE)'))
endif
endif
ifneq ($(_CMAKE_UTILS_RAW_DEBUG),)
ifneq ($(_CMAKE_UTILS_RAW_RELEASE),)
ifeq ($(_CMAKE_UTILS_RAW_DEBUG),$(_CMAKE_UTILS_RAW_RELEASE))
$(error Conflicting build flags: DEBUG=$(_CMAKE_UTILS_RAW_DEBUG) and RELEASE=$(_CMAKE_UTILS_RAW_RELEASE) cannot both be $(_CMAKE_UTILS_RAW_DEBUG))
endif
endif
endif

ifneq ($(_CMAKE_UTILS_RAW_DEBUG),)
_CMAKE_UTILS_EXPLICIT_MODE := 1
BUILD_TYPE := $(if $(filter 1,$(_CMAKE_UTILS_RAW_DEBUG)),Debug,Release)
CMAKE_BUILD_TYPE := $(BUILD_TYPE)
else ifneq ($(_CMAKE_UTILS_RAW_RELEASE),)
_CMAKE_UTILS_EXPLICIT_MODE := 1
BUILD_TYPE := $(if $(filter 1,$(_CMAKE_UTILS_RAW_RELEASE)),Release,Debug)
CMAKE_BUILD_TYPE := $(BUILD_TYPE)
else ifneq ($(_CMAKE_UTILS_RAW_BUILD_TYPE)$(_CMAKE_UTILS_RAW_CMAKE_BUILD_TYPE),)
_CMAKE_UTILS_EXPLICIT_MODE := 1
ifeq ($(origin BUILD_TYPE),command line)
BUILD_TYPE := $(_CMAKE_UTILS_RAW_BUILD_TYPE)
CMAKE_BUILD_TYPE := $(BUILD_TYPE)
else ifeq ($(origin CMAKE_BUILD_TYPE),command line)
CMAKE_BUILD_TYPE := $(_CMAKE_UTILS_RAW_CMAKE_BUILD_TYPE)
BUILD_TYPE := $(CMAKE_BUILD_TYPE)
else ifneq ($(_CMAKE_UTILS_RAW_CMAKE_BUILD_TYPE),)
CMAKE_BUILD_TYPE := $(_CMAKE_UTILS_RAW_CMAKE_BUILD_TYPE)
BUILD_TYPE ?= $(CMAKE_BUILD_TYPE)
else
BUILD_TYPE := $(_CMAKE_UTILS_RAW_BUILD_TYPE)
CMAKE_BUILD_TYPE := $(BUILD_TYPE)
endif
else
_CMAKE_UTILS_EXPLICIT_MODE := 0
BUILD_TYPE := $(CMAKE_UTILS_DEFAULT_BUILD_TYPE)
CMAKE_BUILD_TYPE := $(BUILD_TYPE)
endif

IS_DEBUG := $(if $(filter Debug,$(BUILD_TYPE)),1,0)
IS_RELEASE := $(if $(filter 1,$(IS_DEBUG)),0,1)
DEBUG := $(IS_DEBUG)
RELEASE := $(IS_RELEASE)

# =============================================================================
# Platform, tools, and build directory
# =============================================================================

ifeq ($(OS),Windows_NT)
UNAME_S ?= Windows_NT
UNAME_M ?= $(PROCESSOR_ARCHITECTURE)
CMAKE ?= cmake
CMAKE_GENERATOR ?= Ninja
else
UNAME_S ?= $(shell uname -s)
UNAME_M ?= $(shell uname -m)
CMAKE ?= $(shell command -v cmake3 >/dev/null 2>&1 && echo cmake3 || echo cmake)
CMAKE_GENERATOR ?= $(shell command -v ninja >/dev/null 2>&1 && echo Ninja || echo "Unix Makefiles")
endif

PYTHON ?= python3
JOBS ?=
CMAKE_ARGS ?=
CMAKE_EXTRA_FLAGS ?=
EXTRA_CMAKE_ARGS ?=

_CMAKE_UTILS_BUILD_ROOT := $(if $(filter .,$(CMAKE_UTILS_SOURCE_DIR)),build,$(CMAKE_UTILS_SOURCE_DIR)/build)

_CMAKE_UTILS_EXPLICIT_BUILD_DIR := 0
ifeq ($(origin BUILD_DIR),command line)
_CMAKE_UTILS_EXPLICIT_BUILD_DIR := 1
else ifeq ($(origin BUILD_DIR),environment)
_CMAKE_UTILS_EXPLICIT_BUILD_DIR := 1
else ifeq ($(origin BUILD_DIR),environment override)
_CMAKE_UTILS_EXPLICIT_BUILD_DIR := 1
endif

_CMAKE_UTILS_EXPLICIT_UNINSTALL_MODE := $(if $(filter 1,$(_CMAKE_UTILS_EXPLICIT_MODE) $(_CMAKE_UTILS_EXPLICIT_BUILD_DIR)),1,0)

ifeq ($(CMAKE_UTILS_BUILD_DIR_LAYOUT),by-type)
BUILD_DIR ?= $(_CMAKE_UTILS_BUILD_ROOT)/$(BUILD_TYPE)
else
BUILD_DIR ?= $(_CMAKE_UTILS_BUILD_ROOT)
endif

CMAKE_UTILS_PARALLEL_ARGS := $(if $(strip $(JOBS)),--parallel "$(JOBS)")

# =============================================================================
# Install prefix and DESTDIR resolution
# =============================================================================

HOMEBREW_PREFIX_CANDIDATE ?= /opt/homebrew
ifneq ($(strip $(SUDO_USER)$(DOAS_USER)),)
IS_ELEVATED := 1
else ifneq ($(UNAME_S),Windows_NT)
ifeq ($(shell id -u 2>/dev/null),0)
IS_ELEVATED := 1
else
IS_ELEVATED := 0
endif
else
IS_ELEVATED := 0
endif

ifeq ($(UNAME_S),Windows_NT)
DEFAULT_PREFIX :=
else ifeq ($(IS_ELEVATED),1)
ifeq ($(UNAME_S),Darwin)
ifneq ($(wildcard $(HOMEBREW_PREFIX_CANDIDATE)),)
DEFAULT_PREFIX := $(HOMEBREW_PREFIX_CANDIDATE)
else ifeq ($(UNAME_M),arm64)
DEFAULT_PREFIX := $(HOMEBREW_PREFIX_CANDIDATE)
else
DEFAULT_PREFIX := /usr/local
endif
else
DEFAULT_PREFIX := /usr
endif
else
DEFAULT_PREFIX := $(HOME)/.local
endif

_CMAKE_UTILS_PREFIX_FROM_ARGS := $(lastword $(patsubst -DCMAKE_INSTALL_PREFIX=%,%,$(filter -DCMAKE_INSTALL_PREFIX=%,$(CMAKE_ARGS) $(CMAKE_EXTRA_FLAGS) $(EXTRA_CMAKE_ARGS))))

ifeq ($(origin prefix),command line)
ifneq ($(origin PREFIX),command line)
PREFIX := $(prefix)
endif
endif
ifeq ($(origin CMAKE_INSTALL_PREFIX),command line)
ifneq ($(origin PREFIX),command line)
ifneq ($(origin prefix),command line)
PREFIX := $(CMAKE_INSTALL_PREFIX)
endif
endif
endif
ifneq ($(strip $(PREFIX)),)
else ifneq ($(strip $(prefix)),)
PREFIX := $(prefix)
else ifneq ($(strip $(CMAKE_INSTALL_PREFIX)),)
PREFIX := $(CMAKE_INSTALL_PREFIX)
else ifneq ($(strip $(_CMAKE_UTILS_PREFIX_FROM_ARGS)),)
PREFIX := $(_CMAKE_UTILS_PREFIX_FROM_ARGS)
else
PREFIX := $(DEFAULT_PREFIX)
endif
DESTDIR ?=

ifeq ($(wildcard $(BUILD_DIR)/CMakeCache.txt),)
_CMAKE_UTILS_GENERATOR_ARG := -G "$(CMAKE_GENERATOR)"
else
_CMAKE_UTILS_GENERATOR_ARG :=
endif

_CMAKE_UTILS_PREFIX_ARG := $(if $(strip $(PREFIX)),$(if $(filter $(strip $(PREFIX)),$(strip $(_CMAKE_UTILS_PREFIX_FROM_ARGS))),,-DCMAKE_INSTALL_PREFIX="$(PREFIX)"))

_CMAKE_UTILS_CONFIGURE_ARGS := $(_CMAKE_UTILS_GENERATOR_ARG) -S "$(CMAKE_UTILS_SOURCE_DIR)" -B "$(BUILD_DIR)" -DCMAKE_BUILD_TYPE="$(CMAKE_BUILD_TYPE)" $(CMAKE_UTILS_EXTRA_CONFIGURE_ARGS) $(_CMAKE_UTILS_PREFIX_ARG) $(CMAKE_ARGS) $(CMAKE_EXTRA_FLAGS) $(EXTRA_CMAKE_ARGS)

# =============================================================================
# Core targets (make == make build)
# =============================================================================

.DEFAULT_GOAL := all

.PHONY: all build configure reconfigure install uninstall distclean rebuild

all: build

configure: $(CMAKE_UTILS_CONFIGURE_PREREQS)
ifeq ($(OS),Windows_NT)
	"$(CMAKE)" $(_CMAKE_UTILS_CONFIGURE_ARGS)
else
	env MAKEFLAGS= "$(CMAKE)" $(_CMAKE_UTILS_CONFIGURE_ARGS)
endif

reconfigure:
	"$(CMAKE)" -E rm -f "$(BUILD_DIR)/CMakeCache.txt"
	$(MAKE) configure

ifeq ($(OS),Windows_NT)
build:
ifeq ($(wildcard $(BUILD_DIR)/CMakeCache.txt),)
	$(MAKE) configure
endif
	"$(CMAKE)" --build "$(BUILD_DIR)" --config "$(CMAKE_BUILD_TYPE)" $(CMAKE_UTILS_PARALLEL_ARGS)
else
build:
	@set -eu; \
	need_configure=0; \
	if [ ! -f "$(BUILD_DIR)/CMakeCache.txt" ]; then \
		need_configure=1; \
	else \
		cached_type=$$(sed -n 's/^CMAKE_BUILD_TYPE:STRING=//p' "$(BUILD_DIR)/CMakeCache.txt" | head -n 1); \
		if [ -n "$$cached_type" ] && [ "$$cached_type" != "$(CMAKE_BUILD_TYPE)" ]; then \
			printf "Re-running CMake: CMAKE_BUILD_TYPE '%s' does not match cached value '%s'.\n" "$(CMAKE_BUILD_TYPE)" "$$cached_type"; \
			need_configure=1; \
		fi; \
	fi; \
	if [ "$$need_configure" = "1" ]; then \
		$(MAKE) configure; \
	fi
	env MAKEFLAGS= "$(CMAKE)" --build "$(BUILD_DIR)" $(CMAKE_UTILS_PARALLEL_ARGS)
endif

ifeq ($(CMAKE_UTILS_ENABLE_TEST_TARGET),1)
.PHONY: test
test: build
ifeq ($(OS),Windows_NT)
	ctest --test-dir "$(BUILD_DIR)" -C "$(CMAKE_BUILD_TYPE)" --output-on-failure $(CMAKE_UTILS_PARALLEL_ARGS)
else
	ctest --test-dir "$(BUILD_DIR)" --output-on-failure $(CMAKE_UTILS_PARALLEL_ARGS)
endif
endif

ifeq ($(UNAME_S),Windows_NT)
install:
ifeq ($(strip $(PREFIX)),)
	$(error PREFIX is required on Windows (for example: make install PREFIX=C:/path/to/install))
endif
ifneq ($(strip $(DESTDIR)),)
	$(error DESTDIR staging is not supported on Windows; set PREFIX directly instead)
endif
	$(MAKE) build
	"$(CMAKE)" --install "$(BUILD_DIR)" --config "$(CMAKE_BUILD_TYPE)" --prefix "$(PREFIX)"
	@$(PYTHON) "$(CMAKE_UTILS_MAKE_DIR)install-manifest.py" record --build-dir "$(BUILD_DIR)" --build-root "$(_CMAKE_UTILS_BUILD_ROOT)" --explicit-build-dir "$(_CMAKE_UTILS_EXPLICIT_BUILD_DIR)" --prefix "$(PREFIX)" --manifest "$(BUILD_DIR)/install_manifest.txt"
	@$(PYTHON) "$(CMAKE_UTILS_MAKE_DIR)print-install-summary.py" --prefix "$(PREFIX)" --manifest "$(BUILD_DIR)/install_manifest.txt"
else
install:
	@set -eu; \
	if [ -z "$(strip $(PREFIX))" ]; then \
		printf 'Error: PREFIX is required.\n' >&2; \
		exit 1; \
	fi; \
	build_dir="$(BUILD_DIR)"; \
	elevated=0; \
	if [ -n "$${SUDO_USER:-}" ] || [ -n "$${DOAS_USER:-}" ]; then \
		elevated=1; \
	elif [ "$$(id -u 2>/dev/null || echo 1)" = "0" ] && [ -f "$$build_dir/cmake_install.cmake" ]; then \
		elevated=1; \
	fi; \
	if [ "$$elevated" = "1" ] && [ ! -f "$$build_dir/cmake_install.cmake" ] && [ "$(CMAKE_UTILS_BUILD_DIR_LAYOUT)" = "by-type" ] && [ "$(_CMAKE_UTILS_EXPLICIT_BUILD_DIR)" = "0" ] && [ "$(_CMAKE_UTILS_EXPLICIT_MODE)" = "0" ]; then \
		for candidate in "$(_CMAKE_UTILS_BUILD_ROOT)/Release" "$(_CMAKE_UTILS_BUILD_ROOT)/Debug" "$(_CMAKE_UTILS_BUILD_ROOT)/RelWithDebInfo" "$(_CMAKE_UTILS_BUILD_ROOT)/MinSizeRel"; do \
			if [ -f "$$candidate/cmake_install.cmake" ]; then \
				build_dir="$$candidate"; \
				break; \
			fi; \
		done; \
	fi; \
	cmake_bin="$(CMAKE)"; \
	if [ "$(origin CMAKE)" != "command line" ] && [ -f "$$build_dir/CMakeCache.txt" ]; then \
		cached_cmake=$$(sed -n 's/^CMAKE_COMMAND:INTERNAL=//p' "$$build_dir/CMakeCache.txt" | head -n 1); \
		if [ -n "$$cached_cmake" ] && [ -x "$$cached_cmake" ]; then \
			cmake_bin="$$cached_cmake"; \
		fi; \
	fi; \
	if [ "$$elevated" = "1" ]; then \
		if [ ! -f "$$build_dir/cmake_install.cmake" ]; then \
			printf 'Error: %s is not built. Run "make" first, then run "sudo make install".\n' "$$build_dir" >&2; \
			exit 1; \
		fi; \
	else \
		$(MAKE) build; \
	fi; \
	if [ -n "$(DESTDIR)" ]; then \
		MAKEFLAGS= DESTDIR="$(DESTDIR)" "$$cmake_bin" --install "$$build_dir" --prefix "$(PREFIX)"; \
	else \
		MAKEFLAGS= "$$cmake_bin" --install "$$build_dir" --prefix "$(PREFIX)"; \
	fi; \
	if [ -f "$$build_dir/install_manifest.txt" ]; then \
		if [ "$$(id -u 2>/dev/null || echo 1)" = "0" ] && [ -n "$${SUDO_UID:-}" ] && [ -n "$${SUDO_GID:-}" ]; then \
			chown "$$SUDO_UID:$$SUDO_GID" "$$build_dir/install_manifest.txt"; \
		fi; \
		if [ "$(_CMAKE_UTILS_EXPLICIT_BUILD_DIR)" = "0" ] && [ -d "$(_CMAKE_UTILS_BUILD_ROOT)" ]; then \
			manifest_store="$(_CMAKE_UTILS_BUILD_ROOT)/.cmake-utils-install-manifests"; \
		else \
			manifest_store="$$build_dir/.cmake-utils-install-manifests"; \
		fi; \
		{ \
			printf '%s\n' '=== CMAKE_UTILS_INSTALL_MANIFEST ==='; \
			printf 'BUILD_DIR=%s\n' "$$build_dir"; \
			printf 'PREFIX=%s\n' "$(PREFIX)"; \
			printf 'DESTDIR=%s\n' "$(DESTDIR)"; \
			printf '%s\n' '--- BEGIN_MANIFEST ---'; \
			while IFS= read -r path || [ -n "$$path" ]; do \
				if [ -n "$$path" ]; then \
					printf 'PATH=%s\n' "$$path"; \
				fi; \
			done < "$$build_dir/install_manifest.txt"; \
			printf '%s\n' '--- END_MANIFEST ---'; \
		} >> "$$manifest_store"; \
		if [ "$$(id -u 2>/dev/null || echo 1)" = "0" ] && [ -n "$${SUDO_UID:-}" ] && [ -n "$${SUDO_GID:-}" ]; then \
			chown "$$SUDO_UID:$$SUDO_GID" "$$manifest_store"; \
		fi; \
	fi; \
	printf '\nInstall prefix: %s\n' "$(PREFIX)"; \
	if [ -n "$(DESTDIR)" ]; then \
		printf 'Staging DESTDIR: %s\n' "$(DESTDIR)"; \
	fi; \
	if [ -f "$$build_dir/install_manifest.txt" ]; then \
		printf 'Primary targets:\n'; \
		found_targets=0; \
		destdir_clean='$(DESTDIR)'; \
		destdir_clean=$${destdir_clean%/}; \
		while IFS= read -r path || [ -n "$$path" ]; do \
			case "$$path" in \
				*/bin/*|*.dll|*.so|*.so.*|*.a|*.dylib|*.lib|*.exe|*.app/Contents/MacOS/*) \
					case "$$path" in \
						*/cmake/*|*/pkgconfig/*) continue ;; \
					esac; \
					if [ -n "$$destdir_clean" ]; then \
						case "$$path" in \
							/*) display_path="$$destdir_clean$$path" ;; \
							*) display_path="$$destdir_clean/$$path" ;; \
						esac; \
					else \
						display_path="$$path"; \
					fi; \
					printf '  %s\n' "$$display_path"; \
					found_targets=1; \
					;; \
			esac; \
		done < "$$build_dir/install_manifest.txt"; \
		if [ "$$found_targets" = "0" ]; then \
			printf '  (none recorded in %s/install_manifest.txt)\n' "$$build_dir"; \
		fi; \
	fi
endif

uninstall:
ifeq ($(strip $(PREFIX)),)
	$(error PREFIX is required (for example: make uninstall PREFIX=C:/path/to/install))
endif
ifeq ($(UNAME_S),Windows_NT)
ifneq ($(strip $(DESTDIR)),)
	$(error DESTDIR staging is not supported on Windows; uninstall directly from PREFIX)
endif
endif
	$(PYTHON) "$(CMAKE_UTILS_MAKE_DIR)install-manifest.py" uninstall --uninstall-script "$(CMAKE_UTILS_UNINSTALL_SCRIPT)" --build-dir "$(BUILD_DIR)" --build-root "$(_CMAKE_UTILS_BUILD_ROOT)" --prefix "$(PREFIX)" $(if $(strip $(DESTDIR)),--destdir "$(DESTDIR)") --explicit-mode "$(_CMAKE_UTILS_EXPLICIT_UNINSTALL_MODE)"

ifeq ($(CMAKE_UTILS_ENABLE_CLEAN_TARGET),1)
.PHONY: clean
clean:
	"$(CMAKE)" -E rm -rf "$(BUILD_DIR)"
endif

distclean:
	"$(CMAKE)" -E rm -rf "$(BUILD_DIR)"

rebuild:
	$(MAKE) distclean
	$(MAKE) build
