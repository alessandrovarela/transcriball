from dataclasses import dataclass
import re
import numpy as np

RATE = 16000

@dataclass(frozen=True)
class Interval:
    start: int
    end: int

def validate_intervals(intervals, sample_count):
    previous_end = 0
    for interval in intervals:
        if not (previous_end <= interval.start < interval.end <= sample_count):
            raise ValueError('Invalid/overlapping speech intervals')
        previous_end = interval.end

class SpeechSegmenter:
    def __init__(self):
        from silero_vad import load_silero_vad
        self.model = load_silero_vad(onnx=False)

    def detect(self, samples, silence_ms=300, maximum_seconds=8):
        import torch
        from silero_vad import get_speech_timestamps
        # This API resets Silero state at each independent recording.
        timestamps = get_speech_timestamps(
            torch.from_numpy(np.ascontiguousarray(samples, dtype=np.float32)),
            self.model, sampling_rate=RATE, threshold=0.5,
            min_speech_duration_ms=250, min_silence_duration_ms=silence_ms,
            max_speech_duration_s=maximum_seconds, speech_pad_ms=150,
            return_seconds=False)
        intervals = [Interval(int(t['start']), int(t['end'])) for t in timestamps]
        validate_intervals(intervals, len(samples))
        return intervals

def trailing_uncovered_seconds(result, duration):
    """Model alignment heuristic, not acoustic proof of missing speech."""
    ends=[float(t.end) for s in result.sentences for t in s.tokens if re.search(r'\w',t.text)]
    return max(0.,duration-max(ends)) if ends else duration

def finalization_status(result,duration,bounded=True):
    """Only retry a short lexical tail, not an empty/mostly missing region.

    These are diagnostic thresholds, not probabilities or a diarizer.
    """
    gap=trailing_uncovered_seconds(result,duration)
    if gap<0.5:return 'complete',gap
    if bounded and (gap>3.0 or not any(re.search(r'\w',t.text) for s in result.sentences for t in s.tokens)):
        return 'unresolved',gap
    return 'retry',gap

def decode(model, samples, mode, segmenter):
    import mlx.core as mx
    from audio_conditioning import local_gain
    if mode != 'gain-finalize-safe300':
        raise ValueError(f'Unsupported mode {mode}')
    # Only the speech detector sees the gain adjustment.
    intervals = segmenter.detect(local_gain(samples), 600, 12)
    texts, tokens, finalizations, unresolved = [], [], [], []
    for interval in intervals:
        chunk = samples[interval.start:interval.end]
        duration = len(chunk) / RATE
        padded = False
        result = model.generate(mx.array(chunk), verbose=False)
        status, uncovered = finalization_status(result, duration)
        if status=='unresolved':
            unresolved.append({'start':interval.start/RATE,'end':interval.end/RATE,'uncoveredSeconds':uncovered,
                'reason':'large-gap-or-no-lexical-output'})
        if status=='retry':
            result=model.generate(mx.array(np.pad(chunk,(0,4800))),verbose=False)
            padded=True
            finalizations.append({'start':interval.start/RATE,'end':interval.end/RATE,'uncoveredSeconds':uncovered})
        texts.append(result.text.strip())
        for sentence in result.sentences:
            for token in sentence.tokens:
                start = float(token.start) + interval.start / RATE
                end = float(token.end) + interval.start / RATE
                if not (np.isfinite(start) and np.isfinite(end)):
                    raise ValueError('Non-finite model timestamp')
                if padded:
                    # Silence exists only in the model input, never on the source
                    # timeline. Retain output text (including possible hallucination)
                    # for honest scoring; clamp synthetic-padding times to the edge.
                    start=min(start,interval.end/RATE);end=min(end,interval.end/RATE)
                tokens.append({'text': token.text, 'start': start, 'end': end})
    mx.synchronize()
    return {'text': ' '.join(t for t in texts if t), 'tokens': tokens,'finalizations':finalizations,'unresolvedTails':unresolved,
        'intervals': [{'start': i.start / RATE, 'end': i.end / RATE} for i in intervals]}
