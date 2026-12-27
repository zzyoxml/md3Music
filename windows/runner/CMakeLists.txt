cmake_minimum_required(VERSION 3.14)
project(runner LANGUAGES CXX)

# Define the application target. To change its name, change BINARY_NAME in the
# top-level CMakeLists.txt, not the value here, or `flutter run` will no longer
# work.
#
# Any new source files that you add to the application should be added here.
add_executable(${BINARY_NAME} WIN32
  "flutter_window.cpp"
  "floating_lyric_window.cpp"
  "media_controls.cpp"
  "spectrum_capture.cpp"
  "audio_input_devices.cpp"
  "loudness_analyzer.cpp"
  "taskbar_controls.cpp"
  "window_placement.cpp"
  "video_hardware_decoder.cpp"
  "main.cpp"
  "utils.cpp"
  "win32_window.cpp"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
  "Runner.rc"
  "runner.exe.manifest"
)

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})

# Add preprocessor definitions for the build version.
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION=\"${FLUTTER_VERSION}\"")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MAJOR=${FLUTTER_VERSION_MAJOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MINOR=${FLUTTER_VERSION_MINOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_PATCH=${FLUTTER_VERSION_PATCH}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_BUILD=${FLUTTER_VERSION_BUILD}")

# Disable Windows macros that collide with C++ standard library functions.
target_compile_definitions(${BINARY_NAME} PRIVATE "NOMINMAX")

# Add dependency libraries and include directories. Add any application-specific
# dependencies here.
target_link_libraries(${BINARY_NAME} PRIVATE flutter flutter_wrapper_app)
# SMTC（media_controls.cpp）用 C++/WinRT 调用 RoGetActivationFactory 与
# Windows.Media 运行库，需要 windowsapp.lib。
target_link_libraries(${BINARY_NAME} PRIVATE "windowsapp.lib")
target_link_libraries(${BINARY_NAME} PRIVATE "dwmapi.lib")
# 无边框窗口：Flutter 视图子窗口的命中钩子用 SetWindowSubclass/DefSubclassProc，
# 需要 comctl32。
target_link_libraries(${BINARY_NAME} PRIVATE "comctl32.lib")
# 桌面歌词用 AlphaBlend 混合半透明背板（0% 纯透明 → 100% 纯黑）
target_link_libraries(${BINARY_NAME} PRIVATE "msimg32.lib")
# 音乐频谱（spectrum_capture.cpp）用 ActivateAudioInterfaceAsync / IAudioClient
# 做 WASAPI 环回采集，接口与激活函数都在 Mmdevapi.lib。
target_link_libraries(${BINARY_NAME} PRIVATE "mmdevapi.lib")
# 整曲響度重算（loudness_analyzer.cpp）用 Media Foundation 解碼快取檔。
target_link_libraries(${BINARY_NAME} PRIVATE "mfplat.lib" "mfreadwrite.lib" "mfuuid.lib")
# 桌面歌词悬浮窗用注册表持久化拖动后的窗口位置（RegSetValueExW）
target_link_libraries(${BINARY_NAME} PRIVATE "advapi32.lib")
target_link_libraries(${BINARY_NAME} PRIVATE "shell32.lib")
# main.cpp 给开始菜单快捷方式写 PKEY_AppUserModel_ID 属性（SMTC 应用身份）
target_link_libraries(${BINARY_NAME} PRIVATE "propsys.lib")
# 视频壁纸硬解能力探测（video_hardware_decoder.cpp）：走 D3D11
# ID3D11VideoDevice::GetVideoDecoderProfile 问 GPU 驱动要硬解 profile 清单
# （MFTEnumEx + MFT_ENUM_FLAG_HARDWARE 在本机实测对 H.264/HEVC/AV1 全部
# 返回 count=0，因为系统硬解 MFT 不带该标记，不能拿来做判据）。
target_link_libraries(${BINARY_NAME} PRIVATE "d3d11.lib" "dxgi.lib")
target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")

# Run the Flutter tool portions of the build. This must not be removed.
add_dependencies(${BINARY_NAME} flutter_assemble)
