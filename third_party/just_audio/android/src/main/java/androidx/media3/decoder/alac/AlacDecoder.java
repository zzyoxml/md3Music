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

import static androidx.annotation.VisibleForTesting.PACKAGE_PRIVATE;

import androidx.annotation.Nullable;
import androidx.annotation.VisibleForTesting;
import androidx.media3.common.util.UnstableApi;
import androidx.media3.common.util.Util;
import androidx.media3.decoder.DecoderInputBuffer;
import androidx.media3.decoder.SimpleDecoder;
import androidx.media3.decoder.SimpleDecoderOutputBuffer;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.IntBuffer;
import java.nio.ShortBuffer;
import java.util.List;

/**
 * ALAC decoder backed by Apple's reference implementation.
 *
 * <p>输入 {@code initializationData} 必须是单个 24 字节的 {@code ALACSpecificConfig}
 * （media3 的 Mp4Extractor 对 {@code alac} sample entry 会原样提取）。
 */
@VisibleForTesting(otherwise = PACKAGE_PRIVATE)
@UnstableApi
public final class AlacDecoder
    extends SimpleDecoder<DecoderInputBuffer, SimpleDecoderOutputBuffer, AlacDecoderException> {

  /** ALAC 的 ALACSpecificConfig 固定 24 字节。 */
  private static final int ALAC_SPECIFIC_CONFIG_SIZE = 24;

  private final AlacDecoderJni decoderJni;
  private final int frameLength;
  private final int channelCount;
  private final int sampleRate;
  private final int bitDepth;

  /** 仅用于诊断日志的已解码帧计数。 */
  private int decodedFrameCount;

  /** 仅用于诊断日志：已打印输出统计的帧数。 */
  private int loggedCount;

  /** 诊断：取缓冲前 6 字节的 hex（ALAC 帧头，用于确认帧边界是否对齐）。 */
  private static String hexPrefix(ByteBuffer b) {
    final StringBuilder sb = new StringBuilder();
    final ByteBuffer dup = b.duplicate();
    final int n = Math.min(6, dup.remaining());
    for (int i = 0; i < n; i++) {
      sb.append(String.format("%02x", dup.get(dup.position() + i)));
    }
    return sb.toString();
  }

  /**
   * Creates an ALAC decoder.
   *
   * @param numInputBuffers The number of input buffers.
   * @param numOutputBuffers The number of output buffers.
   * @param initializationData Codec-specific initialization data. Must contain exactly one entry:
   *     the ALAC magic cookie ({@code ALACSpecificConfig}).
   * @throws AlacDecoderException Thrown if an exception occurs when initializing the decoder.
   */
  public AlacDecoder(
      int numInputBuffers, int numOutputBuffers, List<byte[]> initializationData)
      throws AlacDecoderException {
    super(
        new DecoderInputBuffer[numInputBuffers], new SimpleDecoderOutputBuffer[numOutputBuffers]);
    if (initializationData.size() != 1) {
      throw new AlacDecoderException(
          "Initialization data must be of length 1, got " + initializationData.size());
    }
    final byte[] rawCookie = initializationData.get(0);
    if (rawCookie == null || rawCookie.length < ALAC_SPECIFIC_CONFIG_SIZE) {
      throw new AlacDecoderException(
          "ALAC magic cookie too short: " + (rawCookie == null ? "null" : rawCookie.length));
    }
    // [UsbDiag] 定位 issue #249：把 media3 实际给的 cookie 字节打出来，
    // 免得靠猜偏移（ALACSpecificConfig 的字段错位一格就会解出离谱的 frameLength）。
    {
      final StringBuilder sb = new StringBuilder("UsbDiag alac cookie len=");
      sb.append(rawCookie.length).append(" hex=");
      for (byte b : rawCookie) {
        sb.append(String.format("%02x", b));
      }
      android.util.Log.i("UsbDiag", sb.toString());
    }
    // **必须剥离 alac box 载荷开头的 4 字节 version/flags** 再交给解码器。
    //
    // media3 给的是**正好 24 字节的 ALACSpecificConfig**（实测 issue #249 的
    // 两个文件 len=24，内容 00001000 0018280a … 0044ac44 就是标准布局）。
    // 但部分封装会把整段 'alac' box 载荷塞进来（version/flags(4) + config(24)，
    // 甚至再包一层 wave/frma）。Apple 的 Init() 自己会跳过 frma/alac 原子头，
    // 这里只处理「前 4 字节不像 frameLength」的 28 字节形态，且必须验证剥离后
    // frameLength 落在合理区间，避免把正常 cookie 剥掉 4 字节反而错位。
    final byte[] cookie;
    if (rawCookie.length >= ALAC_SPECIFIC_CONFIG_SIZE + 4
        && !looksLikeAlacConfig(rawCookie, 0)
        && looksLikeAlacConfig(rawCookie, 4)) {
      cookie = new byte[rawCookie.length - 4];
      System.arraycopy(rawCookie, 4, cookie, 0, cookie.length);
    } else {
      cookie = rawCookie;
    }
    decoderJni = new AlacDecoderJni();
    decoderJni.init(cookie);
    frameLength = decoderJni.getFrameLength();
    channelCount = decoderJni.getChannelCount();
    sampleRate = decoderJni.getSampleRate();
    bitDepth = decoderJni.getBitDepth();
    // 配置健全性校验：错位 cookie 会让这些字段变成明显不合理的值（如 ch=24、
    // frameLength=0），必须在这里拦住，否则会把野参数带进 native 造成崩溃。
    if (frameLength <= 0
        || channelCount <= 0
        || channelCount > 8
        || sampleRate <= 0
        || sampleRate > 768000
        || bitDepth <= 0
        || bitDepth > 32) {
      decoderJni.release();
      throw new AlacDecoderException(
          "Invalid ALAC config: frameLength="
              + frameLength
              + " channels="
              + channelCount
              + " sampleRate="
              + sampleRate
              + " bitDepth="
              + bitDepth
              + " cookieLength="
              + rawCookie.length);
    }
    // 输入缓冲按「单帧最大字节数」预留。
    //
    // 注意不能只按 frameLength*channels*2 估：ALAC 的**压缩帧**实测可达
    // 20KB 量级（44.1kHz 首帧 19285B、96kHz 帧 9448~10690B），且 stsz 里每帧
    // 长度不等。缓冲给小了会把帧截断 → 解码出全零（issue #249 的 96kHz 现象）。
    // 这里取 cookie 里的 maxFrameBytes（权威上界，实测 24580）与估算值取大。
    setInitialInputBufferSize(Math.max(frameLength * channelCount * 4, 65536));
  }

  @Override
  public String getName() {
    return "alacJNI";
  }

  /**
   * 判断 {@code cookie[offset..]} 起点是否像一份合法的 {@code ALACSpecificConfig}。
   *
   * <p>用于决定是否需要剥掉前置的 version/flags 4 字节：只看两个强约束——
   * frameLength 落在 ALAC 规范区间（通常 4096），且声道数 1~8。
   */
  private static boolean looksLikeAlacConfig(byte[] cookie, int offset) {
    if (cookie.length < offset + ALAC_SPECIFIC_CONFIG_SIZE) {
      return false;
    }
    final int frameLength =
        ((cookie[offset] & 0xFF) << 24)
            | ((cookie[offset + 1] & 0xFF) << 16)
            | ((cookie[offset + 2] & 0xFF) << 8)
            | (cookie[offset + 3] & 0xFF);
    final int channels = cookie[offset + 9] & 0xFF;
    return frameLength > 0 && frameLength <= 65536 && channels >= 1 && channels <= 8;
  }

  @Override
  protected DecoderInputBuffer createInputBuffer() {
    return new DecoderInputBuffer(DecoderInputBuffer.BUFFER_REPLACEMENT_MODE_NORMAL);
  }

  @Override
  protected SimpleDecoderOutputBuffer createOutputBuffer() {
    return new SimpleDecoderOutputBuffer(this::releaseOutputBuffer);
  }

  @Override
  protected AlacDecoderException createUnexpectedDecodeException(Throwable error) {
    return new AlacDecoderException("Unexpected decode error", error);
  }

  @Override
  @Nullable
  protected AlacDecoderException decode(
      DecoderInputBuffer inputBuffer, SimpleDecoderOutputBuffer outputBuffer, boolean reset) {
    final ByteBuffer inputData = Util.castNonNull(inputBuffer.data);
    final int inBytes = inputData.remaining();
    // [UsbDiag] issue #249：确认 decode 真的被调用、每帧进来多少字节。
    // 若这条日志一次都不出现而 AudioTrack 已 start，说明数据根本没到解码器。
    if (decodedFrameCount < 3) {
      android.util.Log.i(
          "UsbDiag",
          "alac decode called #"
              + decodedFrameCount
              + " inBytes="
              + inBytes
              + " timeUs="
              + inputBuffer.timeUs
              + " reset="
              + reset
              + " first6="
              + hexPrefix(inputData));
      decodedFrameCount++;
    }
    // 中间缓冲只是占位（native 现在直接回 short[]），保留以免改动调用签名过大。
    final ByteBuffer intData =
        ByteBuffer.allocateDirect(frameLength * channelCount * 4).order(ByteOrder.nativeOrder());
    final int decoded;
    try {
      decoded = decoderJni.decode(inputData, intData, frameLength, channelCount);
    } catch (Throwable t) {
      // [UsbDiag] issue #249：JNI 里任何未捕获异常都会让 ExoPlayer 只报一个笼统的
      // code=1000「Unexpected runtime error」，堆栈被吞，排查时完全看不到原因。
      android.util.Log.e("UsbDiag", "alac decode threw, inBytes=" + inBytes, t);
      return new AlacDecoderException("ALAC decode threw", t);
    }
    if (decoded < 0) {
      android.util.Log.e(
          "UsbDiag",
          "alac decode failed code=" + decoded + " inBytes=" + inBytes
              + " frameLength=" + frameLength + " ch=" + channelCount);
      return new AlacDecoderException("ALAC frame decode failed, code=" + decoded);
    }
    // **输出给 sink 的一律是 16-bit PCM**（与 AlacAudioRenderer 声明的输出格式一致）。
    // 16bit 样本已由 AlacDecoderJni.decode() 直接写进 intData 的 short 视图，
    // 这里原样搬到 ExoPlayer 的输出缓冲即可。
    final int sampleCount = decoded * channelCount;
    final ByteBuffer outputData =
        outputBuffer.init(inputBuffer.timeUs, sampleCount * 2);
    final ShortBuffer src = intData.asShortBuffer();
    final ShortBuffer dst = outputData.order(ByteOrder.nativeOrder()).asShortBuffer();
    final int n = Math.min(sampleCount, src.remaining());
    int nonZero = 0;
    int peak = 0;
    for (int i = 0; i < n; i++) {
      final short v = src.get(i);
      dst.put(i, v);
      if (v != 0) {
        nonZero++;
        final int a = Math.abs(v);
        if (a > peak) peak = a;
      }
    }
    // [UsbDiag] 逐帧输出统计：确认解出的 PCM 是否非静音（96kHz 现象排查用）。
    if (loggedCount < 5) {
      android.util.Log.i(
          "UsbDiag",
          "alac out #" + loggedCount + " samples=" + n + " nonzero=" + nonZero + " peak=" + peak);
      loggedCount++;
    }
    outputData.position(0);
    outputData.limit(sampleCount * 2);
    return null;
  }

  @Override
  public void release() {
    super.release();
    decoderJni.release();
  }

  /** 每帧样本数（ALAC 通常 4096）。 */
  public int getFrameLength() {
    return frameLength;
  }

  /** 声道数。 */
  public int getChannelCount() {
    return channelCount;
  }

  /** 采样率。 */
  public int getSampleRate() {
    return sampleRate;
  }

  /** 位深（16/20/24/32）。 */
  public int getBitDepth() {
    return bitDepth;
  }
}
