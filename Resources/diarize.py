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
    voice_path = sys.argv[3] if len(sys.argv) == 4 else None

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
    with open(out_path, "w", encoding="utf-8") as fh:
        json.dump(out, fh)
    if voice_path:
        try:
            write_voiceprints(sherpa_onnx, embedding, audio_path, out, voice_path)
        except Exception as exc:  # noqa: BLE001 - voiceprints are optional, never fail the split
            print(f"voiceprints skipped: {exc}", file=sys.stderr)
    return 0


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
