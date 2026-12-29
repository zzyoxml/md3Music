# ALAC native 库构建参数（与 Android.mk 配套）。
#
# APP_ABI 默认只打 arm64-v8a；要同时出 armeabi-v7a 时在命令行覆盖：
#   ndk-build ... APP_ABI="arm64-v8a armeabi-v7a"
# minSdk 与 app/build.gradle.kts 的 minSdkVersion 保持一致（21）。
APP_PLATFORM := android-21
APP_ABI      := arm64-v8a
APP_STL      := c++_static
APP_CPPFLAGS := -std=c++17 -fexceptions -frtti
