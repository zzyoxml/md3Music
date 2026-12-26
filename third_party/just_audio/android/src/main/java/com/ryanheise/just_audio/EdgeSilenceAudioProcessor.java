package com.ryanheise.just_audio;

import androidx.media3.common.C;
import androidx.media3.common.audio.AudioProcessor;
import androidx.media3.common.audio.BaseAudioProcessor;
import java.io.ByteArrayOutputStream;
import java.nio.ByteBuffer;

/**
 * MD3Music fork: trim leading/trailing silence while keeping gapless playback.
 *
 * <p>ExoPlayer advances between gapless playlist items through
 * {@code AudioSink.handleDiscontinuity()}, not by flushing the sink. This
 * processor therefore receives an explicit track-boundary flag from the sink
 * wrapper. Leading silence is held only while it may still turn out to be a
 * very quiet start; trailing silence is ring-buffered and released if any
 * later audio arrives in the same track. Thus only the outer edges are cut.
 */
public final class EdgeSilenceAudioProcessor extends BaseAudioProcessor {
    private static final double SILENCE_THRESHOLD_DBFS = -60.0;
    private static final int BLOCKS_PER_SECOND = 100;
    private static final int MAX_LEADING_BLOCKS = 5 * BLOCKS_PER_SECOND;
    private static final int MAX_TRAILING_BLOCKS = 10 * BLOCKS_PER_SECOND;
    private static final int TRAILING_RING_SLOTS = MAX_TRAILING_BLOCKS + 1;

    /** Reports the leading/trailing silence actually skipped at a gapless boundary. */
    public interface TransitionSkipListener {
        void onSilenceSkipped(long skippedFrames, int sampleRate);
    }

    private volatile boolean enabled;
    private boolean boundaryPending;
    private TransitionSkipListener transitionSkipListener;

    private int channelCount = 2;
    private int sampleRate;
    private int bytesPerFrame = 4;
    private int blockFrames = 1;
    private int blockBytes = 4;
    private byte[] partial = new byte[4];
    private int partialBytes;
    private ByteArrayOutputStream leading = new ByteArrayOutputStream();
    private int leadingBlocks;
    private byte[] trailingRing = new byte[0];
    private int[] trailingLengths = new int[0];
    private int trailingHead;
    private int trailingCount;
    private long totalFrames;
    private boolean atStart = true;
    private boolean everAudible;
    // A track boundary arms a notification. We wait for the next track's first
    // audible block before reporting, so one message covers both dropped edges.
    private boolean transitionPending;
    private long pendingTransitionTrailingFrames;

    /** Called by the native player when Dart changes the gapless preference. */
    public void setEnabled(boolean enabled) {
        this.enabled = enabled;
    }

    /** Called by the native player; runs on the audio thread. */
    public void setTransitionSkipListener(TransitionSkipListener listener) {
        transitionSkipListener = listener;
    }

    /** A sink discontinuity means the previous gapless item ended and the next begins. */
    public void onTrackBoundary() {
        if (enabled) boundaryPending = true;
    }

    @Override
    public boolean isActive() {
        // 始终留在处理链里：设置页可以在播放中切换开关，而 Media3 只在
        // flush 时重建 active 链；若关时返回 false，之后打开要等重新 flush。
        // 关闭路径是零拷贝透传，保留在链里不改变音频字节。
        return true;
    }

    @Override
    public AudioFormat onConfigure(AudioFormat inputAudioFormat)
            throws UnhandledAudioFormatException {
        if (inputAudioFormat.encoding != C.ENCODING_PCM_16BIT
                || inputAudioFormat.sampleRate <= 0
                || inputAudioFormat.channelCount <= 0) {
            throw new UnhandledAudioFormatException(inputAudioFormat);
        }
        channelCount = inputAudioFormat.channelCount;
        sampleRate = inputAudioFormat.sampleRate;
        bytesPerFrame = channelCount * 2;
        blockFrames = Math.max(1, inputAudioFormat.sampleRate / BLOCKS_PER_SECOND);
        blockBytes = blockFrames * bytesPerFrame;
        partial = new byte[blockBytes];
        trailingRing = new byte[blockBytes * TRAILING_RING_SLOTS];
        trailingLengths = new int[TRAILING_RING_SLOTS];
        clearTransition();
        resetTrack();
        return inputAudioFormat;
    }

    @Override
    protected void onFlush() {
        boundaryPending = false;
        clearTransition();
        resetTrack();
    }

    @Override
    protected void onReset() {
        boundaryPending = false;
        clearTransition();
        resetTrack();
    }

    private void clearTransition() {
        transitionPending = false;
        pendingTransitionTrailingFrames = 0;
    }

    /** Complete a pending boundary notification once both skipped edges are known. */
    private void finishTransition(long skippedLeadingFrames) {
        if (!transitionPending) return;
        transitionPending = false;
        long totalSkippedFrames =
                pendingTransitionTrailingFrames + skippedLeadingFrames;
        pendingTransitionTrailingFrames = 0;
        TransitionSkipListener listener = transitionSkipListener;
        if (listener != null && sampleRate > 0 && totalSkippedFrames > 0) {
            listener.onSilenceSkipped(totalSkippedFrames, sampleRate);
        }
    }

    /** Arm the next boundary after finishing the previous track. */
    private void armTransition(long droppedTrailingFrames) {
        if (transitionPending) finishTransition(0);
        transitionPending = true;
        pendingTransitionTrailingFrames = droppedTrailingFrames;
    }

    private void resetTrack() {
        partialBytes = 0;
        leading.reset();
        leadingBlocks = 0;
        trailingHead = 0;
        trailingCount = 0;
        totalFrames = 0;
        atStart = true;
        everAudible = false;
    }

    @Override
    public void queueInput(ByteBuffer inputBuffer) {
        if (!enabled) {
            boundaryPending = false;
            clearTransition();
            boolean hadHeld =
                    partialBytes > 0 || leading.size() > 0 || trailingCount > 0;
            if (!hadHeld) {
                resetTrack();
                if (inputBuffer.hasRemaining()) {
                    ByteBuffer target = replaceOutputBuffer(inputBuffer.remaining());
                    target.put(inputBuffer);
                    target.flip();
                }
                return;
            }
            ByteArrayOutputStream out = new ByteArrayOutputStream(
                    inputBuffer.remaining() + partialBytes + leading.size()
                            + trailingCount * blockBytes);
            // Turning the option off mid-stream must not suppress bytes already held.
            releaseAllHeld(out);
            resetTrack();
            copy(inputBuffer, out);
            emit(out);
            return;
        }
        if (!inputBuffer.hasRemaining() && !boundaryPending) return;
        ByteArrayOutputStream out = new ByteArrayOutputStream(inputBuffer.remaining());

        if (boundaryPending) {
            boundaryPending = false;
            finishTrack(out, true);
        }

        int remaining = inputBuffer.remaining();
        while (remaining > 0) {
            int take = Math.min(blockBytes - partialBytes, remaining);
            inputBuffer.get(partial, partialBytes, take);
            partialBytes += take;
            remaining -= take;
            if (partialBytes == blockBytes) {
                processBlock(partial, blockBytes, out);
                partialBytes = 0;
            }
        }
        emit(out);
    }

    @Override
    protected void onQueueEndOfStream() {
        boundaryPending = false;
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        finishTrack(out, false);
        finishTransition(0);
        emit(out);
    }

    private void processBlock(byte[] data, int length, ByteArrayOutputStream out) {
        if (!enabled) {
            out.write(data, 0, length);
            return;
        }
        totalFrames += length / bytesPerFrame;
        boolean silent = isSilent(data, length);
        if (!silent) everAudible = true;
        if (atStart) {
            if (silent) {
                if (leadingBlocks < MAX_LEADING_BLOCKS) {
                    leading.write(data, 0, length);
                    leadingBlocks++;
                    if (leadingBlocks == MAX_LEADING_BLOCKS) {
                        // Match EchoMusic: no audible PCM in the first 5 s means
                        // this is not treated as a skippable intro, so play from
                        // the beginning. The block just written is part of this
                        // emitted prefix and must not be processed twice.
                        byte[] held = leading.toByteArray();
                        out.write(held, 0, held.length);
                        leading.reset();
                        leadingBlocks = 0;
                        atStart = false;
                        // This track keeps its silent intro, so only a dropped
                        // previous tail can be reported for this boundary.
                        finishTransition(0);
                    }
                    return;
                }
            } else {
                long skippedLeadingFrames = (long) leadingBlocks * blockFrames;
                leading.reset();
                leadingBlocks = 0;
                atStart = false;
                finishTransition(skippedLeadingFrames);
                out.write(data, 0, length);
                return;
            }
        }

        if (silent) {
            appendTrailing(data, length, out);
        } else {
            releaseTrailing(trailingCount, out);
            out.write(data, 0, length);
        }
    }

    private void appendTrailing(byte[] data, int length, ByteArrayOutputStream out) {
        int slot = (trailingHead + trailingCount) % TRAILING_RING_SLOTS;
        System.arraycopy(data, 0, trailingRing, slot * blockBytes, length);
        trailingLengths[slot] = length;
        trailingCount++;
        if (trailingCount > MAX_TRAILING_BLOCKS) {
            out.write(trailingRing, trailingHead * blockBytes, trailingLengths[trailingHead]);
            trailingHead = (trailingHead + 1) % TRAILING_RING_SLOTS;
            trailingCount--;
        }
    }

    private void releaseTrailing(int count, ByteArrayOutputStream out) {
        for (int i = 0; i < count; i++) {
            int slot = (trailingHead + i) % TRAILING_RING_SLOTS;
            out.write(trailingRing, slot * blockBytes, trailingLengths[slot]);
        }
        trailingHead = 0;
        trailingCount = 0;
    }

    /** Finish the current track, dropping only the allowed tail-silence blocks. */
    private void finishTrack(ByteArrayOutputStream out, boolean atGaplessBoundary) {
        if (enabled && partialBytes > 0) {
            byte[] tail = new byte[partialBytes];
            System.arraycopy(partial, 0, tail, 0, partialBytes);
            partialBytes = 0;
            processBlock(tail, tail.length, out);
        } else {
            partialBytes = 0;
        }
        if (!enabled) {
            releaseAllHeld(out);
            clearTransition();
            resetTrack();
            return;
        }
        if (!everAudible) {
            // 整首都没有超过门限的样本：不能裁成零长度，否则 ExoPlayer 会直接
            // 跳过它。短曲保留全部输入；到过 5s 上限的曲目保留当前尾部缓存。
            if (atStart) {
                byte[] held = leading.toByteArray();
                out.write(held, 0, held.length);
            } else {
                releaseTrailing(trailingCount, out);
            }
            resetTrack();
            if (atGaplessBoundary) {
                armTransition(0);
            } else {
                finishTransition(0);
            }
            return;
        }

        long allowedBlocks = Math.min(
                MAX_TRAILING_BLOCKS,
                (long) Math.floor(totalFrames * 0.2 / blockFrames));
        int drop = Math.min(trailingCount, (int) allowedBlocks);
        int keep = trailingCount - drop;
        long droppedTrailingFrames = 0;
        for (int i = keep; i < trailingCount; i++) {
            int slot = (trailingHead + i) % TRAILING_RING_SLOTS;
            droppedTrailingFrames += trailingLengths[slot] / bytesPerFrame;
        }
        releaseTrailing(keep, out);
        // 不把这些帧计入 getSkippedOutputFrameCount：播放时间线应只有
        // 可听部分（片头裁剪后从 0 开始），与用户听到的内容一致。
        resetTrack();
        if (atGaplessBoundary) {
            armTransition(droppedTrailingFrames);
        } else {
            finishTransition(0);
        }
    }

    private void releaseAllHeld(ByteArrayOutputStream out) {
        byte[] held = leading.toByteArray();
        out.write(held, 0, held.length);
        if (trailingCount > 0) releaseTrailing(trailingCount, out);
        if (partialBytes > 0) out.write(partial, 0, partialBytes);
    }

    private boolean isSilent(byte[] data, int length) {
        int frames = length / bytesPerFrame;
        if (frames <= 0) return true;
        double sumSquares = 0.0;
        for (int f = 0; f < frames; f++) {
            int base = f * bytesPerFrame;
            int monoSum = 0;
            for (int c = 0; c < channelCount; c++) {
                int lo = data[base + c * 2] & 0xff;
                int hi = data[base + c * 2 + 1];
                monoSum += (short) ((hi << 8) | lo);
            }
            double mono = (double) monoSum / channelCount;
            sumSquares += mono * mono;
        }
        double rms = Math.sqrt(sumSquares / frames);
        double threshold = Short.MAX_VALUE * Math.pow(10.0, SILENCE_THRESHOLD_DBFS / 20.0);
        return rms < threshold;
    }

    private void emit(ByteArrayOutputStream out) {
        if (out.size() == 0) return;
        ByteBuffer target = replaceOutputBuffer(out.size());
        target.put(out.toByteArray());
        target.flip();
    }

    private static void copy(ByteBuffer input, ByteArrayOutputStream out) {
        if (!input.hasRemaining()) return;
        byte[] bytes = new byte[input.remaining()];
        input.get(bytes);
        out.write(bytes, 0, bytes.length);
    }
}
