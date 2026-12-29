package com.ryanheise.just_audio;

import android.util.Log;
import androidx.annotation.Nullable;
import androidx.media3.common.C;
import androidx.media3.common.Format;
import androidx.media3.exoplayer.audio.AudioSink;
import androidx.media3.exoplayer.audio.ForwardingAudioSink;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.FloatBuffer;

/**
 * 音量均衡（响度归一）增益装饰器（MD3Music fork）。
 *
 * <p>在 AudioSink 出口对 PCM 逐样本乘以一个「逐轨固定线性增益」。增益可 &gt;1（放大，
 * ExoPlayer 的 AudioTrack 只能衰减），用于把安静歌放大到参考响度；也可 &lt;1 压低响亮歌。
 * 正常输出与 USB 独占输出两条路径统一生效（本装饰器包在 UsbAudioSinkController.wrap 之外，
 * 其 handleBuffer 先缩放，再把已增益的 PCM 交给下层）。
 *
 * <p><b>为什么不再用 AndroidLoudnessEnhancer</b>：平台效果是「受控抬升 + 动态压缩」，
 * 参数与是否可用都随 ROM 变，无法表达精确的线性增益；而 AudioTrack / MediaPlayer.Volume
 * 的取值区间是 [0,1]，天然做不到 &gt;1。所以正负增益都收敛到这里的 PCM 缩放上。
 *
 * <p>工程要点（每条都对应一次真机翻车）：
 * <ul>
 *   <li><b>不就地改写入参 buffer</b>：ExoPlayer 在 handleBuffer 返回 false 时会用同一 buffer
 *       重试，就地缩放后「乘 1/gain 撤销」在发生过软限幅/钳位时不是精确逆运算，重试会放大
 *       变形。这里改为把缩放结果写进内部 scratch，入参 buffer 只读不写。</li>
 *   <li><b>增益切换做斜坡</b>：目标增益写 volatile，渲染线程按采样逐点插值到目标，
 *       避免切歌/异步响度晚到时出现阶跃爆音。</li>
 *   <li><b>软限幅兜底</b>：超过约 -1 dBFS 的部分走 tanh 软膝，保证输出恒 ≤ 满幅；
 *       触发次数会累计并打日志，供真机核对是否削波。</li>
 *   <li><b>NaN/Inf 防护</b>：坏样本直接归零，不让它污染下游 AudioTrack。</li>
 *   <li><b>整数编码按满幅归一化再量化</b>：避免 int 乘法溢出与「直接强转导致环绕失真」。</li>
 * </ul>
 *
 * <p>增益语义（与 Windows 侧 dsp_engine 的逐轨增益完全同一套）：
 * dB → 线性 = 10^(dB/20)，钳位 [-40, +9.54] dB，&gt;1 放大、&lt;1 衰减，
 * 末端统一软限幅在 -1 dBFS 阈值。
 */
public final class NormalizationGainAudioSink extends ForwardingAudioSink {

    private static final String TAG = "NormGainSink";

    /** 增益钳位，与 EchoMusic shared/loudness.ts 的 MIN/MAX_NORMALIZATION_GAIN_DB 一致。 */
    private static final double MIN_GAIN_DB = -40.0;
    private static final double MAX_GAIN_DB = 20.0 * Math.log10(3.0); // ≈ +9.54 dB（线性 3×）

    /** 软限幅起始电平：-1.0 dBFS（0.891），比 Dart 侧 peakCeilingDb=-0.5 再留 0.5dB 余量。 */
    private static final double SOFT_LIMIT_THRESHOLD = 0.8912509381337456;

    /** 已创建实例（每 AudioSink 一个）。供旧通道（全局广播）兼容使用。 */
    private static final java.util.List<NormalizationGainAudioSink> INSTANCES =
            new java.util.concurrent.CopyOnWriteArrayList<>();

    /** 目标线性增益（channel 线程写、渲染线程读）。 */
    private volatile float targetGain = 1.0f;

    /** 本次切换的斜坡时长（毫秒）。0 = 立即生效（起播前设定目标增益时用）。 */
    private volatile int rampMs = 0;

    /**
     * 下一首的增益（在曲目边界启用）。普通 setNormalizationGainDb 只改当前轨；
     * 无缝衔接时 ExoPlayer 会在原生渲染线程直接换轨，等 Dart 收到状态再写增益已经太晚。
     */
    private volatile float nextTargetGain = Float.NaN;

    /** 曲目边界要求下一段 PCM 从目标增益起算，且不能复用上一轨的 scratch。 */
    private volatile boolean snapToTargetOnNextBuffer = false;

    /** 当前解码输出编码（passthrough 时不会是 PCM，缩放会跳过）。 */
    private volatile int pcmEncoding = C.ENCODING_INVALID;

    /** 解码输出采样率（算斜坡样本数用）。 */
    private volatile int sampleRate = 44100;

    // —— 以下字段只在渲染线程访问 ——
    /** 已生效的线性增益（逐步逼近 targetGain）。 */
    private float currentGain = 1.0f;
    /** 本次斜坡还剩多少采样要走。 */
    private int rampRemainingSamples = 0;
    /** 内部处理缓冲：缩放结果写这里，入参 buffer 保持只读。 */
    private ByteBuffer scratch;
    /** 软限幅累计触发的样本数（诊断用）。 */
    private long limitedSamples;
    /** 已打过的软限幅日志条数，避免刷屏。 */
    private long limitedLogCount;
    /** 上一段处理过的 pts 与字节数：同一个 buffer 的重试直接复用结果，不重算斜坡。 */
    private long lastPtsUs = Long.MIN_VALUE;
    private int lastBytes = -1;

    private NormalizationGainAudioSink(AudioSink delegate) {
        super(delegate);
        INSTANCES.add(this);
    }

    /** 包装 AudioSink。不启用（gain=1）时行为与不包装完全一致。 */
    public static NormalizationGainAudioSink wrap(AudioSink delegate) {
        return new NormalizationGainAudioSink(delegate);
    }

    /**
     * 兼容旧的全量广播入口（AudioPlaybackService 的 volume_normalization 通道）。
     *
     * <p>新代码走 {@code AudioPlayer} 的逐播放器入口 {@code setNormalizationGain}：
     * 交叉淡化时主/辅两路是两首不同的歌，全局广播无法分别下发增益。
     */
    @Deprecated
    public static void setGlobalGainDb(double gainDb) {
        for (NormalizationGainAudioSink sink : INSTANCES) {
            sink.setNormalizationGainDb(gainDb, 0);
        }
    }

    /**
     * 设置归一增益（单位 dB），调用任意线程安全。
     *
     * @param gainDb 目标增益，钳位 [-40, +9.54] dB
     * @param rampMs 斜坡时长；0 表示立即生效（用于「新曲起播前」的设定）
     */
    public void setNormalizationGainDb(double gainDb, int rampMs) {
        double clamped = Math.min(MAX_GAIN_DB, Math.max(MIN_GAIN_DB, gainDb));
        float linear = (float) Math.pow(10.0, clamped / 20.0);
        this.rampMs = Math.max(0, rampMs);
        snapToTargetOnNextBuffer = false;
        // 先写斜坡时长再写目标：渲染线程读到新 target 时必然已读到配套的 ramp。
        this.targetGain = linear;
        Log.i(TAG, "setNormalizationGainDb=" + clamped + "dB linear=" + linear
                + " rampMs=" + rampMs);
    }

    /**
     * 为紧随当前轨的下一首预约增益。只更新预约值，不改变正在播放的这一首；
     * 下一次 {@link #onTrackBoundary()} 会消费它。重新预约会覆盖旧值。
     */
    public void setNextNormalizationGainDb(double gainDb) {
        double clamped = Math.min(MAX_GAIN_DB, Math.max(MIN_GAIN_DB, gainDb));
        float linear = (float) Math.pow(10.0, clamped / 20.0);
        nextTargetGain = linear;
        Log.i(TAG, "setNextNormalizationGainDb=" + clamped + "dB linear=" + linear);
    }

    /** 不再衔接已预约的下一首时清除它；不影响已经越过边界并生效的增益。 */
    public void clearNextNormalizationGainDb() {
        if (!Float.isNaN(nextTargetGain)) {
            nextTargetGain = Float.NaN;
            Log.i(TAG, "clearNextNormalizationGainDb");
        }
    }

    /**
     * DirectPcmSink 在 ExoPlayer 的曲目边界调用（早于下一首首个 buffer 进入处理链）。
     * 在此原子地切到预约增益，让下一首第一个可听样本已经归一化。
     */
    public void onTrackBoundary() {
        // 新轨可能从相同 pts / 相同 buffer 长度重新开始；旧缓存绝不能跨过曲目边界复用。
        lastPtsUs = Long.MIN_VALUE;
        lastBytes = -1;
        float next = nextTargetGain;
        if (!Float.isNaN(next)) {
            nextTargetGain = Float.NaN;
            rampMs = 0;
            targetGain = next;
            snapToTargetOnNextBuffer = true;
            Log.i(TAG, "onTrackBoundary: next linear=" + next);
        }
    }

    /** 当前目标线性增益（诊断/测试用）。 */
    public float getTargetGainLinear() {
        return targetGain;
    }

    /** 软限幅累计触发样本数（诊断用）。 */
    public long getLimitedSampleCount() {
        return limitedSamples;
    }

    /**
     * 从全局实例表移除已释放的 sink，避免每次重建 ExoPlayer 后旧 sink 被静态表强引用。
     */
    @Override
    public void release() {
        INSTANCES.remove(this);
        super.release();
    }

    @Override
    public void configure(
            Format inputFormat, int specifiedBufferSize, @Nullable int[] outputChannels)
            throws ConfigurationException {
        super.configure(inputFormat, specifiedBufferSize, outputChannels);
        // 记录解码输出编码/采样率用于 handleBuffer 精确缩放。
        pcmEncoding =
                isPcmEncoding(inputFormat.pcmEncoding) ? inputFormat.pcmEncoding : C.ENCODING_INVALID;
        if (inputFormat.sampleRate > 0) sampleRate = inputFormat.sampleRate;
        // 换源/重配后重新对齐当前增益：新曲不应继承上一首的斜坡中间值。
        currentGain = targetGain;
        rampRemainingSamples = 0;
        snapToTargetOnNextBuffer = false;
        // 新流的时间戳会重新开始，旧的 pts 不能用来判断「同 buffer 重试」。
        lastPtsUs = Long.MIN_VALUE;
        lastBytes = -1;
    }

    @Override
    public boolean handleBuffer(
            ByteBuffer buffer, long presentationTimeUs, int encodedAccessUnitCount)
            throws InitializationException, WriteException {
        if (snapToTargetOnNextBuffer) {
            currentGain = targetGain;
            rampRemainingSamples = 0;
            lastPtsUs = Long.MIN_VALUE;
            lastBytes = -1;
            snapToTargetOnNextBuffer = false;
        }
        final int encoding = pcmEncoding;
        final float target = targetGain;
        final boolean needRamp = target != currentGain;
        if (buffer == null
                || !buffer.hasRemaining()
                || encoding == C.ENCODING_INVALID
                || (!needRamp && target == 1.0f)) {
            // 旁路：不缩放也不拷贝，行为与未包装完全一致。
            return super.handleBuffer(buffer, presentationTimeUs, encodedAccessUnitCount);
        }

        final int remaining = buffer.remaining();
        // 底层 handleBuffer 返回 false 时 ExoPlayer 会用**同一个 buffer、同一个 pts**
        // 重试。此时必须直接复用上一段缩放结果：重算会把斜坡按新的起点再走一遍
        // （增益台阶被啃掉一小段），而结果本该逐字节相同。
        if (scratch != null
                && presentationTimeUs == lastPtsUs
                && remaining == lastBytes
                && scratch.limit() > 0) {
            scratch.position(0);
            return super.handleBuffer(scratch, presentationTimeUs, encodedAccessUnitCount);
        }
        if (scratch == null || scratch.capacity() < remaining) {
            scratch = ByteBuffer.allocateDirect(remaining).order(ByteOrder.LITTLE_ENDIAN);
        }
        scratch.clear();
        final boolean ok = scaleIntoScratch(buffer, scratch, encoding, target);
        if (!ok) {
            // 未知/不支持的编码：退回透传，绝不半处理。
            lastPtsUs = Long.MIN_VALUE;
            return super.handleBuffer(buffer, presentationTimeUs, encodedAccessUnitCount);
        }
        // 增益状态已由 scaleIntoScratch 按本段采样数推进（含斜坡剩余量）；
        // 入参 buffer 全程只读，重试路径见上。
        lastPtsUs = presentationTimeUs;
        lastBytes = remaining;
        return super.handleBuffer(scratch, presentationTimeUs, encodedAccessUnitCount);
    }

    private static boolean isPcmEncoding(@C.Encoding int encoding) {
        return encoding == C.ENCODING_PCM_8BIT
                || encoding == C.ENCODING_PCM_16BIT
                || encoding == C.ENCODING_PCM_24BIT
                || encoding == C.ENCODING_PCM_32BIT
                || encoding == C.ENCODING_PCM_FLOAT;
    }

    /**
     * 把 [buffer] 的剩余数据按增益缩放后写入 [out]（不修改 [buffer] 的 position/limit）。
     *
     * @return false 表示编码不受支持（调用方应退回透传）
     */
    private boolean scaleIntoScratch(
            ByteBuffer buffer, ByteBuffer out, int encoding, float target) {
        final ByteBuffer src = buffer.duplicate().order(ByteOrder.LITTLE_ENDIAN);
        final int bytes = src.remaining();
        // 每帧字节数（用于把 ramp 的毫秒折算成样本数；通道数未知时按单通道处理也不出错，
        // 因为斜坡是按采样点插值的，通道间差异仅一个插值步长）。
        final int bytesPerSample = bytesPerSample(encoding);
        if (bytesPerSample <= 0) return false;
        final int samples = bytes / bytesPerSample;
        if (samples <= 0) return false;

        float from = currentGain;
        // 斜坡总长：上一段没用完的剩余优先；否则按本次请求的 rampMs 折算。
        // rampMs=0 表示「立即生效」（新曲起播前设定目标增益时用，避免起播头几十毫秒偏轻）。
        int total = rampRemainingSamples > 0
                ? rampRemainingSamples
                : (rampMs > 0 ? Math.max(1, rampMs * sampleRate / 1000) : 0);
        final float step = total > 0 ? (target - from) / total : 0f;
        // 起点：有斜坡从当前值出发；rampMs=0（起播前设定）直接就是目标值。
        float g = total > 0 ? from : target;

        out.clear();
        switch (encoding) {
            case C.ENCODING_PCM_FLOAT: {
                FloatBuffer in = src.asFloatBuffer();
                FloatBuffer dst = out.asFloatBuffer();
                for (int i = 0; i < samples && in.hasRemaining(); i++) {
                    double v = in.get();
                    if (!isFinite(v)) {
                        dst.put(0f);
                    } else {
                        dst.put((float) softLimit(v * (double) g));
                    }
                    g += step;
                }
                out.position(samples * 4);
                break;
            }
            case C.ENCODING_PCM_8BIT: {
                // 无符号 8bit：128 = 静音，[-128, 127] 映射到 [-1, 1)
                for (int i = 0; i < samples && src.hasRemaining(); i++) {
                    int raw = (src.get() & 0xFF) - 128;
                    out.put(quantize8(raw / 128.0, g));
                    g += step;
                }
                break;
            }
            case C.ENCODING_PCM_16BIT: {
                for (int i = 0; i < samples && src.remaining() >= 2; i++) {
                    int raw = src.getShort();
                    out.putShort(quantize16(raw / 32768.0, g));
                    g += step;
                }
                break;
            }
            case C.ENCODING_PCM_24BIT: {
                for (int i = 0; i < samples && src.remaining() >= 3; i++) {
                    int raw = readInt24(src);
                    writeInt24(out, quantize24(raw / 8388608.0, g));
                    g += step;
                }
                break;
            }
            case C.ENCODING_PCM_32BIT: {
                for (int i = 0; i < samples && src.remaining() >= 4; i++) {
                    int raw = src.getInt();
                    out.putInt(quantize32(raw / 2147483648.0, g));
                    g += step;
                }
                break;
            }
            default:
                return false;
        }
        out.flip();
        // 推进斜坡状态：走完就精确落到目标值，没走完记下剩余采样数。
        if (total > 0) {
            final int left = total - samples;
            if (left <= 0) {
                currentGain = target;
                rampRemainingSamples = 0;
            } else {
                currentGain = g;
                rampRemainingSamples = left;
            }
        } else {
            currentGain = target;
            rampRemainingSamples = 0;
        }
        return true;
    }

    private static int bytesPerSample(int encoding) {
        switch (encoding) {
            case C.ENCODING_PCM_8BIT:
                return 1;
            case C.ENCODING_PCM_16BIT:
                return 2;
            case C.ENCODING_PCM_24BIT:
                return 3;
            case C.ENCODING_PCM_32BIT:
            case C.ENCODING_PCM_FLOAT:
                return 4;
            default:
                return 0;
        }
    }

    /**
     * 软限幅：|x| ≤ 阈值时线性通过，超出部分用 tanh 压进 [阈值, 1.0)。
     *
     * <p>作用是对「peak 数据不全 + 正增益」兜底。触发次数由 [noteLimit] 统计，
     * 真机验证时用 `adb logcat -s NormGainSink` 就能看出有没有削波。
     */
    private double softLimit(double x) {
        final double a = Math.abs(x);
        if (a <= SOFT_LIMIT_THRESHOLD) return x;
        noteLimit();
        final double range = 1.0 - SOFT_LIMIT_THRESHOLD;
        final double y = SOFT_LIMIT_THRESHOLD + range * Math.tanh((a - SOFT_LIMIT_THRESHOLD) / range);
        return x < 0 ? -y : y;
    }

    private void noteLimit() {
        limitedSamples++;
        // 首个 + 每 48000 个记一次，既能看到从哪首歌开始削，也不刷屏。
        if (limitedLogCount == 0 || limitedSamples - limitedLogCount >= 48000) {
            limitedLogCount = limitedSamples;
            Log.w(TAG, "软限幅触发累计=" + limitedSamples + " 样本"
                    + " gain=" + currentGain + " 编码=" + pcmEncoding);
        }
    }

    private static boolean isFinite(double v) {
        return !Double.isNaN(v) && !Double.isInfinite(v);
    }

    private byte quantize8(double v, float gain) {
        double s = isFinite(v) ? v * (double) gain : 0.0;
        if (!isFinite(s)) s = 0.0;
        // 与其它位深一致走软限幅，再量化进 [-128,127]（无符号 8bit：128 = 静音）。
        int q = (int) Math.round(softLimit(s) * 127.0);
        if (q < -128) q = -128;
        if (q > 127) q = 127;
        return (byte) (q + 128);
    }

    private short quantize16(double v, float gain) {
        double s = isFinite(v) ? v * (double) gain : 0.0;
        if (!isFinite(s)) s = 0.0;
        double limited = softLimit(s);
        int q = (int) Math.round(limited * 32768.0);
        if (q < Short.MIN_VALUE) q = Short.MIN_VALUE;
        if (q > Short.MAX_VALUE) q = Short.MAX_VALUE;
        return (short) q;
    }

    private int quantize24(double v, float gain) {
        double s = isFinite(v) ? v * (double) gain : 0.0;
        if (!isFinite(s)) s = 0.0;
        double limited = softLimit(s);
        int q = (int) Math.round(limited * 8388608.0);
        if (q < -8388608) q = -8388608;
        if (q > 8388607) q = 8388607;
        return q;
    }

    private int quantize32(double v, float gain) {
        double s = isFinite(v) ? v * (double) gain : 0.0;
        if (!isFinite(s)) s = 0.0;
        double limited = softLimit(s);
        double q = Math.round(limited * 2147483648.0);
        if (q < Integer.MIN_VALUE) return Integer.MIN_VALUE;
        if (q > Integer.MAX_VALUE) return Integer.MAX_VALUE;
        return (int) q;
    }

    private static int readInt24(ByteBuffer b) {
        int x = (b.get() & 0xFF) | ((b.get() & 0xFF) << 8) | ((b.get() & 0xFF) << 16);
        return (x & 0x800000) != 0 ? (x | 0xFF000000) : x; // 符号扩展
    }

    private static void writeInt24(ByteBuffer b, int v) {
        b.put((byte) (v & 0xFF));
        b.put((byte) ((v >> 8) & 0xFF));
        b.put((byte) ((v >> 16) & 0xFF));
    }
}
