# ALAC 解码器 native 库构建脚本（ndk-build）。
#
# 解码器本体来自 Apple 官方 macosforge/alac 参考实现（Apache-2.0）。
# 产物 libalacJNI.so 需提交到 src/main/jniLibs/<abi>/，与现有 libflacJNI.so 同款流程。
#
# 用法（在 third_party/just_audio/android/src/main/jni 下）：
#   $env:ANDROID_NDK_HOME = "D:\Android\Sdk\ndk\28.2.13676358"
#   & "$env:ANDROID_NDK_HOME\ndk-build.cmd" NDK_PROJECT_PATH=. APP_BUILD_SCRIPT=./Android.mk APP_ABI="arm64-v8a armeabi-v7a"

LOCAL_PATH := $(call my-dir)

include $(CLEAR_VARS)
LOCAL_MODULE    := alacJNI
LOCAL_SRC_FILES := \
    alac/alac_jni.cpp \
    alac/ALACDecoder.cpp \
    alac/ALACBitUtilities.c \
    alac/EndianPortable.c \
    alac/ag_dec.c \
    alac/dp_dec.c \
    alac/matrix_dec.c
LOCAL_C_INCLUDES := $(LOCAL_PATH)/alac
LOCAL_CPPFLAGS   := -std=c++17 -fexceptions -frtti -O2 -Wall
LOCAL_CFLAGS     := -O2 -Wall
LOCAL_LDLIBS     := -llog
LOCAL_CPP_EXTENSION := .cpp
include $(BUILD_SHARED_LIBRARY)
