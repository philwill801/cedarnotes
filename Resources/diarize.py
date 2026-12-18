#!/usr/bin/env python3
"""CedarNotes speaker-splitting helper.

Splits the recorded call-audio (the "Others" channel) into per-speaker time
windows, fully on-device, using sherpa-onnx (open source, Apache-2.0).
No accounts, no cloud, no subscriptions.

Usage: diarize.py AUDIO_FILE OUT_JSON
Writes: [{"start": 12.4, "end": 18.9, "speaker": 1}, ...]
"""
import json
import sys


def main() -> int:
    if len(sys.argv) not in (3, 4):
        print("usage: diarize.py AUDIO_FILE OUT_JSON [VOICEPRINT_JSON]", file=sys.stderr)
        return 2
    audio_path, out_path = sys.argv[1], sys.argv[2]
    phone = len(sys.argv) == 4 and sys.argv[3] == "--phone"
    voice_path = sys.argv[3] if len(sys.argv) == 4 and not phone else None

    try:
        import sherpa_onnx
    except ImportError:
        print("sherpa-onnx is not installed. Run setup-diarization.sh.", file=sys.stderr)
        return 3

    import os
    here = os.path.dirname(os.path.abspath(__file__))
    candidates = [
        os.environ.get("CEDARNOTES_MODEL_DIR"),
        os.path.join(here, "models"),
        os.path.expanduser("~/Library/Application Support/CedarNotes/diarization/models"),
    ]
    model_dir = next(
        (
            d
            for d in candidates
            if d
            and os.path.exists(os.path.join(d, "segmentation.onnx"))
            and os.path.exists(os.path.join(d, "embedding.onnx"))
        ),
        None,
    )
    if model_dir is None:
        print("Model files missing. Run setup-diarization.sh.", file=sys.stderr)
        return 4
    segmentation = os.path.join(model_dir, "segmentation.onnx")
    embedding = os.path.join(model_dir, "embedding.onnx")

    # sherpa-onnx >= 1.11 names these OfflineSpeakerDiarization*; older
    # versions used SpeakerDiarization*. Support both.
    DiarConfig = getattr(sherpa_onnx, "OfflineSpeakerDiarizationConfig", None) or sherpa_onnx.SpeakerDiarizationConfig
    Diar = getattr(sherpa_onnx, "OfflineSpeakerDiarization", None) or sherpa_onnx.SpeakerDiarization

    config = DiarConfig(
        segmentation=sherpa_onnx.OfflineSpeakerSegmentationModelConfig(
            pyannote=sherpa_onnx.OfflineSpeakerSegmentationPyannoteModelConfig(model=segmentation),
        ),
        embedding=sherpa_onnx.SpeakerEmbeddingExtractorConfig(model=embedding),
        clustering=sherpa_onnx.FastClusteringConfig(num_clusters=-1, threshold=0.5),
        min_duration_on=0.3,
        min_duration_off=0.5,
    )
    if not config.validate():
        print("Invalid diarization config", file=sys.stderr)
        return 5

    sd = Diar(config)
    try:
        segments = run(sd, audio_path)
    except Exception as exc:  # noqa: BLE001
        print(f"Diarization failed: {exc}", file=sys.stderr)
        return 6

    out = [{"start": round(float(s.start), 3), "end": round(float(s.end), 3), "speaker": int(s.speaker)} for s in segments]
    result = out
    if phone:
        try:
            uncertain = phone_uncertainty(sherpa_onnx, embedding, audio_path, out)
        except Exception as exc:  # noqa: BLE001
            print(f"Speaker verification unavailable: {exc}", file=sys.stderr)
            return 7  # keep phone labels unknown rather than misstate confidence
        result = {"windows": out, "uncertain": uncertain}
    with open(out_path, "w", encoding="utf-8") as fh:
        json.dump(result, fh)
    if voice_path:
        try:
            write_voiceprints(sherpa_onnx, embedding, audio_path, out, voice_path)
        except Exception as exc:  # noqa: BLE001 - voiceprints are optional, never fail the split
            print(f"voiceprints skipped: {exc}", file=sys.stderr)
    return 0


def phone_uncertainty(sherpa_onnx, model, path, windows):
    """Return intervals to abstain; never promote another speaker or save embeddings."""
    import wave
    import numpy as np

    # The phone writer uses this exact format. Refuse unknown time mapping.
    with wave.open(path, "rb") as wav:
        if (wav.getframerate(), wav.getsampwidth(), wav.getnchannels()) != (16000, 2, 1):
            raise ValueError("unexpected phone WAV format")
        duration = wav.getnframes() / 16000
        samples = np.frombuffer(wav.readframes(wav.getnframes()), dtype="<i2").astype(np.float32) / 32768
    # Limit verification work on long recordings. The caller can cap input too.
    if duration > 1800:
        raise ValueError("recording is too long for the speaker verifier")
    identifiers = {w["speaker"] for w in windows}
    if len(identifiers) < 2:
        return []
    extractor = sherpa_onnx.SpeakerEmbeddingExtractor(
        sherpa_onnx.SpeakerEmbeddingExtractorConfig(model=model, num_threads=1)
    )

    def encode(a, b):
        a, b = max(0, a), min(duration, b)
        if b-a < .35:
            return None
        stream = extractor.create_stream()
        stream.accept_waveform(16000, samples[round(a*16000):round(b*16000)])
        stream.input_finished()
        if not extractor.is_ready(stream):
            return None
        vec = np.array(extractor.compute(stream))
        norm = np.linalg.norm(vec)
        return vec / norm if np.isfinite(norm) and norm > 0 else None

    anchors = {}
    for w in windows:
        a, b, k = w["start"], w["end"], w["speaker"]
        if not 2.2 <= b-a <= 4.6:
            continue
        lo, hi = a+.4, b-.4
        for other in windows:
            u, v = other["start"], other["end"]
            if other["speaker"] == k or min(hi,v) <= max(lo,u):
                continue
            if min(u,hi)-lo > hi-max(v,lo):
                hi = min(u,hi)
            else:
                lo = max(v,lo)
        if hi-lo >= 1.4:
            anchors.setdefault(k, []).append((hi-lo, a, b, lo, hi))
    anchors = {k: [(a,b,encode(lo,hi)) for _,a,b,lo,hi in sorted(v,reverse=True)[:8]] for k,v in anchors.items()}
    uncertain = []
    for w in windows if len(anchors) >= 2 else []:
        a, b, k = w["start"], w["end"], w["speaker"]
        # Verify against separate inferred anchors, never including the probe window itself.
        if not .35 < b-a <= 6.5 or k not in anchors:
            continue
        for frame in range(int(np.ceil(a/.25)), int(np.floor(b/.25))):
            start, end = frame*.25, (frame+1)*.25
            center = (start+end)/2
            lo, hi = max(a, center-.46), min(b, center+.46)
            if any(o["speaker"] != k and min(hi,o["end"])-max(lo,o["start"])>.035 for o in windows):
                continue
            embed = encode(lo,hi)
            if embed is None:
                continue
            scores = {}
            for j,refs in anchors.items():
                votes = [float(embed @ v) for p,q,v in refs if v is not None and (j!=k or (p,q)!=(a,b))]
                scores[j] = float(np.median(votes)) if votes else -2
            alternative = max((s for j,s in scores.items() if j!=k), default=-2)
            if scores[k]>-1 and alternative>=.4 and alternative-scores[k]>=.15:
                uncertain.append({"start": start, "end": end})
    # Merged turns sometimes have no trustworthy anchor for the other voice.
    # Identify substantial speech islands inside long windows independently of
    # the anchor check, and abstain only when the others support one another.
    block = 320
    n = (len(samples) // block) * block
    if not n:
        return uncertain
    energy = np.sqrt((samples[:n].reshape(-1, block) ** 2).mean(axis=1))
    energy = np.median(np.lib.stride_tricks.sliding_window_view(np.pad(energy, 2), 5), axis=1)
    speech = energy > max(.004, np.percentile(energy, 12) * 1.4)
    edges = np.flatnonzero(np.diff(np.r_[False, speech, False])) * .02
    islands = []
    for a, b in zip(edges[::2], edges[1::2]):
        if islands and a - islands[-1][1] < .20:
            islands[-1] = (islands[-1][0], b)
        else:
            islands.append((a, b))
    islands = [(a, b) for a, b in islands if b - a >= 1.05]

    for w in windows:
        a, b, k = w["start"], w["end"], w["speaker"]
        if not 7 <= b - a <= 60:
            continue
        local = []
        for x, y in islands:
            x, y = max(a, x), min(b, y)
            if y - x < 1.05:
                continue
            if any(o["speaker"] != k and min(y, o["end"]) - max(x, o["start"]) > .20 for o in windows):
                continue
            v = encode(x + .10, y - .10)
            if v is not None:
                local.append((x, y, v))
        if len(local) < 3:
            continue
        matrix = np.stack([v for _, _, v in local])
        similarity = matrix @ matrix.T
        for i, (x, y, _) in enumerate(local):
            if (np.delete(similarity[i], i) < .40).all():
                others = np.delete(np.delete(similarity, i, axis=0), i, axis=1)
                if (others[np.triu_indices(len(others), 1)] >= .65).any():
                    uncertain.append({"start": x, "end": y})

    # A channel or pitch change can make the clusterer split one voice into a
    # second ID. Abstain on the shorter side only when the two IDs are highly
    # similar across whole windows; do not use this to promote a new label.
    encoded_windows = []
    for w in windows:
        a, b = w["start"], w["end"]
        if b - a < 1.0:
            continue
        v = encode(a + .08, b - .08)
        if v is not None:
            encoded_windows.append((w, v))
    by_speaker = {}
    for w, v in encoded_windows:
        by_speaker.setdefault(w["speaker"], []).append((w, v))
    speakers = sorted(by_speaker)
    for i, first in enumerate(speakers):
        for second in speakers[i+1:]:
            first_items = by_speaker[first]
            second_items = by_speaker[second]
            similarities = [a @ b for _, a in first_items for _, b in second_items]
            if not similarities:
                continue
            median_similarity = float(np.median(similarities))
            max_similarity = float(np.max(similarities))
            if not (median_similarity >= .50 and max_similarity >= .70):
                continue
            first_duration = sum(w["end"] - w["start"] for w, _ in first_items)
            second_duration = sum(w["end"] - w["start"] for w, _ in second_items)
            if min(first_duration, second_duration) < 1.5:
                continue
            if abs(first_duration - second_duration) < .25:
                secondary = first if min(w["start"] for w, _ in first_items) > min(w["start"] for w, _ in second_items) else second
            else:
                secondary = first if first_duration < second_duration else second
            for w, _ in by_speaker[secondary]:
                uncertain.append({"start": float(w["start"]), "end": float(w["end"])})
    return uncertain



def write_voiceprints(sherpa_onnx, embedding_model, audio_path, windows, voice_path):
    """One averaged voice embedding per speaker, from up to 30 s of their longest turns."""
    import wave

    import numpy as np

    with wave.open(audio_path, "rb") as w:
        rate = w.getframerate()
        samples = np.frombuffer(w.readframes(w.getnframes()), dtype=np.int16).astype(np.float32) / 32768.0
    if rate != 16000:
        n_out = int(round(len(samples) * 16000.0 / rate))
        samples = np.interp(np.linspace(0, len(samples) - 1, n_out), np.arange(len(samples)), samples).astype(np.float32)
    ext = sherpa_onnx.SpeakerEmbeddingExtractor(sherpa_onnx.SpeakerEmbeddingExtractorConfig(model=embedding_model))
    result = {}
    for spk in sorted({w["speaker"] for w in windows}):
        turns = sorted((w for w in windows if w["speaker"] == spk), key=lambda w: w["start"] - w["end"])
        parts, total = [], 0.0
        for t in turns:
            if t["end"] - t["start"] < 1.0:
                continue
            parts.append(samples[int(t["start"] * 16000):int(t["end"] * 16000)])
            total += t["end"] - t["start"]
            if total >= 30:
                break
        if total < 3:
            continue
        stream = ext.create_stream()
        stream.accept_waveform(sample_rate=16000, waveform=np.concatenate(parts))
        stream.input_finished()
        result[str(spk + 1)] = [float(x) for x in ext.compute(stream)]
    with open(voice_path, "w", encoding="utf-8") as fh:
        json.dump(result, fh)


def run(sd, audio_path):
    """Run diarization, tolerating sherpa-onnx API differences across versions."""
    if hasattr(sd, "process_file"):
        result = sd.process_file(audio_path)
        return to_segments(result)

    import wave

    import numpy as np

    with wave.open(audio_path, "rb") as w:
        rate = w.getframerate()
        frames = w.readframes(w.getnframes())
        samples = np.frombuffer(frames, dtype=np.int16).astype(np.float32) / 32768.0

    target_rate = getattr(sd, "sample_rate", 16000)
    if target_rate and rate != target_rate:
        # Linear resample (speech-band, good enough for diarization).
        n_out = int(round(len(samples) * float(target_rate) / float(rate)))
        samples = np.interp(
            np.linspace(0, len(samples) - 1, n_out),
            np.arange(len(samples)),
            samples,
        ).astype(np.float32)

    result = sd.process(samples)
    return to_segments(result)


def to_segments(result):
    """Normalize every known result shape to a list of segment objects."""
    if isinstance(result, (list, tuple)):
        return list(result)
    for attr in ("segments", "sort_by_start_time"):
        value = getattr(result, attr, None)
        if value is None:
            continue
        value = value() if callable(value) else value
        if isinstance(value, (list, tuple)):
            return list(value)
    return list(result)


if __name__ == "__main__":
    sys.exit(main())
