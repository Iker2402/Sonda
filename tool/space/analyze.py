import json, numpy as np
meta = json.load(open('out/space.json'))
T = meta['taps']
def load(fs):
    a = np.fromfile(f'out/space_{fs}.f32', '<f4').reshape(4, 4, T).astype(float)
    m = meta['rates'][str(fs)]
    return a, np.array(m['gramUncorrelated']), np.array(m['gramCentre'])
def weights(I):
    a = 0.25 + 0.75 * I; b = 0.30 + 0.55 * I
    return np.array([1, a, b, b * a])
def mix(comps, Gu, Gc, I):
    w = weights(I)
    e = 0.5 * (w @ Gu @ w + w @ Gc @ w)
    return np.tensordot(w, comps, 1) / np.sqrt(e), e
fs = 48000
comps, Gu, Gc = load(fs)
f = np.fft.rfftfreq(8192, 1 / fs)
for I in (0, 0.5, 1):
    h, e = mix(comps, Gu, Gc, I)
    d = int(0.0025 * fs)  # direct window 2.5 ms after onset
    on = np.argmax(np.abs(h[0]) > 0.1 * np.abs(h[0]).max())
    direct = sum((h[c, :on + d] ** 2).sum() for c in range(4))
    total = sum((h[c] ** 2).sum() for c in range(4))
    H = np.fft.rfft(h, 8192, axis=1)
    cen_l = np.abs(H[0] + H[2])
    unc = np.sqrt((np.abs(H[0]) ** 2 + np.abs(H[2]) ** 2) / 2)
    def band(x, lo, hi):
        m = (f >= lo) & (f < hi); return 20 * np.log10(np.sqrt(np.mean(x[m] ** 2)))
    bands = [(40, 100), (100, 300), (300, 1000), (1000, 3000), (3000, 6000), (6000, 10000), (10000, 16000), (16000, 20000)]
    # interaural coherence for uncorrelated L/R noise: ears = L*hLL + R*hRL, L*hLR + R*hRR
    cross = H[0] * np.conj(H[1]) + H[2] * np.conj(H[3])
    pl = np.abs(H[0]) ** 2 + np.abs(H[2]) ** 2; pr = np.abs(H[1]) ** 2 + np.abs(H[3]) ** 2
    def coh(lo, hi):
        m = (f >= lo) & (f < hi); return np.abs(cross[m].sum()) / np.sqrt(pl[m].sum() * pr[m].sum())
    print(f'I={I}: norm {1/np.sqrt(e):.3f}  DRR {10*np.log10(direct/(total-direct)):.1f} dB  peak {np.abs(h).max():.3f}')
    print('   centre resp  ', ' '.join(f'{band(cen_l, lo, hi):5.1f}' for lo, hi in bands))
    print('   uncorr resp  ', ' '.join(f'{band(unc, lo, hi):5.1f}' for lo, hi in bands))
    print('   ear coherence', ' '.join(f'{coh(lo, hi):5.2f}' for lo, hi in bands))
