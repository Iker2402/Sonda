# Designs the filters behind Sonda's "Sonido 360°" (headphone virtual surround).
#
# Everything here is linear and time invariant, so the whole effect is a 2x2
# matrix of FIR filters: [L, R] -> [left ear, right ear]. Four components are
# exported per sample rate and mixed in the app for the chosen intensity:
#   front  : virtual speakers L (+30°), R (-30°) and a soft centre (0°)
#   rear   : the stereo "side" signal decorrelated to speakers at ±110° / ±150°
#   roomF  : reflections + diffuse tail of the front speakers in a small room
#   roomR  : the same for the rear speakers
# final = front + a*rear + b*(roomF + a*roomR), normalised with the exported
# Gram matrices so the loudness stays the same as without the effect.
#
# HRTFs: MIT KEMAR, normal pinna (Gardner & Martin, MIT Media Lab, 1994),
# diffuse-field equalised, with an ideal low end below 250 Hz.
import json, sys
import numpy as np
from scipy import signal
from load_kemar import load

TAPS = 4096
C = 343.0
rng = np.random.default_rng(2402)

fs0, SRC, IRS0 = load()           # 44.1 kHz, (710,3), (710,512,2)
AZ = np.radians(SRC[:, 0]); EL = np.radians(SRC[:, 1])
DIRS = np.stack([np.cos(EL) * np.cos(AZ), np.cos(EL) * np.sin(AZ), np.sin(EL)], 1)


def smooth_oct(P, f, frac):
    out = np.empty_like(P)
    for i, fc in enumerate(f):
        if fc <= 0:
            out[i] = P[i]; continue
        lo, hi = fc * 2 ** (-frac / 2), fc * 2 ** (frac / 2)
        m = (f >= lo) & (f <= hi)
        out[i] = P[m].mean()
    return out


def minphase_from_mag(mag, n):
    """Minimum-phase FIR (length n) for a magnitude on an rfft grid."""
    nfft = (len(mag) - 1) * 2
    logm = np.log(np.maximum(mag, 1e-6))
    cep = np.fft.irfft(logm, nfft)
    w = np.zeros(nfft); w[0] = 1; w[1:nfft // 2] = 2; w[nfft // 2] = 1
    h = np.fft.irfft(np.exp(np.fft.rfft(cep * w)), nfft)[:n]
    return h * np.hanning(2 * n)[n:] ** 0.5 if n < nfft else h


def onset(h):
    a = np.abs(h)
    return int(np.argmax(a > 0.2 * a.max()))


def prepare_hrirs(fs):
    """Diffuse-field equalised HRIRs as minimum phase + pure delay (ITD).

    Working on magnitudes lets the low end be made ideal (a head is flat in
    the bass; the measurement speaker was not) without phase surprises.
    """
    irs = IRS0
    if fs != fs0:
        g = np.gcd(int(fs), int(fs0))
        irs = signal.resample_poly(IRS0, int(fs) // g, int(fs0) // g, axis=1)
    nfft = 2048
    f = np.fft.rfftfreq(nfft, 1 / fs)
    H = np.abs(np.fft.rfft(irs, nfft, axis=1))
    P = smooth_oct(np.mean(H ** 2, axis=(0, 2)), f, 1 / 3)
    inv = 1 / np.sqrt(P)
    inv /= inv[(f > 500) & (f < 2000)].mean()
    inv = np.clip(inv, 10 ** (-15 / 20), 10 ** (15 / 20))
    taper = np.clip((21000 - f) / 2500, 0, 1) ** 2  # no boost of noise at the very top
    lo = (f >= 300) & (f <= 500)
    blend = np.clip((f - 180) / 140, 0, 1)            # 180 Hz flat -> 320 Hz measured
    onsets = np.array([[onset(irs[i, :, e]) for e in range(2)] for i in range(irs.shape[0])])
    first = onsets.min()
    out = np.zeros((irs.shape[0], 320, 2))
    for i in range(irs.shape[0]):
        for e in range(2):
            mag = smooth_oct(H[i, :, e] ** 2, f, 1 / 12) ** 0.5 * inv
            level = np.sqrt(np.mean(mag[lo] ** 2))
            mag = np.exp(blend * np.log(np.maximum(mag, 1e-4)) + (1 - blend) * np.log(level))
            mag = mag * taper + 1e-4
            hmin = minphase_from_mag(mag, 256)
            place(out[i, :, e], hmin, int(onsets[i, e] - first) + 4, 1.0)
    return out


def nearest(direction):
    d = direction / np.linalg.norm(direction)
    return int(np.argmax(DIRS @ d))


def place(dst, h, delay, gain):
    """Adds h (n,) delayed by an integer number of samples into dst."""
    if delay >= len(dst) or gain == 0:
        return
    n = min(len(h), len(dst) - delay)
    dst[delay:delay + n] += gain * h[:n]


def velvet(fs, length_ms, density, seed):
    r = np.random.default_rng(seed)
    n = int(fs * length_ms / 1000)
    h = np.zeros(n)
    step = fs / density
    t = 0.0
    while t < n:
        k = int(t + r.uniform(0, step))
        if k < n:
            h[k] = r.choice([-1, 1]) * np.exp(-3.0 * k / n)
        t += step
    return h / np.sqrt((h ** 2).sum())


def one_pole_lp(x, fc, fs, times):
    if times == 0:
        return x
    a = np.exp(-2 * np.pi * fc / fs)
    for _ in range(times):
        x = signal.lfilter([1 - a], [1, -a], x)
    return x


# Small, treated listening room. x forward, y left, z up; listener at origin.
WALLS = [  # (axis, position, reflection coefficient)
    (0, 3.2, 0.72), (0, -2.8, 0.66), (1, 2.3, 0.70), (1, -2.4, 0.70),
    (2, -1.2, 0.35), (2, 1.7, 0.50),
]


def images(pos, order=2):
    """Image sources up to `order` reflections: list of (position, gain, bounces)."""
    out = []
    frontier = [(np.array(pos, float), 1.0, 0, -1)]
    for _ in range(order):
        nxt = []
        for p, g, k, last in frontier:
            for wi, (ax, w, beta) in enumerate(WALLS):
                if wi == last:
                    continue
                q = p.copy(); q[ax] = 2 * w - q[ax]
                nxt.append((q, g * beta, k + 1, wi))
        out += nxt
        frontier = nxt
    return [(p, g, k) for p, g, k, _ in out]


def speaker_pos(az_deg, dist=2.0, el_deg=0.0):
    a, e = np.radians(az_deg), np.radians(el_deg)
    return np.array([dist * np.cos(e) * np.cos(a), dist * np.cos(e) * np.sin(a), dist * np.sin(e)])


def render_speaker(hrirs, fs, pos, feed, direct, room, tail_seed):
    """Binaural response (TAPS, 2) of one speaker fed by `feed` (FIR)."""
    ref = 2.0
    out_d = np.zeros((TAPS, 2)); out_r = np.zeros((TAPS, 2))
    if direct:
        i = nearest(pos)
        for e in range(2):
            place(out_d[:, e], np.convolve(hrirs[i, :, e], feed), 0, 1.0)
    if room:
        for p, g, k in images(pos):
            r = np.linalg.norm(p)
            delay = int(round((r - ref) / C * fs))
            gain = g * ref / r
            i = nearest(p)
            for e in range(2):
                h = one_pole_lp(hrirs[i, :, e], 7500 / k ** 0.5, fs, k)
                h = np.convolve(h, feed) if len(feed) > 1 else h * feed[0]
                place(out_r[:, e], h, delay, gain)
        out_r += diffuse_tail(fs, tail_seed) * np.sqrt((feed ** 2).sum())
    return out_d, out_r


def diffuse_tail(fs, seed):
    """Late reverb at the ears: decaying noise, coherent at low frequencies only."""
    r = np.random.default_rng(seed)
    n = TAPS
    t = np.arange(n) / fs
    start = int(0.028 * fs)
    common = r.standard_normal(n)
    out = np.zeros((n, 2))
    bands = [(0, 500, 0.42), (500, 4000, 0.33), (4000, fs / 2, 0.20)]  # Hz, Hz, RT60 s
    for e in range(2):
        own = r.standard_normal(n)
        y = np.zeros(n)
        for lo, hi, rt in bands:
            src = common if hi <= 500 else (0.35 * common + own) / np.sqrt(1 + 0.35 ** 2)
            if lo == 0:
                sos = signal.butter(4, hi, 'lowpass', fs=fs, output='sos')
            elif hi >= fs / 2:
                sos = signal.butter(4, lo, 'highpass', fs=fs, output='sos')
            else:
                sos = signal.butter(4, [lo, hi], 'bandpass', fs=fs, output='sos')
            env = np.exp(-6.91 * t / rt)
            y += signal.sosfilt(sos, src) * env
        y[:start] = 0
        ramp = int(0.010 * fs)
        y[start:start + ramp] *= np.linspace(0, 1, ramp)
        fade = int(0.025 * fs)
        y[-fade:] *= np.cos(np.linspace(0, np.pi / 2, fade)) ** 2
        out[:, e] = y
    # Level of the tail: ~ -11 dB under the direct sound of one speaker.
    return out * (10 ** (-11 / 20) / np.sqrt((out ** 2).sum() / 2))


def build(fs):
    hrirs = prepare_hrirs(fs)
    comps = {k: np.zeros((4, TAPS)) for k in ('front', 'rear', 'roomF', 'roomR')}
    # channel order: LL (L->left ear), LR (L->right ear), RL, RR

    def add(comp_d, comp_r, pos, feedL, feedR, seed):
        for src, feed in ((0, feedL), (1, feedR)):
            if feed is None:
                continue
            d, r = render_speaker(hrirs, fs, pos, feed, comp_d is not None, comp_r is not None, seed + src)
            for e in range(2):
                if comp_d is not None:
                    comp_d[src * 2 + e] += d[:, e]
                if comp_r is not None:
                    comp_r[src * 2 + e] += r[:, e]

    one = np.array([1.0])
    # Front: L and R speakers, plus a soft centre fed by (L+R)/2.
    add(comps['front'], comps['roomF'], speaker_pos(30), one, None, 10)
    add(comps['front'], comps['roomF'], speaker_pos(-30), None, one, 20)
    gc = 0.30
    add(comps['front'], comps['roomF'], speaker_pos(0), one * gc * 0.5, one * gc * 0.5, 30)
    # Rear: side signal S = (L-R)/2, decorrelated per speaker, a bit later.
    for k, (az, ms, g) in enumerate([(110, 11.0, 0.80), (-110, 13.0, 0.80), (150, 17.0, 0.55), (-150, 19.5, 0.55)]):
        sign = 1 if az > 0 else -1
        dec = velvet(fs, 14, 1600, 100 + k)
        pre = np.zeros(int(ms / 1000 * fs)); feed = np.concatenate([pre, dec]) * g
        add(comps['rear'], comps['roomR'], speaker_pos(az), 0.5 * sign * feed, -0.5 * sign * feed, 40 + 2 * k)
    # Bass management: below 120 Hz the music goes straight to each ear, as
    # with plain headphones. Virtual rooms only make the bass boom and smear.
    xo = 120
    hp = signal.butter(2, xo, 'highpass', fs=fs, output='sos')
    lp = signal.butter(2, xo, 'lowpass', fs=fs, output='sos')
    for k in comps:
        comps[k] = signal.sosfilt(hp, signal.sosfilt(hp, comps[k], axis=1), axis=1)
    # The direct bass must arrive in phase with the virtual part around the
    # crossover, or a hole opens at 120 Hz: pick the delay that keeps the
    # response flattest from 50 to 300 Hz (reference intensity mix).
    ref = comps['front'] + 0.6 * comps['rear'] + 0.6 * (comps['roomF'] + 0.6 * comps['roomR'])
    nfft = 16384
    f = np.fft.rfftfreq(nfft, 1 / fs)
    m = (f >= 40) & (f <= 320)
    Hv = np.fft.rfft(ref, nfft, axis=1)[:, m]
    best = None
    for d0 in range(0, 400):
        imp = np.zeros(TAPS); imp[d0] = 1.0
        B = np.fft.rfft(signal.sosfilt(lp, signal.sosfilt(lp, imp)), nfft)[m]
        cen = np.abs(Hv[0] + B + Hv[2])
        unc = np.sqrt((np.abs(Hv[0] + B) ** 2 + np.abs(Hv[2]) ** 2))
        dev = max(np.ptp(20 * np.log10(cen)), np.ptp(20 * np.log10(unc)))
        if best is None or dev < best[0]:
            best = (dev, d0)
    print(fs, 'bass delay', best[1], 'samples, ripple %.1f dB' % best[0])
    imp = np.zeros(TAPS); imp[best[1]] = 1.0
    bass = signal.sosfilt(lp, signal.sosfilt(lp, imp))
    comps['front'][0] += bass
    comps['front'][3] += bass
    return comps


def timbre_fix(comps, fs, a=0.6, b=0.6):
    """Broad (1 octave) correction so the reference mix keeps the original tone."""
    mix = comps['front'] + a * comps['rear'] + b * (comps['roomF'] + a * comps['roomR'])
    nfft = 8192
    f = np.fft.rfftfreq(nfft, 1 / fs)
    H = np.fft.rfft(mix, nfft, axis=1)
    # Power at each ear for uncorrelated L/R plus for a centred source.
    unc = (np.abs(H[0]) ** 2 + np.abs(H[1]) ** 2 + np.abs(H[2]) ** 2 + np.abs(H[3]) ** 2) / 2
    cor = (np.abs(H[0] + H[2]) ** 2 + np.abs(H[1] + H[3]) ** 2) / 4
    P = smooth_oct((unc + cor) / 2, f, 1.0)
    inv = 1 / np.sqrt(P)
    inv /= inv[(f > 300) & (f < 3000)].mean()
    inv = np.clip(inv, 10 ** (-6 / 20), 10 ** (6 / 20))
    inv[f < 40] = inv[np.argmin(abs(f - 40))]
    eq = minphase_from_mag(inv, 512)
    for k in comps:
        for c in range(4):
            comps[k][c] = np.convolve(comps[k][c], eq)[:TAPS]
    fade = int(0.02 * fs)
    for k in comps:
        comps[k][:, -fade:] *= np.cos(np.linspace(0, np.pi / 2, fade)) ** 2


def gram(comps, fs):
    """Inner products used by the app to keep the loudness constant.

    Band-limited (100 Hz - 8 kHz, where loudness lives) energies for
    uncorrelated stereo and for a centred source; G[i][j] for components i, j.
    """
    keys = ['front', 'rear', 'roomF', 'roomR']
    sos = signal.butter(2, [100, 8000], 'bandpass', fs=fs, output='sos')
    filt = {k: signal.sosfilt(sos, comps[k], axis=1) for k in keys}
    Gu = np.zeros((4, 4)); Gc = np.zeros((4, 4))
    for i, a in enumerate(keys):
        for j, b in enumerate(keys):
            x, y = filt[a], filt[b]
            Gu[i, j] = sum((x[c] * y[c]).sum() for c in range(4)) / 2
            Gc[i, j] = (((x[0] + x[2]) * (y[0] + y[2])).sum() + ((x[1] + x[3]) * (y[1] + y[3])).sum()) / 4
    imp = np.zeros(TAPS); imp[0] = 1
    ref = signal.sosfilt(sos, imp)
    e_ref = (ref ** 2).sum()  # bypass: one unit impulse per ear
    return (Gu / e_ref).tolist(), (Gc / e_ref).tolist()


def main(outdir):
    meta = {'taps': TAPS, 'components': ['front', 'rear', 'roomF', 'roomR'],
            'channels': ['LL', 'LR', 'RL', 'RR'], 'rates': {}}
    for fs in (44100, 48000):
        comps = build(fs)
        timbre_fix(comps, fs)
        arr = np.stack([comps[k] for k in meta['components']]).astype('<f4')  # (4,4,TAPS)
        arr.tofile(f'{outdir}/space_{fs}.f32')
        gu, gc = gram(comps, fs)
        meta['rates'][str(fs)] = {'file': f'space_{fs}.f32', 'gramUncorrelated': gu, 'gramCentre': gc}
        print(fs, 'ok', 'peak', float(np.abs(arr).max()))
    json.dump(meta, open(f'{outdir}/space.json', 'w'), indent=1)


if __name__ == '__main__':
    main(sys.argv[1])
