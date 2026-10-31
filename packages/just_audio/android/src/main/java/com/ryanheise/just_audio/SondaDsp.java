package com.ryanheise.just_audio;

/**
 * Sonda: the sound chain applied to every song on Android. Plain Java with no
 * Android classes, so it can be compiled and tested off the device.
 *
 * <pre>
 *   16-bit PCM -> preamp + equalizer -> Realce -> Sonido 360° -> limiter -> 16-bit
 * </pre>
 *
 * Audio moves through in blocks of {@link #BLOCK} frames (about 21 ms) so the
 * 360° convolution can use FFTs. The delay is the same with the effects on or
 * off, so switching one never makes the music jump. With every effect off the
 * samples come out exactly as they went in (only delayed).
 *
 * The same equalizer formulas as ffmpeg's "equalizer" filter (used by the
 * desktop build) are used here, and the 360° filters are the same files, so
 * both versions of the app sound alike.
 */
final class SondaDsp {
    static final int BLOCK = 1024;
    static final double[] EQ_FREQS = {60, 230, 910, 3600, 14000};
    static final double[] EQ_WIDTHS = {1.0, 1.2, 1.2, 1.2, 1.0}; // octaves
    static final double CEILING = 0.966; // -0.3 dBFS
    static final double REALCE_GAIN = 4.0;
    static final double REALCE_DRIVE = 4.0;

    // ------------------------------------------------------------- settings

    /** What the app asked for. Immutable: replaced as a whole. */
    static final class Settings {
        final boolean eq;
        final double[] gains;
        final double preampDb;
        final double realce;      // 0 = off .. 1
        final double realceHz;    // where the file's top end was cut; 0 = not cut
        final float[][] ir44;     // [4][taps]: LL, LR, RL, RR. null = 360° off
        final float[][] ir48;
        final int version;

        Settings(boolean eq, double[] gains, double preampDb, double realce,
                double realceHz, float[][] ir44, float[][] ir48, int version) {
            this.eq = eq;
            this.gains = gains;
            this.preampDb = preampDb;
            this.realce = realce;
            this.realceHz = realceHz;
            this.ir44 = ir44;
            this.ir48 = ir48;
            this.version = version;
        }

        boolean eqActive() {
            if (!eq) return false;
            if (Math.abs(preampDb) > 0.01) return true;
            for (double g : gains) if (Math.abs(g) >= 0.05) return true;
            return false;
        }

        boolean spaceOn() {
            return ir44 != null && ir48 != null;
        }
    }

    private static volatile Settings settings =
            new Settings(false, new double[5], 0, 0, 16000, null, null, 0);
    private static int versionCounter = 0;

    static synchronized void update(boolean eq, double[] gains, double preampDb,
            double realce, double realceHz, float[][] ir44, float[][] ir48) {
        double[] g = new double[5];
        for (int i = 0; i < 5 && gains != null && i < gains.length; i++) g[i] = gains[i];
        settings = new Settings(eq, g, preampDb, Math.max(0, Math.min(1, realce)),
                Math.max(0, realceHz), ir44, ir48, ++versionCounter);
    }

    static Settings settings() {
        return settings;
    }

    // --------------------------------------------------------------- engine

    /** The state of one audio stream (one per player). Not thread safe. */
    static final class Engine {
        final int rate;
        final int channels;

        private Settings applied;
        private boolean eqOn;
        private boolean realceOn;
        private double preamp = 1;

        // Input FIFO (interleaved) waiting to fill a block.
        private final short[] fifo;
        private int fifoFrames;
        private final float[][] work;

        // Equalizer: per band, per channel, transposed direct form II.
        private final double[][] eqB0 = new double[5][1], eqB1 = new double[5][1],
                eqB2 = new double[5][1], eqA1 = new double[5][1], eqA2 = new double[5][1];
        private final boolean[] eqBand = new boolean[5];
        private final double[][] eqZ1, eqZ2;

        // Realce (harmonic exciter for the top end).
        private final Biquad[] exHp1a, exHp1b, exHp2a, exHp2b, exHp2c;
        private double exAmount;
        private double exHz = -1;

        // 360°.
        private final Convolver conv;
        private Convolver.Filters spaceCur;   // null = dry
        private Convolver.Filters spaceNext;
        private boolean spaceSwitch;
        private final float[][] wet = new float[2][BLOCK];
        private final float[][] wet2 = new float[2][BLOCK];
        private boolean convInUse;

        // Limiter (linked across channels, with look-ahead).
        private final int look;
        private final float[][] delay;
        private int delayPos;
        private final float[] peakRing;
        private final long[] dequeIdx;
        private final float[] dequeVal;
        private int dqHead, dqTail;
        private long frameNo;
        private double gain = 1;
        private final double attack, release;

        private int rng = 0x2402abcd;

        Engine(int rate, int channels) {
            this.rate = rate;
            this.channels = channels;
            fifo = new short[BLOCK * channels];
            work = new float[channels][BLOCK];
            eqZ1 = new double[5][channels];
            eqZ2 = new double[5][channels];
            exHp1a = new Biquad[channels];
            exHp1b = new Biquad[channels];
            exHp2a = new Biquad[channels];
            exHp2b = new Biquad[channels];
            exHp2c = new Biquad[channels];
            buildExciter(16000);
            conv = channels == 2 ? new Convolver(BLOCK) : null;
            look = Math.max(16, (int) Math.round(rate * 0.0015));
            delay = new float[channels][look];
            peakRing = new float[look + 1];
            dequeIdx = new long[look + 2];
            dequeVal = new float[look + 2];
            attack = 1 - Math.exp(-3.0 / look);
            release = 1 - Math.exp(-1.0 / (0.08 * rate));
        }

        /**
         * Frames of silence the output starts with (the limiter look-ahead).
         * The same whatever is switched on. On top of this, up to one block
         * waits inside before it comes out.
         */
        int latency() {
            return look;
        }

        void reset() {
            fifoFrames = 0;
            for (double[] z : eqZ1) java.util.Arrays.fill(z, 0);
            for (double[] z : eqZ2) java.util.Arrays.fill(z, 0);
            for (int c = 0; c < channels; c++) {
                exHp1a[c].reset();
                exHp1b[c].reset();
                exHp2a[c].reset();
                exHp2b[c].reset();
                exHp2c[c].reset();
                java.util.Arrays.fill(delay[c], 0);
            }
            if (conv != null) conv.reset();
            if (spaceNext != null) {
                spaceCur = spaceNext;
                spaceNext = null;
            }
            spaceSwitch = false;
            convInUse = false;
            delayPos = 0;
            dqHead = dqTail = 0;
            frameNo = 0;
            gain = 1;
        }

        /**
         * Takes {@code frames} interleaved frames from {@code in} and writes the
         * finished ones to {@code out} (room for {@code frames + BLOCK} frames).
         * Returns how many frames were written.
         */
        int process(short[] in, int frames, short[] out) {
            int written = 0;
            int pos = 0;
            while (pos < frames) {
                int take = Math.min(frames - pos, BLOCK - fifoFrames);
                System.arraycopy(in, pos * channels, fifo, fifoFrames * channels, take * channels);
                fifoFrames += take;
                pos += take;
                if (fifoFrames == BLOCK) {
                    runBlock(out, written * channels, BLOCK);
                    written += BLOCK;
                    fifoFrames = 0;
                }
            }
            return written;
        }

        /** End of the song: pushes out what is still inside. */
        int drain(short[] out) {
            int valid = fifoFrames + look;
            // Silence pushes the last real samples through the block and the look-ahead.
            java.util.Arrays.fill(fifo, fifoFrames * channels, fifo.length, (short) 0);
            int n = 0;
            short[] tmp = new short[BLOCK * channels];
            int blocks = (valid + BLOCK - 1) / BLOCK;
            for (int b = 0; b < blocks; b++) {
                runBlock(tmp, 0, BLOCK);
                int keep = Math.min(BLOCK, valid - n);
                System.arraycopy(tmp, 0, out, n * channels, keep * channels);
                n += keep;
                java.util.Arrays.fill(fifo, (short) 0);
            }
            fifoFrames = 0;
            return n;
        }

        private void refresh() {
            Settings s = settings;
            if (s == applied) return;
            boolean first = applied == null;
            applied = s;
            eqOn = s.eqActive();
            preamp = eqOn ? Math.pow(10, s.preampDb / 20) : 1;
            for (int b = 0; b < 5; b++) {
                double g = s.gains[b];
                boolean was = eqBand[b];
                eqBand[b] = eqOn && Math.abs(g) >= 0.05 && EQ_FREQS[b] < rate * 0.49;
                if (!eqBand[b]) continue;
                if (!was) {
                    java.util.Arrays.fill(eqZ1[b], 0);
                    java.util.Arrays.fill(eqZ2[b], 0);
                }
                // ffmpeg af_biquads.c, "equalizer" with width in octaves.
                double A = Math.pow(10, g / 40);
                double w0 = 2 * Math.PI * EQ_FREQS[b] / rate;
                double alpha = Math.sin(w0) * Math.sinh(Math.log(2) / 2 * EQ_WIDTHS[b] * w0 / Math.sin(w0));
                double a0 = 1 + alpha / A;
                eqB0[b][0] = (1 + alpha * A) / a0;
                eqB1[b][0] = -2 * Math.cos(w0) / a0;
                eqB2[b][0] = (1 - alpha * A) / a0;
                eqA1[b][0] = -2 * Math.cos(w0) / a0;
                eqA2[b][0] = (1 - alpha / A) / a0;
            }
            double top = Math.min(s.realceHz, rate * 0.45);
            // realceHz 0: the file is not cut (nothing to give back).
            realceOn = s.realce > 0.001 && s.realceHz > 0 && s.realceHz < rate * 0.45;
            if (realceOn && Math.abs(top - exHz) > 1) buildExciter(top);
            exAmount = s.realce * REALCE_GAIN;
            Convolver.Filters target = null;
            if (conv != null && s.spaceOn()) target = conv.prepare(pickIr(s));
            if (first) {
                spaceCur = target;
                spaceNext = null;
                spaceSwitch = false;
            } else if (target != spaceCur || spaceSwitch) {
                spaceNext = target;
                spaceSwitch = true;
            }
        }

        private float[][] pickIr(Settings s) {
            boolean use44 = Math.abs(rate - 44100) <= Math.abs(rate - 48000);
            float[][] base = use44 ? s.ir44 : s.ir48;
            int baseRate = use44 ? 44100 : 48000;
            if (baseRate == rate) return base;
            return resample(base, baseRate, rate);
        }

        private void runBlock(short[] out, int outOff, int n) {
            refresh();
            final int ch = channels;
            for (int i = 0; i < n; i++) {
                for (int c = 0; c < ch; c++) work[c][i] = fifo[i * ch + c] * (1f / 32768f);
            }
            boolean spaceBusy = conv != null && (spaceCur != null || spaceSwitch);
            // Coming back to the 360° after a while off: forget the old input
            // history, or a moment of past music would ring through the room.
            if (spaceBusy && !convInUse) conv.reset();
            convInUse = spaceBusy;
            boolean modified = eqOn || realceOn || spaceBusy;
            if (eqOn) equalize(n);
            if (realceOn) excite(n);
            if (spaceBusy) space(n);
            limit(n, modified);
            boolean dither = modified || gain < 0.99999;
            for (int i = 0; i < n; i++) {
                for (int c = 0; c < ch; c++) {
                    float v = work[c][i] * 32768f;
                    if (dither) {
                        rng ^= rng << 13; rng ^= rng >>> 17; rng ^= rng << 5;
                        int r1 = rng & 0xffff;
                        rng ^= rng << 13; rng ^= rng >>> 17; rng ^= rng << 5;
                        int r2 = rng & 0xffff;
                        v += (r1 - r2) * (1f / 65536f);
                    }
                    int q = Math.round(v);
                    if (q > 32767) q = 32767;
                    else if (q < -32768) q = -32768;
                    out[outOff + i * ch + c] = (short) q;
                }
            }
        }

        private void equalize(int n) {
            for (int c = 0; c < channels; c++) {
                float[] x = work[c];
                if (preamp != 1) for (int i = 0; i < n; i++) x[i] *= (float) preamp;
                for (int b = 0; b < 5; b++) {
                    if (!eqBand[b]) continue;
                    double b0 = eqB0[b][0], b1 = eqB1[b][0], b2 = eqB2[b][0];
                    double a1 = eqA1[b][0], a2 = eqA2[b][0];
                    double z1 = eqZ1[b][c], z2 = eqZ2[b][c];
                    for (int i = 0; i < n; i++) {
                        double in = x[i];
                        double y = b0 * in + z1;
                        z1 = b1 * in - a1 * y + z2;
                        z2 = b2 * in - a2 * y;
                        x[i] = (float) y;
                    }
                    eqZ1[b][c] = z1;
                    eqZ2[b][c] = z2;
                }
            }
        }

        /**
         * Realce: a compressed file loses its top octave (an mp3 or AAC at
         * 128 kbps is cut at about 16 kHz). The octave under that cut is
         * gently saturated, which creates harmonics above it, and only what
         * lands above the cut is added back: the "air" returns and nothing
         * the file already had is touched.
         */
        /** Harmonics are made from the octave under f2 and only kept above f2. */
        private void buildExciter(double f2) {
            exHz = f2;
            double f1 = Math.max(3000, f2 / 2);
            for (int c = 0; c < channels; c++) {
                exHp1a[c] = Biquad.highpass(f1, rate);
                exHp1b[c] = Biquad.highpass(f1, rate);
                exHp2a[c] = Biquad.highpass(f2, rate);
                exHp2b[c] = Biquad.highpass(f2, rate);
                exHp2c[c] = Biquad.highpass(f2, rate);
            }
        }

        private void excite(int n) {
            for (int c = 0; c < channels; c++) {
                float[] x = work[c];
                Biquad h1 = exHp1a[c], h2 = exHp1b[c], h3 = exHp2a[c], h4 = exHp2b[c], h5 = exHp2c[c];
                for (int i = 0; i < n; i++) {
                    double band = h2.run(h1.run(x[i]));
                    double e = band * REALCE_DRIVE;
                    double s = e / (1 + Math.abs(e)) + 0.6 * e * e / (1 + e * e);
                    double add = h5.run(h4.run(h3.run(s)));
                    x[i] += (float) (add * exAmount);
                }
            }
        }

        private void space(int n) {
            if (spaceSwitch) {
                // Crossfade from the old filters (or dry) to the new ones over one block.
                render(spaceCur, wet, n);
                render(spaceNext, wet2, n);
                conv.advance();
                for (int c = 0; c < 2; c++) {
                    for (int i = 0; i < n; i++) {
                        float t = (i + 0.5f) / n;
                        work[c][i] = wet[c][i] * (1 - t) + wet2[c][i] * t;
                    }
                }
                spaceCur = spaceNext;
                spaceNext = null;
                spaceSwitch = false;
            } else {
                render(spaceCur, wet, n);
                conv.advance();
                System.arraycopy(wet[0], 0, work[0], 0, n);
                System.arraycopy(wet[1], 0, work[1], 0, n);
            }
        }

        /** Output of the filter set f (null = untouched) for the current block. */
        private void render(Convolver.Filters f, float[][] dst, int n) {
            if (f == null) {
                System.arraycopy(work[0], 0, dst[0], 0, n);
                System.arraycopy(work[1], 0, dst[1], 0, n);
                conv.feed(work[0], work[1]);
                return;
            }
            conv.feed(work[0], work[1]);
            conv.output(f, dst[0], dst[1]);
        }

        private void limit(int n, boolean active) {
            final int ch = channels;
            for (int i = 0; i < n; i++) {
                float peak = 0;
                for (int c = 0; c < ch; c++) {
                    float a = Math.abs(work[c][i]);
                    if (a > peak) peak = a;
                }
                // Sliding maximum over the look-ahead window (monotonic deque).
                long idx = frameNo++;
                int cap = dequeIdx.length;
                while (dqTail != dqHead && dequeVal[(dqTail - 1 + cap) % cap] <= peak) {
                    dqTail = (dqTail - 1 + cap) % cap;
                }
                dequeIdx[dqTail] = idx;
                dequeVal[dqTail] = peak;
                dqTail = (dqTail + 1) % cap;
                while (dqHead != dqTail && dequeIdx[dqHead] < idx - look) {
                    dqHead = (dqHead + 1) % cap;
                }
                float winMax = dequeVal[dqHead];
                double target = active && winMax > CEILING ? CEILING / winMax : 1.0;
                if (target < gain) gain += (target - gain) * attack;
                else gain += (target - gain) * release;
                if (!active && gain > 0.9999) gain = 1;
                for (int c = 0; c < ch; c++) {
                    float d = delay[c][delayPos];
                    delay[c][delayPos] = work[c][i];
                    float y = (float) (d * gain);
                    if (active) {
                        if (y > CEILING) y = (float) CEILING;
                        else if (y < -CEILING) y = (float) -CEILING;
                    }
                    work[c][i] = y;
                }
                delayPos = (delayPos + 1) % look;
            }
        }
    }

    /** Linear resampling of the 360° filters for unusual sample rates. */
    static float[][] resample(float[][] ir, int from, int to) {
        int taps = ir[0].length;
        int n = Math.min(8192, (int) Math.round((long) taps * to / (double) from));
        float[][] out = new float[ir.length][n];
        double step = from / (double) to;
        double scale = from / (double) to; // keeps the energy per second the same
        for (int f = 0; f < ir.length; f++) {
            for (int i = 0; i < n; i++) {
                double t = i * step;
                int k = (int) t;
                double frac = t - k;
                double a = k < taps ? ir[f][k] : 0;
                double b = k + 1 < taps ? ir[f][k + 1] : 0;
                out[f][i] = (float) ((a + (b - a) * frac) * scale);
            }
        }
        return out;
    }

    // ---------------------------------------------------------------- parts

    static final class Biquad {
        final double b0, b1, b2, a1, a2;
        double z1, z2;

        Biquad(double b0, double b1, double b2, double a1, double a2) {
            this.b0 = b0;
            this.b1 = b1;
            this.b2 = b2;
            this.a1 = a1;
            this.a2 = a2;
        }

        static Biquad highpass(double f, int rate) {
            double w0 = 2 * Math.PI * f / rate;
            double alpha = Math.sin(w0) / (2 * Math.sqrt(0.5));
            double cos = Math.cos(w0);
            double a0 = 1 + alpha;
            return new Biquad((1 + cos) / 2 / a0, -(1 + cos) / a0, (1 + cos) / 2 / a0,
                    -2 * cos / a0, (1 - alpha) / a0);
        }

        double run(double x) {
            double y = b0 * x + z1;
            z1 = b1 * x - a1 * y + z2;
            z2 = b2 * x - a2 * y;
            return y;
        }

        void reset() {
            z1 = z2 = 0;
        }
    }

    /**
     * Stereo in, stereo out convolution with a 2x2 matrix of long filters:
     * uniformly partitioned overlap-save with real FFTs of 2 x BLOCK points.
     */
    static final class Convolver {
        final int B, N;
        private final Fft fft;
        private final float[][] prev = new float[2][];
        private final float[] time;
        private final float[] accL, accR, spec;
        private int maxParts = 1;
        private float[][][] fdl = new float[2][1][];  // [input][partition][2*(B+1)]
        private int pos;

        /** Spectra of one filter set: [filter 0..3][partition][2*(B+1)]. */
        static final class Filters {
            final float[][][] h;
            final int parts;
            final float[][] source;

            Filters(float[][][] h, int parts, float[][] source) {
                this.h = h;
                this.parts = parts;
                this.source = source;
            }
        }

        private Filters cache;

        Convolver(int block) {
            B = block;
            N = 2 * block;
            fft = new Fft(N);
            prev[0] = new float[B];
            prev[1] = new float[B];
            time = new float[N];
            accL = new float[2 * (B + 1)];
            accR = new float[2 * (B + 1)];
            spec = new float[2 * (B + 1)];
            ensureParts(1);
        }

        /** Spectra for these filters (kept while the same arrays are passed). */
        Filters prepare(float[][] ir) {
            if (cache != null && cache.source == ir) return cache;
            int taps = ir[0].length;
            int parts = (taps + B - 1) / B;
            float[][][] h = new float[4][parts][];
            for (int f = 0; f < 4; f++) {
                for (int p = 0; p < parts; p++) {
                    java.util.Arrays.fill(time, 0);
                    int len = Math.min(B, taps - p * B);
                    System.arraycopy(ir[f], p * B, time, 0, len);
                    float[] s = new float[2 * (B + 1)];
                    fft.forward(time, s);
                    h[f][p] = s;
                }
            }
            ensureParts(parts);
            cache = new Filters(h, parts, ir);
            return cache;
        }

        private void ensureParts(int parts) {
            if (parts <= maxParts && fdl[0][0] != null) return;
            int keep = Math.max(parts, maxParts);
            float[][][] n = new float[2][keep][];
            for (int i = 0; i < 2; i++) {
                for (int p = 0; p < keep; p++) n[i][p] = new float[2 * (B + 1)];
            }
            fdl = n;
            maxParts = keep;
            pos = 0;
        }

        void reset() {
            for (int i = 0; i < 2; i++) {
                java.util.Arrays.fill(prev[i], 0);
                for (float[] s : fdl[i]) java.util.Arrays.fill(s, 0);
            }
            pos = 0;
        }

        private boolean fed;

        /** Takes the next block of input (L, R). Call once per block. */
        void feed(float[] l, float[] r) {
            if (fed) return;
            float[][] in = {l, r};
            for (int i = 0; i < 2; i++) {
                System.arraycopy(prev[i], 0, time, 0, B);
                System.arraycopy(in[i], 0, time, B, B);
                fft.forward(time, fdl[i][pos]);
                System.arraycopy(in[i], 0, prev[i], 0, B);
            }
            fed = true;
        }

        /** Moves to the next block (after feed and every output call). */
        void advance() {
            pos = (pos + 1) % maxParts;
            fed = false;
        }

        void output(Filters f, float[] outL, float[] outR) {
            java.util.Arrays.fill(accL, 0);
            java.util.Arrays.fill(accR, 0);
            int bins = B + 1;
            for (int p = 0; p < f.parts; p++) {
                int k = ((pos - p) % maxParts + maxParts) % maxParts;
                float[] xl = fdl[0][k], xr = fdl[1][k];
                float[] hLL = f.h[0][p], hLR = f.h[1][p], hRL = f.h[2][p], hRR = f.h[3][p];
                for (int b = 0; b < bins; b++) {
                    int re = 2 * b, im = re + 1;
                    float lr = xl[re], li = xl[im], rr = xr[re], ri = xr[im];
                    accL[re] += lr * hLL[re] - li * hLL[im] + rr * hRL[re] - ri * hRL[im];
                    accL[im] += lr * hLL[im] + li * hLL[re] + rr * hRL[im] + ri * hRL[re];
                    accR[re] += lr * hLR[re] - li * hLR[im] + rr * hRR[re] - ri * hRR[im];
                    accR[im] += lr * hLR[im] + li * hLR[re] + rr * hRR[im] + ri * hRR[re];
                }
            }
            fft.inverse(accL, time);
            System.arraycopy(time, B, outL, 0, B);
            fft.inverse(accR, time);
            System.arraycopy(time, B, outR, 0, B);
        }
    }

    /** Real FFT of size N (power of two) through a complex FFT of N/2. */
    static final class Fft {
        final int n, m;
        private final float[] cos, sin;      // complex FFT twiddles (size m)
        private final float[] wr, wi;        // real-FFT post twiddles (size m + 1)
        private final int[] rev;
        private final float[] zr, zi;

        Fft(int n) {
            if (Integer.bitCount(n) != 1 || n < 4) throw new IllegalArgumentException("n");
            this.n = n;
            this.m = n / 2;
            cos = new float[m / 2];
            sin = new float[m / 2];
            for (int i = 0; i < m / 2; i++) {
                cos[i] = (float) Math.cos(2 * Math.PI * i / m);
                sin[i] = (float) -Math.sin(2 * Math.PI * i / m);
            }
            wr = new float[m + 1];
            wi = new float[m + 1];
            for (int k = 0; k <= m; k++) {
                wr[k] = (float) Math.cos(2 * Math.PI * k / n);
                wi[k] = (float) -Math.sin(2 * Math.PI * k / n);
            }
            rev = new int[m];
            int bits = Integer.numberOfTrailingZeros(m);
            for (int i = 0; i < m; i++) rev[i] = Integer.reverse(i) >>> (32 - bits);
            zr = new float[m];
            zi = new float[m];
        }

        private void complex(boolean inverse) {
            for (int i = 0; i < m; i++) {
                int j = rev[i];
                if (j > i) {
                    float t = zr[i]; zr[i] = zr[j]; zr[j] = t;
                    t = zi[i]; zi[i] = zi[j]; zi[j] = t;
                }
            }
            for (int size = 2; size <= m; size <<= 1) {
                int half = size >> 1, step = m / size;
                for (int start = 0; start < m; start += size) {
                    for (int k = 0; k < half; k++) {
                        float c = cos[k * step];
                        float s = inverse ? -sin[k * step] : sin[k * step];
                        int a = start + k, b = a + half;
                        float tr = zr[b] * c - zi[b] * s;
                        float ti = zr[b] * s + zi[b] * c;
                        zr[b] = zr[a] - tr;
                        zi[b] = zi[a] - ti;
                        zr[a] += tr;
                        zi[a] += ti;
                    }
                }
            }
        }

        /** x: n real samples. out: (n/2 + 1) complex bins, interleaved re/im. */
        void forward(float[] x, float[] out) {
            for (int i = 0; i < m; i++) {
                zr[i] = x[2 * i];
                zi[i] = x[2 * i + 1];
            }
            complex(false);
            for (int k = 0; k <= m; k++) {
                int a = k % m, b = (m - k) % m;
                float r1 = zr[a], i1 = zi[a], r2 = zr[b], i2 = -zi[b]; // Z[k], conj(Z[m-k])
                float er = (r1 + r2) * 0.5f, ei = (i1 + i2) * 0.5f;    // even part
                float dr = (r1 - r2) * 0.5f, di = (i1 - i2) * 0.5f;
                float or = di, oi = -dr;                                 // (Z - conj)/(2i)
                out[2 * k] = er + wr[k] * or - wi[k] * oi;
                out[2 * k + 1] = ei + wr[k] * oi + wi[k] * or;
            }
        }

        /** Inverse of {@link #forward}: (n/2 + 1) complex bins to n real samples. */
        void inverse(float[] in, float[] x) {
            for (int k = 0; k < m; k++) {
                float xr = in[2 * k], xi = in[2 * k + 1];
                float yr = in[2 * (m - k)], yi = -in[2 * (m - k) + 1];     // conj(X[m-k])
                float er = (xr + yr) * 0.5f, ei = (xi + yi) * 0.5f;
                float dr = (xr - yr) * 0.5f, di = (xi - yi) * 0.5f;
                // O = D / W^k = D * conj(W^k)
                float or = dr * wr[k] + di * wi[k];
                float oi = di * wr[k] - dr * wi[k];
                zr[k] = er - oi;   // E + i*O
                zi[k] = ei + or;
            }
            complex(true);
            float inv = 1f / m;
            for (int i = 0; i < m; i++) {
                x[2 * i] = zr[i] * inv;
                x[2 * i + 1] = zi[i] * inv;
            }
        }
    }
}
