package com.ryanheise.just_audio;

import androidx.media3.common.C;
import androidx.media3.common.audio.BaseAudioProcessor;
import java.nio.ByteBuffer;

/**
 * AutoMix 三频段过渡 EQ 处理器（MD3Music fork）。
 *
 * <p>挂进 DefaultAudioSink 的 AudioProcessorChain（见 AudioPlayer.buildAudioSink），
 * 输入恒为 16bit PCM（fork 恒关 float 输出）。只在交叉淡化期间非平坦：Dart 侧按
 * 过渡进度下发两路互补的三段增益（低频交接 120Hz，另有 1500Hz / 7000Hz 轻微让位，
 * 曲线对齐 AM++ AutoMixEnvelope.equalizer），结束后归零并逐字节透传。
 *
 * <p>线程约定：{@link #setTarget} 可在任意线程调用（volatile 目标，音频线程在下一个
 * buffer 头部消费并起 ~5ms 系数斜坡）；滤波器状态只在音频线程触碰。
 */
public final class AutoMixEqProcessor extends BaseAudioProcessor {

  public static final float[] FREQUENCIES = {120f, 1500f, 7000f};
  public static final float Q = 1.4f;
  /** 增益钳位：过渡曲线只用衰减（≤0），留一点正向余量但不允许大幅抬升。 */
  public static final float MIN_GAIN_DB = -18f;
  public static final float MAX_GAIN_DB = 6f;

  private static final int BAND_COUNT = 3;
  private static final int COEF_UPDATE_FRAMES = 16;
  private static final float GAIN_EPSILON = 0.001f;

  // —— 控制线程写入的目标（dB）——
  private volatile float targetLow = 0f;
  private volatile float targetMid = 0f;
  private volatile float targetHigh = 0f;

  // —— 以下状态只在音频线程访问 ——
  private final double[] b0 = new double[BAND_COUNT];
  private final double[] b1 = new double[BAND_COUNT];
  private final double[] b2 = new double[BAND_COUNT];
  private final double[] a1 = new double[BAND_COUNT];
  private final double[] a2 = new double[BAND_COUNT];
  private double[][] z1 = emptyBands();
  private double[][] z2 = emptyBands();
  private final float[] currentDb = new float[BAND_COUNT];
  private final float[] fromDb = new float[BAND_COUNT];
  private final float[] toDb = new float[BAND_COUNT];
  private int rampLength;
  private int rampIndex;
  private boolean targetInitialized;
  private boolean active;

  private static double[][] emptyBands() {
    return new double[BAND_COUNT][0];
  }

  /** 设置目标三频段增益（dB）。任意线程可调；非有限值按 0 处理。 */
  public void setTarget(float lowDb, float midDb, float highDb) {
    targetLow = clampGain(lowDb);
    targetMid = clampGain(midDb);
    targetHigh = clampGain(highDb);
  }

  /** 音频线程上当前是否处于非平坦处理态（测试/诊断用）。 */
  public boolean isActive() {
    return active;
  }

  private static float clampGain(float db) {
    if (!Float.isFinite(db)) {
      return 0f;
    }
    return Math.max(MIN_GAIN_DB, Math.min(MAX_GAIN_DB, db));
  }

  private static boolean isFlat(float[] gains) {
    for (int i = 0; i < BAND_COUNT; i++) {
      if (Math.abs(gains[i]) > GAIN_EPSILON) {
        return false;
      }
    }
    return true;
  }

  @Override
  public AudioFormat onConfigure(AudioFormat format)
      throws UnhandledAudioFormatException {
    // 注意用入参而不是基类字段：BaseAudioProcessor.configure() 只记住
    // pendingInputAudioFormat，inputAudioFormat 字段要等 flush() 才就位。
    if (format.encoding != C.ENCODING_PCM_16BIT
        || format.sampleRate <= 0
        || format.channelCount <= 0) {
      throw new UnhandledAudioFormatException(format);
    }
    final int channels = format.channelCount;
    z1 = new double[BAND_COUNT][channels];
    z2 = new double[BAND_COUNT][channels];
    return format;
  }

  /** 消费控制线程目标：首次对齐 / 目标变化则发起一次 ~5ms 斜坡。 */
  private void pullTarget() {
    final float low = targetLow;
    final float mid = targetMid;
    final float high = targetHigh;
    if (!targetInitialized) {
      targetInitialized = true;
      fromDb[0] = toDb[0] = currentDb[0] = low;
      fromDb[1] = toDb[1] = currentDb[1] = mid;
      fromDb[2] = toDb[2] = currentDb[2] = high;
      rampLength = 0;
      rampIndex = 0;
      updateCoefficients(currentDb);
      active = !isFlat(currentDb);
      return;
    }
    if (low != toDb[0] || mid != toDb[1] || high != toDb[2]) {
      System.arraycopy(currentDb, 0, fromDb, 0, BAND_COUNT);
      toDb[0] = low;
      toDb[1] = mid;
      toDb[2] = high;
      rampLength = Math.max(1, inputAudioFormat.sampleRate / 200);
      rampIndex = 0;
      // 目标变化即进入处理态：否则从平坦切到非平坦后 active 仍为 false，
      // 本 buffer 会被透传且永远不会开始斜坡（EQ 完全不生效）。
      active = true;
    }
  }

  private void syncToTarget() {
    targetInitialized = true;
    fromDb[0] = toDb[0] = currentDb[0] = clampGain(targetLow);
    fromDb[1] = toDb[1] = currentDb[1] = clampGain(targetMid);
    fromDb[2] = toDb[2] = currentDb[2] = clampGain(targetHigh);
    rampLength = 0;
    rampIndex = 0;
    updateCoefficients(currentDb);
    active = !isFlat(currentDb);
  }

  @Override
  public void queueInput(ByteBuffer inputBuffer) {
    final int position = inputBuffer.position();
    final int limit = inputBuffer.limit();
    final int size = limit - position;
    if (size == 0) {
      return;
    }
    pullTarget();
    if (!active) {
      // 关闭：逐字节透传（保持既有播放路径 bit-perfect）
      final ByteBuffer buffer = replaceOutputBuffer(size);
      buffer.put(inputBuffer);
      buffer.flip();
      return;
    }
    final int channels = inputAudioFormat.channelCount;
    final int bytesPerFrame = inputAudioFormat.bytesPerFrame;
    final int frames = size / bytesPerFrame;
    final ByteBuffer out = replaceOutputBuffer(size);
    active = true;
    boolean ramp = rampIndex < rampLength;
    int lastCoefFrame = -1;
    for (int frame = 0; frame < frames; frame++) {
      if (ramp) {
        if (lastCoefFrame < 0 || frame - lastCoefFrame >= COEF_UPDATE_FRAMES) {
          lastCoefFrame = frame;
          final float mix = Math.min(1f, rampIndex / (float) rampLength);
          for (int band = 0; band < BAND_COUNT; band++) {
            currentDb[band] = fromDb[band] + (toDb[band] - fromDb[band]) * mix;
          }
          updateCoefficients(currentDb);
        }
        rampIndex++;
        if (rampIndex >= rampLength) {
          System.arraycopy(toDb, 0, currentDb, 0, BAND_COUNT);
          updateCoefficients(currentDb);
          ramp = false;
          rampLength = 0;
          rampIndex = 0;
        }
      }
      final int base = position + frame * bytesPerFrame;
      for (int ch = 0; ch < channels; ch++) {
        double x = inputBuffer.getShort(base + ch * 2);
        for (int band = 0; band < BAND_COUNT; band++) {
          final double y = b0[band] * x + z1[band][ch];
          z1[band][ch] = b1[band] * x - a1[band] * y + z2[band][ch];
          z2[band][ch] = b2[band] * x - a2[band] * y;
          x = y;
        }
        if (!Double.isFinite(x)) {
          x = 0.0;
          clearStates();
        }
        int v = (int) Math.round(x);
        if (v > 32767) {
          v = 32767;
        } else if (v < -32768) {
          v = -32768;
        }
        out.putShort((short) v);
      }
    }
    inputBuffer.position(limit);
    out.flip();
    if (rampIndex == 0 && isFlat(currentDb) && isFlat(toDb)) {
      active = false;
    }
  }

  @Override
  protected void onFlush() {
    clearStates();
    syncToTarget();
  }

  @Override
  protected void onReset() {
    clearStates();
    syncToTarget();
  }

  private void clearStates() {
    for (int band = 0; band < BAND_COUNT; band++) {
      java.util.Arrays.fill(z1[band], 0.0);
      java.util.Arrays.fill(z2[band], 0.0);
    }
  }

  /** RBJ peaking 系数（与 ViperBiquad.peaking 同一口径），按当前 dB 增益重算。 */
  private void updateCoefficients(float[] gainsDb) {
    if (inputAudioFormat == null || inputAudioFormat.sampleRate <= 0) {
      return;
    }
    final double rate = inputAudioFormat.sampleRate;
    for (int band = 0; band < BAND_COUNT; band++) {
      final double gainDb = gainsDb[band];
      if (Math.abs(gainDb) < 1e-4) {
        b0[band] = 1.0;
        b1[band] = 0.0;
        b2[band] = 0.0;
        a1[band] = 0.0;
        a2[band] = 0.0;
        continue;
      }
      final double a = Math.pow(10.0, gainDb / 40.0);
      final double w0 = 2.0 * Math.PI * Math.min(FREQUENCIES[band] / rate, 0.49);
      final double cosW0 = Math.cos(w0);
      final double sinW0 = Math.sin(w0);
      final double alpha = sinW0 / (2.0 * Q);
      final double b0n = 1.0 + alpha * a;
      final double b1n = -2.0 * cosW0;
      final double b2n = 1.0 - alpha * a;
      final double a0n = 1.0 + alpha / a;
      final double a1n = -2.0 * cosW0;
      final double a2n = 1.0 - alpha / a;
      b0[band] = b0n / a0n;
      b1[band] = b1n / a0n;
      b2[band] = b2n / a0n;
      a1[band] = a1n / a0n;
      a2[band] = a2n / a0n;
    }
  }
}