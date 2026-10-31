package com.ryanheise.just_audio;

import androidx.media3.common.C;
import androidx.media3.common.audio.AudioProcessor;
import androidx.media3.common.audio.BaseAudioProcessor;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;

/**
 * Sonda: puts {@link SondaDsp} (equalizer, Realce, 360°, limiter) in
 * ExoPlayer's audio path. Works on 16-bit PCM, mono or stereo, at any rate;
 * anything else goes past untouched.
 */
final class SondaAudioProcessor extends BaseAudioProcessor {
    private SondaDsp.Engine engine;
    private short[] in = new short[0];
    private short[] out = new short[0];
    private boolean drainPending;

    @Override
    protected AudioFormat onConfigure(AudioFormat inputAudioFormat)
            throws UnhandledAudioFormatException {
        if (inputAudioFormat.encoding != C.ENCODING_PCM_16BIT
                || inputAudioFormat.channelCount < 1
                || inputAudioFormat.channelCount > 2) {
            return AudioFormat.NOT_SET;
        }
        return inputAudioFormat;
    }

    private SondaDsp.Engine engine() {
        AudioFormat f = inputAudioFormat;
        if (engine == null || engine.rate != f.sampleRate || engine.channels != f.channelCount) {
            engine = new SondaDsp.Engine(f.sampleRate, f.channelCount);
        }
        return engine;
    }

    @Override
    public void queueInput(ByteBuffer inputBuffer) {
        int bytes = inputBuffer.remaining();
        if (bytes == 0) return;
        SondaDsp.Engine e = engine();
        int ch = e.channels;
        int frames = bytes / (2 * ch);
        int samples = frames * ch;
        if (in.length < samples) in = new short[samples];
        int need = (frames + SondaDsp.BLOCK) * ch;
        if (out.length < need) out = new short[need];
        inputBuffer.order(ByteOrder.nativeOrder()).asShortBuffer().get(in, 0, samples);
        inputBuffer.position(inputBuffer.position() + samples * 2);
        int written = e.process(in, frames, out);
        if (written > 0) emit(written * ch);
    }

    private void emit(int samples) {
        ByteBuffer buffer = replaceOutputBuffer(samples * 2);
        buffer.asShortBuffer().put(out, 0, samples);
        buffer.position(samples * 2);
        buffer.flip();
    }

    @Override
    protected void onQueueEndOfStream() {
        // The last samples are still inside the engine. They are pushed out on
        // the next getOutput(), once whatever was there has been read.
        drainPending = engine != null;
    }

    @Override
    public ByteBuffer getOutput() {
        ByteBuffer output = super.getOutput();
        if (!output.hasRemaining() && drainPending) {
            drainPending = false;
            SondaDsp.Engine e = engine;
            int need = (SondaDsp.BLOCK * 2 + 256) * e.channels;
            if (out.length < need) out = new short[need];
            int frames = e.drain(out);
            if (frames > 0) {
                emit(frames * e.channels);
                output = super.getOutput();
            }
        }
        return output;
    }

    @Override
    public boolean isEnded() {
        return super.isEnded() && !drainPending;
    }

    @Override
    protected void onFlush() {
        drainPending = false;
        // flush() also reaches processors that are switched off (e.g. 5.1
        // audio): only an active one has an engine to clear.
        if (outputAudioFormat == AudioFormat.NOT_SET) {
            engine = null;
            return;
        }
        engine().reset();
    }

    @Override
    protected void onReset() {
        engine = null;
        drainPending = false;
        in = new short[0];
        out = new short[0];
    }
}
