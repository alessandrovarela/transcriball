"""Synthetic smoke corpus only; never a substitute for real-class evaluation."""
import subprocess
from pathlib import Path
import numpy as np
import soundfile as sf
from scipy.signal import resample_poly
from math import gcd

import sys
OUT = Path(sys.argv[1]).resolve().parent
examples = [
    ('english', 'Samantha', 'Today we are practicing English. Yesterday I went to the market and bought three apples.'),
    ('portuguese', 'Luciana', 'Agora vamos explicar em português. Ontem eu fui ao mercado e comprei três maçãs.'),
]
audio = {}
for name, voice, text in examples:
    aiff = OUT / f'{name}.aiff'
    subprocess.run(['say', '-v', voice, '-r', '150', '-o', str(aiff), text], check=True)
    samples, rate = sf.read(aiff, dtype='float32')
    if samples.ndim > 1:
        samples = samples.mean(axis=1)
    divisor = gcd(rate, 16000)
    samples = resample_poly(samples, 16000 // divisor, rate // divisor)
    if len(samples) == 0 or np.max(np.abs(samples)) < 1e-5:
        raise RuntimeError(f'Synthesis produced no signal: {name}')
    audio[name] = samples
mixed = np.concatenate([audio['english'], np.zeros(8000, dtype='float32'), audio['portuguese']])
sf.write(sys.argv[1], mixed, 16000)
if len(sys.argv) == 3:
    sf.write(sys.argv[2], np.tile(mixed, 1 + 125 * 16000 // len(mixed)), 16000)
