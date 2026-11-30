#!/usr/bin/env python3
"""Join single-speaker 16 kHz mono 16-bit WAVs into one alternating call.

Usage: make_two_speaker_call.py OUT.wav IN1.wav IN2.wav [IN3.wav ...]
Each input becomes one "turn", separated by a short silence. Inputs must
already be 16 kHz mono 16-bit (afconvert -f WAVE -d LEI16 --samplerate 16000
produces exactly that from `say` output).
"""
import sys
import wave

RATE = 16000
GAP_SECONDS = 0.5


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
    if len(sys.argv) < 4:
        raise SystemExit("usage: make_two_speaker_call.py OUT.wav IN1.wav IN2.wav [IN3.wav ...]")
    out_path = sys.argv[1]
    gap = b"\x00" * int(RATE * GAP_SECONDS) * 2
    parts = [read_wav(p) for p in sys.argv[2:]]
    payload = gap.join(parts)
    with wave.open(out_path, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(RATE)
        w.writeframes(payload)
    seconds = len(payload) / 2 / RATE
    print(f"wrote {out_path}: {len(parts)} turns, {seconds:.1f}s")


if __name__ == "__main__":
    main()
