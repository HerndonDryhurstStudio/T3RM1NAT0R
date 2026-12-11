# Modified by Herndon Dryhurst Studio for T3RM1NAT0R in 2026.
# Copyright 2026 Google LLC
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

cmake_minimum_required(VERSION 3.27)

set(CMAKE_OSX_DEPLOYMENT_TARGET "26.2" CACHE STRING "Minimum OS X deployment version" FORCE)

project(MagentaRT LANGUAGES C CXX OBJCXX)

# macOS-only today: the inference stack depends on MLX (Metal), the
# hosts use AppKit/AudioToolbox/CoreMIDI/WebKit, and we link `-framework
# Metal / Accelerate / Foundation`. Fail fast rather than let the build
# die deep inside a framework link step on other platforms.
if(NOT APPLE)
  message(FATAL_ERROR "T3RM1NAT0R requires macOS and Apple Silicon.")
endif()

if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
  set(CMAKE_BUILD_TYPE "Release" CACHE STRING "Choose the type of build." FORCE)
endif()

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_OBJCXX_STANDARD 20)
set(ABSL_INTERNAL_AT_LEAST_CXX20 ON CACHE BOOL "Force Abseil C++20 support")
set(ABSL_PROPAGATE_CXX_STD ON)

set(MAGENTART_VERSION "0.1.0")
add_definitions(-DMAGENTART_VERSION="${MAGENTART_VERSION}")

# Fetch Git SHA
execute_process(
    COMMAND git rev-parse --short HEAD
    WORKING_DIRECTORY ${CMAKE_CURRENT_SOURCE_DIR}
    OUTPUT_VARIABLE MAGENTART_GIT_SHA
    OUTPUT_STRIP_TRAILING_WHITESPACE
    ERROR_QUIET
)
if(NOT MAGENTART_GIT_SHA)
    set(MAGENTART_GIT_SHA "unknown")
endif()
add_definitions(-DMAGENTART_GIT_SHA="${MAGENTART_GIT_SHA}")

# --- Dependencies via FetchContent --------------------------------------------
include(FetchContent)

# Use the prebuilt MLX 0.32.1 distribution, including Metal kernels.
find_package(MLX CONFIG REQUIRED)
set_property(TARGET mlx PROPERTY INTERFACE_LINK_LIBRARIES "-framework Metal;-framework Foundation;-framework QuartzCore;-framework Accelerate")
# ─── TFLite and SentencePiece ─────────────────────────────────────────────────

# Fetch Abseil explicitly so both SentencePiece and TFLite can use it
FetchContent_Declare(
  absl
  GIT_REPOSITORY https://github.com/abseil/abseil-cpp.git
  GIT_TAG        d38452e1ee03523a208362186fd42248ff2609f6
  OVERRIDE_FIND_PACKAGE
)
FetchContent_MakeAvailable(absl)

set(SPM_ABSL_PROVIDER "package" CACHE STRING "Provider of absl library" FORCE)

FetchContent_Declare(
  sentencepiece
  GIT_REPOSITORY https://github.com/google/sentencepiece.git
  GIT_TAG        v0.2.0
  GIT_SHALLOW    ON
)
set(SPM_ENABLE_SHARED OFF CACHE BOOL "" FORCE)
message(STATUS "Fetching sentencepiece... (this may take a moment)")

FetchContent_GetProperties(sentencepiece)
if(NOT sentencepiece_POPULATED)
  FetchContent_Populate(sentencepiece)
  message(STATUS "Patching sentencepiece third_party/absl symlink...")
  if(NOT EXISTS "${sentencepiece_SOURCE_DIR}/third_party/absl.org")
    file(RENAME "${sentencepiece_SOURCE_DIR}/third_party/absl" "${sentencepiece_SOURCE_DIR}/third_party/absl.org")
    execute_process(COMMAND ${CMAKE_COMMAND} -E create_symlink "${absl_SOURCE_DIR}/absl" "${sentencepiece_SOURCE_DIR}/third_party/absl")
  endif()
  add_subdirectory("${sentencepiece_SOURCE_DIR}" "${sentencepiece_BINARY_DIR}")
endif()

FetchContent_Declare(
  tensorflow-lite
  URL https://codeload.github.com/tensorflow/tensorflow/tar.gz/refs/tags/v2.21.0
  URL_HASH SHA256=ef3568bb4865d6c1b2564fb5689c19b6b9a5311572cd1f2ff9198636a8520921
  SOURCE_SUBDIR tensorflow/lite
)
# Disable TFLite features that cause build errors on MacOS 14.0+ with MLX.
# XNNPACK is on: the MusicCoCa models run ~10-150x slower without it. The
# engine attaches the delegate per interpreter (see mlx_engine.cpp).
set(TFLITE_ENABLE_XNNPACK ON CACHE BOOL "Enable XNNPACK delegate" FORCE)
set(TFLITE_ENABLE_GPU OFF CACHE BOOL "Disable GPU delegate" FORCE)
set(TFLITE_BUILD_TESTS OFF CACHE BOOL "Disable tests" FORCE)

# IMPORTANT: Tell TF Lite's internal CMakeLists.txt where TensorFlow source
# already lives. Without this, TF Lite fetches a SECOND copy of TF at an older
# version (v2.19.0 hardcoded), causing FlatBuffers version mismatches.
set(FETCHCONTENT_SOURCE_DIR_TENSORFLOW "${CMAKE_BINARY_DIR}/_deps/tensorflow-lite-src" CACHE PATH
    "Point TF Lite's internal TF fetch at our already-cloned v2.21.0 source" FORCE)

message(STATUS "Fetching tensorflow-lite... (this may take a long time due to repo size)")
FetchContent_MakeAvailable(tensorflow-lite)



add_compile_definitions(MAGENTART_DEBUG_LOG=0)
add_custom_target(npm_install_root
    COMMAND npm ci --no-audit --no-fund
    WORKING_DIRECTORY "${CMAKE_SOURCE_DIR}/examples"
    COMMENT "Installing the locked UI dependencies..."
)
add_subdirectory(core)
add_subdirectory(examples/hello_a2a)
