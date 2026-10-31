import com.ryanheise.just_audio.SondaDspAccess;

import java.io.*;
import java.nio.*;
import java.nio.file.*;
import java.util.Random;

/**
 * Off-device check of SondaDsp (the Android sound chain).
 *
 *   java DspCli selftest
 *   java DspCli run in.s16 out.s16 rate channels "g1,g2,g3,g4,g5" preampDb realce[@cutHz] [ir.f32 taps]
 *
 * "run" feeds the input in random-sized chunks (like ExoPlayer does), drains
 * at the end and writes the output with the engine latency removed, so it
 * lines up with the input sample for sample.
 */
public class DspCli {
    public static void main(String[] a) throws Exception {
        if (a[0].equals("selftest")) {
            SondaDspAccess.selfTest();
            System.out.println("selftest ok");
            return;
        }
        byte[] raw = Files.readAllBytes(Paths.get(a[1]));
        int rate = Integer.parseInt(a[3]), ch = Integer.parseInt(a[4]);
        String[] gs = a[5].split(",");
        double[] g = new double[5];
        boolean eq = false;
        for (int i = 0; i < 5; i++) { g[i] = Double.parseDouble(gs[i]); eq |= g[i] != 0; }
        double pre = Double.parseDouble(a[6]);
        eq |= pre != 0;
        String[] rx = a[7].split("@");
        double realce = Double.parseDouble(rx[0]);
        double realceHz = rx.length > 1 ? Double.parseDouble(rx[1]) : 16000;
        float[][] ir = null;
        if (a.length > 8) {
            int taps = Integer.parseInt(a[9]);
            ByteBuffer bb = ByteBuffer.wrap(Files.readAllBytes(Paths.get(a[8]))).order(ByteOrder.LITTLE_ENDIAN);
            ir = new float[4][taps];
            for (int f = 0; f < 4; f++) for (int i = 0; i < taps; i++) ir[f][i] = bb.getFloat();
        }
        SondaDspAccess.update(eq, g, pre, realce, realceHz, ir, ir);
        short[] in = new short[raw.length / 2];
        ByteBuffer.wrap(raw).order(ByteOrder.LITTLE_ENDIAN).asShortBuffer().get(in);
        int frames = in.length / ch;
        Object engine = SondaDspAccess.engine(rate, ch);
        int latency = SondaDspAccess.latency(engine);
        short[] out = new short[(frames + 4096 * 4) * ch];
        int outFrames = 0, pos = 0;
        Random r = new Random(7);
        long t0 = System.nanoTime();
        short[] chunk = new short[8192 * ch];
        short[] tmp = new short[(8192 + 4096 * 2) * ch];
        // Settings may change mid-stream: argument "switch" flips 360 on at 1/3 of the file.
        while (pos < frames) {
            int n = Math.min(frames - pos, 1 + r.nextInt(8000));
            System.arraycopy(in, pos * ch, chunk, 0, n * ch);
            int w = SondaDspAccess.process(engine, chunk, n, tmp);
            System.arraycopy(tmp, 0, out, outFrames * ch, w * ch);
            outFrames += w;
            pos += n;
        }
        long t1 = System.nanoTime();
        int w = SondaDspAccess.drain(engine, tmp);
        System.arraycopy(tmp, 0, out, outFrames * ch, w * ch);
        outFrames += w;
        System.err.printf("frames in %d, out %d, latency %d, %.1f x realtime%n",
                frames, outFrames, latency, frames / (double) rate / ((t1 - t0) / 1e9));
        ByteBuffer ob = ByteBuffer.allocate((outFrames - latency) * ch * 2).order(ByteOrder.LITTLE_ENDIAN);
        for (int i = latency * ch; i < outFrames * ch; i++) ob.putShort(out[i]);
        Files.write(Paths.get(a[2]), ob.array());
    }
}
