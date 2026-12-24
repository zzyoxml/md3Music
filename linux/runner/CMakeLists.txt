cmake_minimum_required(VERSION 3.13)
project(runner LANGUAGES CXX)

# Define the application target. To change its name, change BINARY_NAME in the
# top-level CMakeLists.txt, not the value here, or `flutter run` will no longer
# work.
#
# Any new source files that you add to the application should be added here.
add_executable(${BINARY_NAME}
  "main.cc"
  "my_application.cc"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
)

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})

# Add preprocessor definitions for the application ID.
add_definitions(-DAPPLICATION_ID="${APPLICATION_ID}")

# Add dependency libraries. Add any application-specific dependencies here.
#
# MD3Music Linux 移植：系统 libmpv 使用的 LuaJIT 需要版本化的
# _Unwind_RaiseException@GCC_3.0（来自 libgcc_s.so.1），而 Flutter 引擎
# libflutter_linux_gtk.so 也导出了无版本号的 _Unwind_* 符号。若 Flutter
# 在动态加载顺序中先于系统 libgcc_s，LuaJIT 的异常展开会绑定到 Flutter
# 的私有实现并在 mpv Lua 脚本出错时触发 SIGSEGV。
# 显式并提前链接 libgcc_s（临时 --no-as-needed 防止它因当前二进制未直接
# 引用而被丢弃），确保可执行文件的 DT_NEEDED 中 libgcc_s 排在 Flutter 之前。
target_link_libraries(${BINARY_NAME} PRIVATE
  "-Wl,--push-state,--no-as-needed"
  gcc_s
  "-Wl,--pop-state"
)
target_link_libraries(${BINARY_NAME} PRIVATE flutter)
target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::GTK)
# MD3Music Linux 移植：托盘库通过 g_module_open 运行时动态加载。
target_link_libraries(${BINARY_NAME} PRIVATE gmodule-2.0)

target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")
