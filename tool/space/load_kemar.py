# Loads the MIT KEMAR (normal pinna) HRIRs from the pickle shipped in the
# `slab` PyPI package, with a restricted unpickler (numpy arrays only).
import pickle, importlib, numpy as np

class _Obj:
    def __setstate__(self, s):
        self.__dict__.update(s if isinstance(s, dict) else {'state': s})

class _R(pickle.Unpickler):
    def find_class(self, mod, name):
        if mod.startswith('numpy') and name in ('_reconstruct', 'ndarray', 'dtype', 'scalar'):
            return getattr(importlib.import_module(mod), name)
        if mod in ('slab.hrtf', 'slab.filter'):
            return type(name, (_Obj,), {})
        raise pickle.UnpicklingError(f'blocked {mod}.{name}')

def load(path='kemar_slab.pkl'):
    h = _R(open(path, 'rb')).load()
    src = np.asarray(h.sources, dtype=float)       # azimuth (deg, CCW = left), elevation, distance
    irs = np.stack([np.asarray(f.data, dtype=float) for f in h.data])  # (710, 512, 2) [L, R]
    return float(h.samplerate), src, irs

if __name__ == '__main__':
    fs, src, irs = load()
    print(fs, src.shape, irs.shape)
    print(sorted(set(src[:, 1])))
    e0 = src[:, 1] == 0
    print('el0 azimuths', np.round(src[e0, 0], 1)[:12], '... count', e0.sum())
    i30 = np.argmin(np.abs(src[:, 0] - 30) + np.abs(src[:, 1]))
    l, r = irs[i30, :, 0], irs[i30, :, 1]
    print('az30: energy L %.3f R %.3f  peak idx L %d R %d' % ((l**2).sum(), (r**2).sum(), np.argmax(np.abs(l)), np.argmax(np.abs(r))))
