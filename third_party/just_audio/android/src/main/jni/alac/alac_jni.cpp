/*
 * JNI bridge for Apple's reference ALAC decoder.
 *
 * 解码器本体为 Apple 官方实现（codec/ 目录，Apache-2.0，见 APPLE_LICENSE.txt），
 * 本文件只做 JNI 封送：把 Java 侧的 magic cookie / 压缩帧字节 / 输出缓冲
 * 转成 ALACDecoder 需要的 BitBuffer 与裸缓冲，并返回解码出的样本数。
 *
 * 设计约束（与仓内 LibflacAudioRenderer 同思路）：
 * - 解码器实例由 Java 侧持有句柄（long），生命周期跟随 Renderer；
 * - 每次 Decode 复用同一个实例，避免每帧 new/delete；
 * - 出错一律返回负值，不抛异常（Java 侧统一翻成 DecoderException）。
 */

#include <jni.h>
#include <stdint.h>
#include <string.h>
#include <stdlib.h>
#include <new>
#include <vector>

#include "ALACDecoder.h"
#include "ALACBitUtilities.h"

namespace {

// Java 侧通过 long 持有的本地上下文。
// 只包一个 ALACDecoder；缓冲区由解码器内部按 magic cookie 分配。
struct AlacContext {
    ALACDecoder decoder;
    // 记录 magic cookie 解出的配置，供 Java 侧查询（采样率/声道/位深/frameLength）。
    ALACSpecificConfig config;
    bool initialized;
};

AlacContext* from_handle(jlong handle) {
    return reinterpret_cast<AlacContext*>(handle);
}

}  // namespace

extern "C" {

/**
 * 创建解码器并应用 magic cookie。
 *
 * magicCookie 为 MP4 中 'alac' box 内的 24 字节 ALACSpecificConfig（大端）。
 * 成功返回非 0 句柄；失败返回 0。
 */
JNIEXPORT jlong JNICALL
Java_androidx_media3_decoder_alac_AlacDecoderJni_nativeInit(
    JNIEnv* env, jobject /*thiz*/, jbyteArray magicCookie) {
    if (magicCookie == nullptr) {
        return 0;
    }
    const jsize len = env->GetArrayLength(magicCookie);
    if (len <= 0) {
        return 0;
    }
    // cookie 需要可写（解码器内部按大端读取），拷一份到本地堆。
    uint8_t* cookie = static_cast<uint8_t*>(malloc(static_cast<size_t>(len)));
    if (cookie == nullptr) {
        return 0;
    }
    env->GetByteArrayRegion(magicCookie, 0, len, reinterpret_cast<jbyte*>(cookie));

    // 用 new 而非 new(std::nothrow)：NDK 的 c++_static 下 std::nothrow 会引入
    // std::logic_error 等本地 STL 符号，混合 C/C++ 源时链接得上限不稳定。
    // 这里用普通 new + 显式 try/catch(…) 兜住分配失败（-fexceptions 已开）。
    AlacContext* ctx = nullptr;
    try {
        ctx = new AlacContext();
    } catch (...) {
        ctx = nullptr;
    }
    if (ctx == nullptr) {
        free(cookie);
        return 0;
    }
    ctx->initialized = false;

    const int32_t status =
        ctx->decoder.Init(cookie, static_cast<uint32_t>(len));
    free(cookie);

    if (status != 0) {
        delete ctx;
        return 0;
    }
    ctx->config = ctx->decoder.mConfig;
    ctx->initialized = true;
    return reinterpret_cast<jlong>(ctx);
}

/** 释放解码器。幂等：句柄为 0 时直接返回。 */
JNIEXPORT void JNICALL
Java_androidx_media3_decoder_alac_AlacDecoderJni_nativeRelease(
    JNIEnv* /*env*/, jobject /*thiz*/, jlong handle) {
    AlacContext* ctx = from_handle(handle);
    if (ctx == nullptr) {
        return;
    }
    delete ctx;
}

/**
 * 解码一帧 ALAC 数据。
 *
 * input 为一个 ALAC packet（MP4 样本表里的一帧，含 3 字节帧头）。
 * output 由调用方按 frameLength * numChannels * 4 字节（int32 交错）准备。
 *
 * 返回解码出的样本数（每声道）；负值为失败：
 *   -1 参数非法  -2 解码器未初始化  -3 解码失败
 */
JNIEXPORT jint JNICALL
Java_androidx_media3_decoder_alac_AlacDecoderJni_nativeDecodeShorts(
    JNIEnv* env,
    jobject /*thiz*/,
    jlong handle,
    jbyteArray input,
    jint inputOffset,
    jint inputLength,
    jshortArray output,
    jint numSamples,
    jint numChannels) {
    AlacContext* ctx = from_handle(handle);
    if (ctx == nullptr || !ctx->initialized) {
        return -2;
    }
    if (input == nullptr || output == nullptr ||
        inputOffset < 0 || inputLength <= 0 ||
        numSamples <= 0 || numChannels <= 0) {
        return -1;
    }

    const jsize inLen = env->GetArrayLength(input);
    if (inputOffset + inputLength > inLen) {
        return -1;
    }
    const jsize outLen = env->GetArrayLength(output);
    if (outLen < numSamples * numChannels) {
        return -1;
    }
    // 硬防护：解码器内部的 mPredictor / mMixBuffer 是按 magic cookie 的 frameLength
    // 分配的，而 Decode() 会用调用方传入的 numSamples 去写它们。若 cookie 错位导致
    // frameLength=0 或与实际帧不符，越界写会直接 SIGSEGV（见 issue #249 的
    // dyn_decomp+264 段错误）。这里以解码器自身配置为准做一次前置校验：
    // 请求样本数不得超过 frameLength，声道数必须等于配置声道数。
    if (ctx->config.frameLength == 0 ||
        static_cast<uint32_t>(numSamples) > ctx->config.frameLength ||
        static_cast<uint32_t>(numChannels) != ctx->config.numChannels) {
        return -1;
    }

    // 输入拷到本地缓冲：BitBuffer 需要可写的 cur 指针。
    uint8_t* inBuf = static_cast<uint8_t*>(malloc(static_cast<size_t>(inputLength)));
    if (inBuf == nullptr) {
        return -1;
    }
    env->GetByteArrayRegion(input, inputOffset, inputLength,
                            reinterpret_cast<jbyte*>(inBuf));

    // ALACDecoder 的输出布局**取决于 mConfig.bitDepth**（见 ALACDecoder.cpp 的
    // `switch (mConfig.bitDepth)`）：
    //   16 → int16 交错；20/24 → **每样本 3 字节 packed BE**（不是 int32！）；32 → int32。
    //
    // 早先这里一律按 int32 读，24bit 文件于是整体错位 —— 真机听感是持续沙沙噪声
    // （issue #249）。**不能**把 mConfig.bitDepth 改成 16 来「降位输出」：
    // Apple 解码器的定点缩放是按原始位深做的，改完会解出全零并返回 -50。
    //
    // 正解：按真实位深解码，再自己转成 Java 侧声明的 16bit PCM。
    const size_t outSamples =
        static_cast<size_t>(numSamples) * static_cast<size_t>(numChannels);
    const uint32_t bitDepth = ctx->decoder.mConfig.bitDepth;
    // 输出缓冲按「每样本最多 4 字节」预留，覆盖 16/20/24/32 全部布局。
    uint8_t* rawBuf = static_cast<uint8_t*>(calloc(outSamples, sizeof(int32_t)));
    if (rawBuf == nullptr) {
        free(inBuf);
        return -1;
    }

    BitBuffer bits;
    memset(&bits, 0, sizeof(bits));
    bits.cur = inBuf;
    bits.end = inBuf + inputLength;
    bits.bitIndex = 0;
    bits.byteSize = static_cast<uint32_t>(inputLength);

    uint32_t decoded = 0;
    const int32_t status = ctx->decoder.Decode(
        &bits, rawBuf, static_cast<uint32_t>(numSamples),
        static_cast<uint32_t>(numChannels), &decoded);

    free(inBuf);

    if (status != 0) {
        free(rawBuf);
        return -3;
    }

    const size_t sampleCount =
        static_cast<size_t>(decoded) * static_cast<size_t>(numChannels);
    // 用裸堆数组而不是 std::vector：ndk-build 下本地 STL 符号偶尔链接不上
    // （undefined symbol: std::logic_error::logic_error），裸数组零依赖、更稳。
    jshort* packed = static_cast<jshort*>(calloc(outSamples, sizeof(jshort)));
    if (packed == nullptr) {
        free(rawBuf);
        return -1;
    }
    for (size_t i = 0; i < sampleCount; ++i) {
        int32_t v;
        switch (bitDepth) {
            case 16: {
                v = reinterpret_cast<const int16_t*>(rawBuf)[i];
                break;
            }
            case 20:
            case 24: {
                // 每样本 3 字节，**字节序由 matrix_dec.c 的 HBYTE/MBYTE/LBYTE 决定**：
                //   #if TARGET_RT_BIG_ENDIAN  → H=0,M=1,L=2（大端）
                //   #else                     → H=2,M=1,L=0（小端）
                // Apple 原版只在 Mac 大端机上定义 TARGET_RT_BIG_ENDIAN，Android 恒走
                // #else，因此实际是**小端**：p[2] 才是高字节。
                // 早先按大端读（p[0]<<16）会把最低字节当最高字节，输出只剩低 8 位有效
                // —— 真机听感就是持续沙沙噪声（issue #249）。
                const uint8_t* p = rawBuf + i * 3;
                v = (static_cast<int32_t>(p[2]) << 16) |
                    (static_cast<int32_t>(p[1]) << 8) |
                    static_cast<int32_t>(p[0]);
                if ((v & 0x800000) != 0) {
                    v |= ~0xFFFFFF;  // 符号扩展到 32 位
                }
                // 20/24bit → 16bit：右移 (bitDepth-16) 位。
                v >>= static_cast<int>(bitDepth - 16);
                break;
            }
            case 32: {
                v = reinterpret_cast<const int32_t*>(rawBuf)[i] >> 16;
                break;
            }
            default: {
                // 未知位深：按 24bit 小端 packed 尽力解析后降到 16bit。
                const uint8_t* p = rawBuf + i * 3;
                v = ((static_cast<int32_t>(p[2]) << 16) |
                     (static_cast<int32_t>(p[1]) << 8) |
                     static_cast<int32_t>(p[0])) >> 8;
                if ((v & 0x8000) != 0) {
                    v = static_cast<int16_t>(v);
                }
                break;
            }
        }
        packed[i] = static_cast<jshort>(v);
    }
    free(rawBuf);

    env->SetShortArrayRegion(output, 0, static_cast<jsize>(sampleCount), packed);

    free(packed);
    return static_cast<jint>(decoded);
}

/** 读取 magic cookie 里解出的采样率。 */
JNIEXPORT jint JNICALL
Java_androidx_media3_decoder_alac_AlacDecoderJni_nativeSampleRate(
    JNIEnv* /*env*/, jobject /*thiz*/, jlong handle) {
    AlacContext* ctx = from_handle(handle);
    return ctx == nullptr ? 0 : static_cast<jint>(ctx->config.sampleRate);
}

/** 读取 magic cookie 里解出的声道数。 */
JNIEXPORT jint JNICALL
Java_androidx_media3_decoder_alac_AlacDecoderJni_nativeChannelCount(
    JNIEnv* /*env*/, jobject /*thiz*/, jlong handle) {
    AlacContext* ctx = from_handle(handle);
    return ctx == nullptr ? 0 : static_cast<jint>(ctx->config.numChannels);
}

/** 读取 magic cookie 里解出的位深。 */
JNIEXPORT jint JNICALL
Java_androidx_media3_decoder_alac_AlacDecoderJni_nativeBitDepth(
    JNIEnv* /*env*/, jobject /*thiz*/, jlong handle) {
    AlacContext* ctx = from_handle(handle);
    return ctx == nullptr ? 0 : static_cast<jint>(ctx->config.bitDepth);
}

/** 读取每帧样本数（ALAC 通常 4096）。 */
JNIEXPORT jint JNICALL
Java_androidx_media3_decoder_alac_AlacDecoderJni_nativeFrameLength(
    JNIEnv* /*env*/, jobject /*thiz*/, jlong handle) {
    AlacContext* ctx = from_handle(handle);
    return ctx == nullptr ? 0 : static_cast<jint>(ctx->config.frameLength);
}

}  // extern "C"
