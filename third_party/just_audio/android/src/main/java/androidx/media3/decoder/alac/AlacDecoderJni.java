/*
 * Copyright (C) 2025 The MD3Music Project
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *      http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */
package androidx.media3.decoder.alac;

import androidx.annotation.Nullable;
import androidx.media3.common.util.UnstableApi;
import java.nio.ByteBuffer;
import java.nio.ShortBuffer;

/**
 * JNI wrapper for the Apple reference ALAC decoder.
 *
 * <p>对应 native 实现 {@code src/main/jni/alac/alac_jni.cpp}。每个实例持有独立的解码器上下文，
 * 生命周期由调用方管理：{@link #init} → 多次 {@link #decode} → {@link #release}。
 */
@UnstableApi
/* package */ final class AlacDecoderJni {

  /** 解码器未初始化或参数非法时的错误码（与 native 侧约定一致）。 */
  public static final int ERROR_INVALID_ARGUMENT = -1;

  public static final int ERROR_NOT_INITIALIZED = -2;
  public static final int ERROR_DECODE_FAILED = -3;

  /** 原生上下文句柄；0 表示未初始化。 */
  private long nativeContext;

  /**
   * 初始化解码器并应用 ALAC magic cookie。
   *
   * @param magicCookie MP4 中 {@code alac} box 里的 24 字节 {@code ALACSpecificConfig}
   *     （大端），即 media3 提取到 {@code Format.initializationData.get(0)} 的内容。
   * @throws AlacDecoderException 初始化失败（cookie 非法或 native 库不可用）。
   */
  public void init(byte[] magicCookie) throws AlacDecoderException {
    if (!AlacLibrary.isAvailable()) {
      throw new AlacDecoderException("Failed to load ALAC decoder native library.");
    }
    nativeContext = nativeInit(magicCookie);
    if (nativeContext == 0) {
      throw new AlacDecoderException("Failed to initialize ALAC decoder.");
    }
  }

  /**
   * 解码一个 ALAC packet。
   *
   * @param input 压缩帧（MP4 样本表中的一帧）。
   * @param output 输出缓冲，容量需 ≥ {@code numSamples * numChannels} 个 int32。
   * @param numSamples 期望解出的每声道样本数（通常为 frameLength）。
   * @param numChannels 声道数。
   * @return 实际解出的每声道样本数；负值为错误码。
   */
  public int decode(
      ByteBuffer input, ByteBuffer output, int numSamples, int numChannels) {
    if (nativeContext == 0) {
      return ERROR_NOT_INITIALIZED;
    }
    if (input == null || output == null) {
      return ERROR_INVALID_ARGUMENT;
    }
    // 无论 direct 还是 heap 缓冲，统一转成 byte[] 走 JNI 数组路径：
    // ExoPlayer 的 DecoderInputBuffer 常是 direct，而 SimpleDecoderOutputBuffer
    // 用的是普通 ByteBuffer，两条路径都接住才不会漏解码。
    final int remaining = input.remaining();
    if (remaining <= 0) {
      return ERROR_INVALID_ARGUMENT;
    }
    final byte[] inArray = new byte[remaining];
    input.get(inArray);
    // 直接收 16bit 样本（native 侧已按源位深降到 16bit），一步到位，
    // 不再经过 int32 中间层 —— 那层曾经因为 packed/对齐差异把数据写丢。
    final short[] outArray = new short[numSamples * numChannels];
    final int decoded = nativeDecodeShorts(
        nativeContext, inArray, 0, inArray.length, outArray, numSamples, numChannels);
    if (decoded <= 0) {
      return decoded;
    }
    final ShortBuffer dst = output.asShortBuffer();
    dst.put(outArray, 0, decoded * numChannels);
    return decoded;
  }

  /** 解码器要求的每帧样本数（ALAC 通常 4096）。未初始化返回 0。 */
  public int getFrameLength() {
    return nativeContext == 0 ? 0 : nativeFrameLength(nativeContext);
  }

  /** 解码出的采样率。未初始化返回 0。 */
  public int getSampleRate() {
    return nativeContext == 0 ? 0 : nativeSampleRate(nativeContext);
  }

  /** 解码出的声道数。未初始化返回 0。 */
  public int getChannelCount() {
    return nativeContext == 0 ? 0 : nativeChannelCount(nativeContext);
  }

  /** 解码出的位深。未初始化返回 0。 */
  public int getBitDepth() {
    return nativeContext == 0 ? 0 : nativeBitDepth(nativeContext);
  }

  /** 释放原生上下文（幂等）。 */
  public void release() {
    if (nativeContext != 0) {
      nativeRelease(nativeContext);
      nativeContext = 0;
    }
  }

  // ── native ──────────────────────────────────────────────────────────

  private static native long nativeInit(byte[] magicCookie);

  private static native void nativeRelease(long handle);

  private static native int nativeDecodeShorts(
      long handle,
      byte[] input,
      int inputOffset,
      int inputLength,
      short[] output,
      int numSamples,
      int numChannels);

  private static native int nativeSampleRate(long handle);

  private static native int nativeChannelCount(long handle);

  private static native int nativeBitDepth(long handle);

  private static native int nativeFrameLength(long handle);
}
