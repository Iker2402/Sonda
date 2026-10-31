package com.ryanheise.just_audio;

import java.util.Random;

/** Test-only bridge to the package-private SondaDsp. */
public class SondaDspAccess {
    public static void update(boolean eq, double[] g, double pre, double realce, double hz, float[][] a, float[][] b) {
        SondaDsp.update(eq, g, pre, realce, hz, a, b);
    }
    public static Object engine(int rate, int ch) { return new SondaDsp.Engine(rate, ch); }
    public static int latency(Object e) { return ((SondaDsp.Engine) e).latency(); }
    public static int process(Object e, short[] in, int n, short[] out) { return ((SondaDsp.Engine) e).process(in, n, out); }
    public static int drain(Object e, short[] out) { return ((SondaDsp.Engine) e).drain(out); }

    public static void selfTest() {
        Random r = new Random(1);
        // FFT against a naive DFT, and round trip.
        int n = 64;
        SondaDsp.Fft fft = new SondaDsp.Fft(n);
        float[] x = new float[n], X = new float[n + 2], y = new float[n];
        for (int i = 0; i < n; i++) x[i] = (float) r.nextGaussian();
        fft.forward(x, X);
        for (int k = 0; k <= n / 2; k++) {
            double re = 0, im = 0;
            for (int t = 0; t < n; t++) { re += x[t] * Math.cos(2 * Math.PI * k * t / n); im -= x[t] * Math.sin(2 * Math.PI * k * t / n); }
            if (Math.abs(re - X[2 * k]) > 1e-3 || Math.abs(im - X[2 * k + 1]) > 1e-3)
                throw new AssertionError("fft bin " + k + ": " + re + "," + im + " vs " + X[2 * k] + "," + X[2 * k + 1]);
        }
        fft.inverse(X, y);
        for (int i = 0; i < n; i++) if (Math.abs(x[i] - y[i]) > 1e-4) throw new AssertionError("ifft " + i);
        // Partitioned convolution against direct convolution.
        int B = 64, taps = 300, blocks = 12;
        SondaDsp.Convolver c = new SondaDsp.Convolver(B);
        float[][] ir = new float[4][taps];
        for (int f = 0; f < 4; f++) for (int i = 0; i < taps; i++) ir[f][i] = (float) (r.nextGaussian() * Math.exp(-i / 80.0));
        SondaDsp.Convolver.Filters fl = c.prepare(ir);
        float[][] in = new float[2][B * blocks];
        for (int ch = 0; ch < 2; ch++) for (int i = 0; i < in[ch].length; i++) in[ch][i] = (float) r.nextGaussian();
        float[] oL = new float[B], oR = new float[B];
        double err = 0, ref2 = 0;
        for (int b = 0; b < blocks; b++) {
            float[] l = java.util.Arrays.copyOfRange(in[0], b * B, b * B + B);
            float[] rr = java.util.Arrays.copyOfRange(in[1], b * B, b * B + B);
            c.feed(l, rr);
            c.output(fl, oL, oR);
            c.advance();
            for (int i = 0; i < B; i++) {
                int t = b * B + i;
                double el = 0, er = 0;
                for (int k = 0; k < taps && k <= t; k++) {
                    el += in[0][t - k] * ir[0][k] + in[1][t - k] * ir[2][k];
                    er += in[0][t - k] * ir[1][k] + in[1][t - k] * ir[3][k];
                }
                err += (el - oL[i]) * (el - oL[i]) + (er - oR[i]) * (er - oR[i]);
                ref2 += el * el + er * er;
            }
        }
        double rel = Math.sqrt(err / ref2);
        if (rel > 1e-5) throw new AssertionError("convolution rel error " + rel);
        System.out.println("fft + convolution ok (rel err " + rel + ")");
    }
}
