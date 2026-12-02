#!/usr/bin/env python3
"""Join 16 kHz mono 16-bit WAVs with an explicit pause between them.

Usage: concat_with_pause.py OUT.wav PAUSE_SECONDS IN1.wav IN2.wav [IN3.wav ...]

Used to build speech fixtures whose utterances are separated by a real
silence, so timestamped segmentation (which splits on pauses) is exercised:
a single continuous sentence legitimately yields one row at t=0 and can never
prove timestamps are audio-anchored.
"""
import sys
import wave

RATE = 16000


def read_wav(path):
    with wave.open(path, "rb") as w:
        channels = w.getnchannels()
        rate = w.getframerate()
        width = w.getsampwidth()
        if rate != RATE or channels != 1 or width != 2:
            raise SystemExit(
                f"{path}: need {RATE} Hz mono 16-bit, got {rate} Hz, {channels} ch, {width * 8}-bit"
            )
        return w.readframes(w.getnframes())


def main():
    if len(sys.argv) < 5:
        raise SystemExit("usage: concat_with_pause.py OUT.wav PAUSE_SECONDS IN1.wav IN2.wav [IN3.wav ...]")
    out_path = sys.argv[1]
    pause_seconds = float(sys.argv[2])
    gap = b"\x00" * int(RATE * pause_seconds) * 2
    parts = [read_wav(p) for p in sys.argv[3:]]
    payload = gap.join(parts)
    with wave.open(out_path, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(RATE)
        w.writeframes(payload)
    seconds = len(payload) / 2 / RATE
    print(f"wrote {out_path}: {len(parts)} parts, {pause_seconds}s pauses, {seconds:.1f}s total")


if __name__ == "__main__":
    main()
