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

# Hello A2A standalone macOS app (audio-to-audio).
# Models and resources are loaded from ~/Documents/Magenta/magenta-rt-v3/
# at runtime — see examples/common/cpp/magenta_paths.h.

set(APP_ICON "${CMAKE_CURRENT_SOURCE_DIR}/branding/T3RM1NAT0R.icns")
set_source_files_properties(${APP_ICON} PROPERTIES MACOSX_PACKAGE_LOCATION "Resources")

add_executable(hello_a2a MACOSX_BUNDLE
    HelloA2a.mm
    HelloA2aController.mm
    HelloA2aAudioIO.mm
    HelloA2aCalibration.mm
    HelloA2aExport.mm
    HelloA2aProcessor.mm
    HelloA2aLiveStyle.cc
    calibration/sweep_generator.cc
    calibration/matched_filter.cc
    calibration/calibration_engine.cc
    ${CMAKE_CURRENT_SOURCE_DIR}/../common/cpp/magenta_paths.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/../common/objc/MagentaBaseWebView.mm
    ${CMAKE_CURRENT_SOURCE_DIR}/../common/objc/MagentaDevServerProbe.mm
    ${CMAKE_CURRENT_SOURCE_DIR}/../common/objc/MagentaWebHostController.mm
    ${CMAKE_CURRENT_SOURCE_DIR}/../common/objc/MagentaAudioFile.mm
    ${CMAKE_CURRENT_SOURCE_DIR}/../common/objc/MagentaModelDownloader.mm
    ${CMAKE_CURRENT_SOURCE_DIR}/../common/objc/MagentaUpdateChecker.mm
    ${CMAKE_CURRENT_SOURCE_DIR}/../common/objc/MagentaModelManager.mm
    ${CMAKE_CURRENT_SOURCE_DIR}/../common/objc/MagentaOnboarding.mm
    ${CMAKE_CURRENT_SOURCE_DIR}/../common/objc/MagentaSettings.mm
    ${APP_ICON}
)

target_include_directories(hello_a2a PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}
    ${CMAKE_CURRENT_SOURCE_DIR}/calibration
    ${CMAKE_CURRENT_SOURCE_DIR}/../common/cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/../common/objc
)
target_compile_options(hello_a2a PRIVATE -fobjc-arc)
# The processor is researcher-owned and still uses manual retain/release.
set_source_files_properties(HelloA2aProcessor.mm PROPERTIES COMPILE_OPTIONS "-fno-objc-arc")

target_link_libraries(hello_a2a PRIVATE
    magentart::core
    absl::flags
    absl::flags_parse
    "-framework Accelerate"
    "-framework AppKit"
    "-framework AudioToolbox"
    "-framework AVFoundation"
    "-framework CoreAudio"
    "-framework CoreMIDI"
    "-framework WebKit"
    "-framework UniformTypeIdentifiers"
)

set_target_properties(hello_a2a PROPERTIES
    MACOSX_BUNDLE TRUE
    MACOSX_BUNDLE_INFO_PLIST "${CMAKE_CURRENT_SOURCE_DIR}/HelloA2aInfo.plist.in"
    OUTPUT_NAME "T3RM1NAT0R"
    MACOSX_BUNDLE_EXECUTABLE_NAME "T3RM1NAT0R"
    MACOSX_BUNDLE_BUNDLE_NAME "T3RM1NAT0R"
    MACOSX_BUNDLE_ICON_FILE "T3RM1NAT0R.icns"
    MACOSX_BUNDLE_GUI_IDENTIFIER "studio.herndondryhurst.mrt3warp"
    XCODE_ATTRIBUTE_PRODUCT_BUNDLE_IDENTIFIER "studio.herndondryhurst.mrt3warp"
)

add_executable(a2a_calibration_test
    calibration/calibration_test.cc
    calibration/sweep_generator.cc
    calibration/matched_filter.cc
)
target_include_directories(a2a_calibration_test PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/calibration)
target_link_libraries(a2a_calibration_test PRIVATE "-framework Accelerate")

# Headless live style pipeline check; needs the MusicCoCa assets:
#   a2a_live_style_test <resources_dir> <audio.wav> [prompt tokens...]
add_executable(a2a_live_style_test
    live_style_test.cc
    HelloA2aLiveStyle.cc
)
target_link_libraries(a2a_live_style_test PRIVATE magentart::core)

# ─── Hello A2A React UI Build Target ─────────────────────────────────────────
add_custom_target(build_hello_a2a_ui ALL
    COMMAND npm run build
    WORKING_DIRECTORY ${CMAKE_CURRENT_SOURCE_DIR}/ui
    COMMENT "Building T3RM1NAT0R UI..."
)
add_dependencies(build_hello_a2a_ui npm_install_root)
add_dependencies(hello_a2a build_hello_a2a_ui)

add_custom_target(deploy_warp
    DEPENDS hello_a2a
    COMMAND /bin/bash "${CMAKE_CURRENT_SOURCE_DIR}/package-warp.sh"
        "$<TARGET_BUNDLE_DIR:hello_a2a>" "${MLX_LIBRARY_DIRS}"
    VERBATIM
)

add_executable(warp_probe WarpProbe.mm HelloA2aProcessor.mm HelloA2aLiveStyle.cc
    calibration/sweep_generator.cc calibration/matched_filter.cc calibration/calibration_engine.cc
    ../common/cpp/magenta_paths.cpp ../common/objc/MagentaAudioFile.mm)
target_include_directories(warp_probe PRIVATE calibration ../common/cpp ../common/objc)
target_link_libraries(warp_probe PRIVATE magentart::core "-framework AppKit" "-framework AudioToolbox" "-framework AVFoundation")
set_target_properties(hello_a2a PROPERTIES BUILD_WITH_INSTALL_RPATH YES INSTALL_RPATH "@executable_path/../Frameworks")
