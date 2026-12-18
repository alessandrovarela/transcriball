"""Parakeet worker. JSONL control messages, bounded WAV input."""
import argparse
import contextlib
import hashlib
import json
from math import gcd
from pathlib import Path
import sys
import time

# Both development and bundled workers run with python -I -B.
sys.path.insert(0, str(Path(__file__).resolve().parent))
MODEL_ROOT = Path(__file__).resolve().parents[1] / 'models'

PROTOCOL = 1
MODE = 'gain-finalize-safe300'
MAX_SECONDS = 60
MAX_MESSAGE = 16384


def validate_request(request, audio_root):
    if not isinstance(request, dict) or request.get('protocol') != PROTOCOL:
        raise ValueError('Unsupported protocol')
    if set(request) != {'protocol', 'type', 'id', 'source', 'audio'}:
        raise ValueError('Unexpected request fields')
    if request['type'] != 'transcribe':
        raise ValueError('Expected transcribe')
    if not isinstance(request['id'], str) or not 1 <= len(request['id']) <= 128:
        raise ValueError('Invalid request ID')
    if request['source'] not in ('system', 'microphone', 'replay'):
        raise ValueError('Invalid source (source is not speaker identity)')
    path = Path(request['audio']).resolve(strict=True)
    if not path.is_relative_to(audio_root.resolve()) or path.suffix.lower() != '.wav':
        raise ValueError('Audio outside allowed WAV directory')
    return path


def read_audio(path):
    import numpy as np
    import soundfile as sf
    from scipy.signal import resample_poly
    info = sf.info(path)
    if info.channels != 1 or not 8000 <= info.samplerate <= 96000 or not 0 < info.duration <= MAX_SECONDS:
        raise ValueError('Expected mono WAV, 8–96 kHz, at most 60 seconds')
    samples, rate = sf.read(path, dtype='float32')
    if not np.isfinite(samples).all():
        raise ValueError('Non-finite samples')
    if rate != 16000:
        divisor = gcd(rate, 16000)
        samples = resample_poly(samples, 16000 // divisor, rate // divisor).astype(np.float32)
    return samples, info


def emit(message):
    print(json.dumps({'protocol': PROTOCOL, **message}, ensure_ascii=False, allow_nan=False), flush=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--audio-root', type=Path, required=True)
    parser.add_argument('--models-directory', type=Path)
    args = parser.parse_args()
    started = time.perf_counter()
    from model_store import locate
    try:
        manifest, model_path = locate(MODEL_ROOT / 'manifest.json', args.models_directory)
    except (OSError, ValueError, KeyError, TypeError):
        emit({'type': 'error', 'code': 'invalid-model', 'message': 'Parakeet model unavailable'})
        return 2
    # Native/library progress must never corrupt the JSONL stream.
    with contextlib.redirect_stdout(sys.stderr):
        import mlx.core as mx
        from mlx_audio.stt.utils import load_model
        from segmentation import SpeechSegmenter, decode
        # The shared directory is named after a revision, not an MLX architecture.
        model = load_model(model_path, model_type="parakeet")
        segmenter = SpeechSegmenter()
        mx.synchronize()
    emit({'type': 'ready', 'engine': manifest['repository'], 'revision': manifest['revision'],
          'mode': MODE, 'loadSeconds': time.perf_counter() - started,
          'maxAudioSeconds': MAX_SECONDS, 'diarization': False, 'streaming': False})
    while True:
        line = sys.stdin.buffer.readline(MAX_MESSAGE + 1)
        if not line:
            break
        if len(line) > MAX_MESSAGE:
            emit({'type': 'error', 'id': None, 'code': 'protocol', 'message': 'Request too large'})
            return 2
        request = None
        try:
            request = json.loads(line)
            if request == {'protocol': PROTOCOL, 'type': 'shutdown'}:
                emit({'type': 'bye'})
                break
            path = validate_request(request, args.audio_root)
            started = time.perf_counter()
            with contextlib.redirect_stdout(sys.stderr):
                samples, info = read_audio(path)
                mx.reset_peak_memory()
                decoded = decode(model, samples, MODE, segmenter)
            elapsed = time.perf_counter() - started
            emit({'type': 'result', 'id': request['id'], 'source': request['source'],
                  'audioSHA256': hashlib.sha256(path.read_bytes()).hexdigest(),
                  'pcm16kSHA256': hashlib.sha256(samples.astype('<f4').tobytes()).hexdigest(),
                  'audioSeconds': info.duration, 'inputRate': info.samplerate,
                  'processingSeconds': elapsed, 'rtf': elapsed / info.duration,
                  'mlxPeakBytes': mx.get_peak_memory(), **decoded})
        except Exception as exc:
            emit({'type': 'error', 'id': request.get('id') if isinstance(request, dict) else None,
                  'code': 'inference', 'message': str(exc)})
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
