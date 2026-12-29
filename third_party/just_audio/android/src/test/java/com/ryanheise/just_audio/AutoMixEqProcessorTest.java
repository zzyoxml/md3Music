package com.ryanheise.just_audio;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertTrue;

import androidx.media3.common.C;
import androidx.media3.common.audio.AudioProcessor;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import org.junit.Before;
import org.junit.Test;

/**
 * AutoMix 三频段过渡 EQ 的纯 JVM 护栏：
 * - 平坦时逐字节透传（不能破坏既有 bit-perfect 路径）；
 * - 低频目标增益生效、远处频段基本不受影响；
 * - 目标归零 + flush 后恢复逐字节透传。
 */
public class AutoMixEqProcessorTest {

  private static final int SR = 48000;
  private static final int CH = 2;

  private AutoMixEqProcessor processor;

  @Before
  public void setUp() throws Exception {
    processor = new AutoMixEqProcessor();
    processor.configure(
        new AudioProcessor.AudioFormat(SR, CH, C.ENCODING_PCM_16BIT));
    // BaseAudioProcessor 的 inputAudioFormat 字段在 flush() 才就位（播放链路
    // 同样是 configure 后立刻 flush），之后 queueInput 才能读到采样率/声道数。
    processor.flush();
  }

  private static ByteBuffer sineBuffer(double freqHz, int frames, short amp) {
    ByteBuffer b =
        ByteBuffer.allocate(frames * CH * 2).order(ByteOrder.LITTLE_ENDIAN);
    for (int i = 0; i < frames; i++) {
      final double s = Math.sin(2 * Math.PI * freqHz * i / SR);
      final short v = (short) Math.round(amp * s);
      for (int ch = 0; ch < CH; ch++) {
        b.putShort(v);
      }
    }
    b.flip();
    return b;
  }

  private static ByteBuffer pcmBuffer(short[] samples) {
    ByteBuffer b =
        ByteBuffer.allocate(samples.length * 2).order(ByteOrder.LITTLE_ENDIAN);
    for (short s : samples) {
      b.putShort(s);
    }
    b.flip();
    return b;
  }

  /** 跑一次 queueInput，把输出读成 short[]（单声道值取左声道）。 */
  private short[] process(ByteBuffer in) {
    processor.queueInput(in);
    final ByteBuffer out = processor.getOutput();
    final ByteBuffer dup = out.duplicate().order(ByteOrder.LITTLE_ENDIAN);
    final short[] got = new short[dup.remaining() / 2];
    for (int i = 0; i < got.length; i++) {
      got[i] = dup.getShort();
    }
    return got;
  }

  private static double rmsDb(short[] interleaved, int channels, int fromFrame, int toFrame) {
    double sum = 0;
    int n = 0;
    for (int f = fromFrame; f < toFrame; f++) {
      for (int ch = 0; ch < channels; ch++) {
        final double v = interleaved[f * channels + ch] / 32768.0;
        sum += v * v;
        n++;
      }
    }
    final double rms = Math.sqrt(sum / Math.max(1, n));
    return 20.0 * Math.log10(Math.max(rms, 1e-9));
  }

  @Test
  public void flatTargetIsBitExactPassthrough() {
    processor.setTarget(0f, 0f, 0f);
    final short[] input = new short[2048];
    for (int i = 0; i < input.length; i++) {
      input[i] = (short) ((i * 37) % 20000 - 10000);
    }
    final short[] out = process(pcmBuffer(input));
    assertEquals(input.length, out.length);
    for (int i = 0; i < input.length; i++) {
      assertEquals("sample " + i + " 必须逐字节透传", input[i], out[i]);
    }
    assertFalse("平坦时不应进入处理态", processor.isActive());
  }

  @Test
  public void lowBandTargetAttenuatesBassButNotTreble() throws Exception {
    final int frames = 16384;
    processor.setTarget(-12f, 0f, 0f);
    final short[] bassIn = process(sineBuffer(120, frames, (short) 16384));
    assertTrue("非平坦目标应进入处理态", processor.isActive());
    final double bassInDb = rmsDb(bassIn, CH, frames - 4096, frames);
    assertTrue(
        "120Hz 应被 -12dB 抬/衰减（实测 " + bassInDb + "dBFS）",
        bassInDb < -18.0 && bassInDb > -27.0);

    // 换一个实例测高频（避免上一段低通/峰值滤波器的状态影响）
    final AutoMixEqProcessor treble = new AutoMixEqProcessor();
    treble.configure(new AudioProcessor.AudioFormat(SR, CH, C.ENCODING_PCM_16BIT));
    treble.flush();
    treble.setTarget(-12f, 0f, 0f);
    final ByteBuffer in = sineBuffer(6000, frames, (short) 16384);
    treble.queueInput(in);
    final ByteBuffer out = treble.getOutput();
    final ByteBuffer dup = out.duplicate().order(ByteOrder.LITTLE_ENDIAN);
    final short[] hi = new short[dup.remaining() / 2];
    for (int i = 0; i < hi.length; i++) {
      hi[i] = dup.getShort();
    }
    final double hiDb = rmsDb(hi, CH, frames - 4096, frames);
    // 6kHz 半幅正弦 ≈ -9dBFS，低频 -12dB 对 6kHz 影响应 < 1dB
    assertTrue(
        "6kHz 不应被低频段明显改变（实测 " + hiDb + "dBFS）",
        Math.abs(hiDb - (-9.03)) < 1.0);
  }

  @Test
  public void returningToFlatRestoresBitExactPassthrough() {
    processor.setTarget(-12f, 0f, 0f);
    final int frames = 8192;
    process(sineBuffer(120, frames, (short) 16384));
    assertTrue(processor.isActive());

    // 过渡结束：Dart 侧下发归零；flush 后应完全回到平坦直通
    processor.setTarget(0f, 0f, 0f);
    processor.flush();

    final short[] input = new short[1024];
    for (int i = 0; i < input.length; i++) {
      input[i] = (short) ((i * 53) % 16000 - 8000);
    }
    final short[] out = process(pcmBuffer(input));
    for (int i = 0; i < input.length; i++) {
      assertEquals("sample " + i + " 归零后必须逐字节透传", input[i], out[i]);
    }
    assertFalse("归零后应退出处理态", processor.isActive());
  }
}