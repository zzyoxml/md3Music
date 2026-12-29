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

import android.os.Handler;
import androidx.annotation.Nullable;
import androidx.media3.common.C;
import androidx.media3.common.Format;
import androidx.media3.common.MimeTypes;
import androidx.media3.common.audio.AudioProcessor;
import androidx.media3.common.util.TraceUtil;
import androidx.media3.common.util.UnstableApi;
import androidx.media3.common.util.Util;
import androidx.media3.decoder.CryptoConfig;
import androidx.media3.exoplayer.audio.AudioRendererEventListener;
import androidx.media3.exoplayer.audio.AudioSink;
import androidx.media3.exoplayer.audio.DecoderAudioRenderer;

/**
 * Decodes and renders audio using Apple's reference ALAC decoder.
 *
 * <p>为什么需要它：Android 平台与 media3 1.x 都不提供 ALAC 解码器，设备 MediaCodec 也没有
 * {@code audio/alac} 条目，导致 ALAC 格式的 m4a（Apple 无损）能解析出轨道却**静默无声**。
 * 本 Renderer 复用仓内 FLAC 扩展的同款结构（{@code LibflacAudioRenderer}），把解码交给
 * 自编的 native 库。
 */
@UnstableApi
public final class AlacAudioRenderer extends DecoderAudioRenderer<AlacDecoder> {

  private static final String TAG = "AlacAudioRenderer";
  private static final int NUM_BUFFERS = 16;

  public AlacAudioRenderer() {
    this(/* eventHandler= */ null, /* eventListener= */ null);
  }

  public AlacAudioRenderer(
      @Nullable Handler eventHandler, @Nullable AudioRendererEventListener eventListener) {
    super(eventHandler, eventListener);
  }

  public AlacAudioRenderer(
      @Nullable Handler eventHandler,
      @Nullable AudioRendererEventListener eventListener,
      AudioProcessor... audioProcessors) {
    super(eventHandler, eventListener, audioProcessors);
  }

  public AlacAudioRenderer(
      @Nullable Handler eventHandler,
      @Nullable AudioRendererEventListener eventListener,
      AudioSink audioSink) {
    super(eventHandler, eventListener, audioSink);
  }

  @Override
  public String getName() {
    return TAG;
  }

  @Override
  protected @C.FormatSupport int supportsFormatInternal(Format format) {
    if (!AlacLibrary.isAvailable()
        || !MimeTypes.AUDIO_ALAC.equalsIgnoreCase(format.sampleMimeType)) {
      return C.FORMAT_UNSUPPORTED_TYPE;
    }
    if (format.cryptoType != C.CRYPTO_TYPE_NONE) {
      return C.FORMAT_UNSUPPORTED_DRM;
    }
    // initializationData 缺失时无法建解码器，直接判不支持而不是运行时崩。
    if (format.initializationData.isEmpty()) {
      return C.FORMAT_UNSUPPORTED_SUBTYPE;
    }
    final Format outputFormat = getOutputFormat(format);
    return sinkSupportsFormat(outputFormat)
        ? C.FORMAT_HANDLED
        : C.FORMAT_UNSUPPORTED_SUBTYPE;
  }

  @Override
  protected AlacDecoder createDecoder(Format format, @Nullable CryptoConfig cryptoConfig)
      throws AlacDecoderException {
    TraceUtil.beginSection("createAlacDecoder");
    try {
      AlacDecoder decoder = new AlacDecoder(NUM_BUFFERS, NUM_BUFFERS, format.initializationData);
      android.util.Log.i(
          "UsbDiag",
          "alac decoder created: frameLength="
              + decoder.getFrameLength()
              + " ch="
              + decoder.getChannelCount()
              + " rate="
              + decoder.getSampleRate()
              + " bitDepth="
              + decoder.getBitDepth());
      return decoder;
    } catch (AlacDecoderException e) {
      android.util.Log.e("UsbDiag", "alac decoder create failed", e);
      throw e;
    } finally {
      TraceUtil.endSection();
    }
  }

  /**
   * 解码器实例的输出格式。
   *
   * <p><b>必须与 {@link #getOutputFormat(Format)}（supportsFormat 阶段）完全一致</b>：
   * 后者按 16-bit 去问 sink，sink 答应了；若这里返回 24-bit，{@code AudioSink.configure}
   * 会因编码不匹配抛 IllegalArgumentException，被 ExoPlayer 收敛成笼统的
   * `code=1000 Unexpected runtime error`（issue #249 实测就卡在这一步：
   * 解码器创建成功、cookie 解析正确，但 enable 阶段立刻失败）。
   * 与 {@code AlacDecoder.decode()} 实际写出的 16-bit PCM 也保持一致。
   */
  @Override
  protected Format getOutputFormat(AlacDecoder decoder) {
    return Util.getPcmFormat(
        C.ENCODING_PCM_16BIT, decoder.getChannelCount(), decoder.getSampleRate());
  }

  /**
   * 从 {@code Format.initializationData} 预读输出格式（建解码器前 supportsFormat 就要回答）。
   *
   * <p><b>输出一律按 16-bit PCM 声明</b>：这也是 media3 各扩展渲染器的通行做法（见
   * {@code LibflacAudioRenderer.supportsFormatInternal} 的注释——sink 只保证承接
   * 16bit，24/32bit 由 ToInt16PcmAudioProcessor 在链上转换）。若这里按 cookie 里的
   * bitDepth(24) 去问 sink，{@code AudioCapabilities} 会直接答「不支持 audio/alac」，
   * 于是 supportsFormatInternal 返回 UNSUPPORTED，轨道又落回 MediaCodec 报 4003。
   *
   * <p>cookie 布局：media3 给的是「version/flags(4) + ALACSpecificConfig(24)」，
   * 声道数在载荷 [4+9]。采样率优先用 Format 自带的（extractor 已从 cookie 解析）。
   */
  private static Format getOutputFormat(Format format) {
    final byte[] raw = format.initializationData.get(0);
    int channels = format.channelCount > 0 ? format.channelCount : 2;
    final int sampleRate = format.sampleRate > 0 ? format.sampleRate : 44100;
    if (raw != null && raw.length >= 14) {
      final int cookieChannels = raw[4 + 9] & 0xFF;
      if (cookieChannels > 0 && cookieChannels <= 8) {
        channels = cookieChannels;
      }
    }
    return Util.getPcmFormat(C.ENCODING_PCM_16BIT, channels, sampleRate);
  }
}
