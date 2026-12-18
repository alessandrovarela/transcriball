"""Offline audio conditioning; no language or reference input."""
import numpy as np

RATE = 16000

def local_gain(samples, block_seconds=1.0, target_rms=0.04, maximum_gain=100.0):
    """Offline bounded gain with interpolation; no language/reference input.

    Uses future samples and can amplify noise; not a production AGC.
    Digital silence stays zero. No attenuation of already loud audio.
    """
    x=np.asarray(samples,dtype=np.float32)
    if not len(x):return x.copy()
    size=round(block_seconds*RATE)
    centers=[]; gains=[]
    for start in range(0,len(x),size):
        block=x[start:start+size]
        rms=float(np.sqrt(np.mean(block.astype(np.float64)**2)))
        gain=min(maximum_gain,max(1.0,target_rms/max(rms,1e-5)))
        if rms<1e-5:gain=1.0
        centers.append(start+(len(block)-1)/2);gains.append(gain)
    y=x*np.interp(np.arange(len(x)),centers,gains)
    # Pointwise bound prevents clipping but is not a validated audio limiter.
    return np.clip(y,-0.95,0.95).astype(np.float32)
