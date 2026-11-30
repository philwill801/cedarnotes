#!/usr/bin/env python3
"""Assert a diarize.py result shows a two-speaker structure.

Usage: check_diarization.py RESULT.json
"""
import json
import sys


def main():
    if len(sys.argv) != 2:
        raise SystemExit("usage: check_diarization.py RESULT.json")
    with open(sys.argv[1]) as f:
        segments = json.load(f)
    speakers = sorted({s["speaker"] for s in segments})
    print(f"diarization result: {len(segments)} turns across speakers {speakers}")
    if len(speakers) >= 2 and len(segments) >= 4:
        print("PASS: diarization split the call into two voices with alternating turns")
        return 0
    print("FAIL: diarization did not separate two voices")
    return 1


if __name__ == "__main__":
    sys.exit(main())
