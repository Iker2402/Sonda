import sys, struct, numpy as np
sys.path.insert(0, '.')
from analyze import load, mix
I = float(sys.argv[1]); fs = int(sys.argv[2]); out = sys.argv[3]
comps, Gu, Gc = load(fs)
h, e = mix(comps, Gu, Gc, I)
data = h.T.astype('<f4').tobytes()  # interleaved 4 channels
with open(out, 'wb') as f:
    f.write(b'RIFF' + struct.pack('<I', 36 + len(data)) + b'WAVEfmt ' + struct.pack('<IHHIIHH', 16, 3, 4, fs, fs * 16, 16, 32) + b'data' + struct.pack('<I', len(data)) + data)
np.save(out + '.npy', h)
