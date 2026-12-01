#!/bin/bash
# CedarNotes one-time setup for per-speaker labels ("who said what").
# Everything here is free and open source; nothing is sent anywhere.
#
# Installs into ~/Library/Application Support/CedarNotes/diarization:
#   venv/    a private Python environment (no system/Homebrew Python changes,
#            no PEP 668 conflicts)
#   models/  the two ONNX model files diarize.py needs
set -euo pipefail

BASE="$HOME/Library/Application Support/CedarNotes/diarization"
MODEL_DIR="$BASE/models"
VENV="$BASE/venv"
mkdir -p "$MODEL_DIR"

PYBIN="$(command -v python3)"
[ -x /usr/bin/python3 ] && PYBIN=/usr/bin/python3
echo "==> Using $PYBIN"

if [ ! -x "$VENV/bin/python3" ]; then
    echo "==> Creating CedarNotes' private Python environment"
    "$PYBIN" -m venv "$VENV"
fi
echo "==> Installing sherpa-onnx (open source, Apache-2.0)"
"$VENV/bin/pip" install --quiet --upgrade sherpa-onnx numpy

# Segmentation model (who is speaking when) from k2-fsa's speaker-segmentation-models release
if [ ! -f "$MODEL_DIR/segmentation.onnx" ]; then
    echo "==> Downloading segmentation model (free, no account)"
    TMP="$(mktemp -d)"
    curl -fL --retry 5 --retry-all-errors --retry-delay 4 "https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-segmentation-models/sherpa-onnx-pyannote-segmentation-3-0.tar.bz2" -o "$TMP/seg.tar.bz2"
    tar -xjf "$TMP/seg.tar.bz2" -C "$TMP"
    SEG_ONNX="$(find "$TMP" -name 'model.onnx' -path '*pyannote*' | head -1)"
    [ -n "$SEG_ONNX" ] || SEG_ONNX="$(find "$TMP" -name '*.onnx' | head -1)"
    cp "$SEG_ONNX" "$MODEL_DIR/segmentation.onnx"
    rm -rf "$TMP"
fi

# Embedding model (tells voices apart), English, from the speaker-recongition-models release
# (release tag's typo is intentional; that is its real name)
if [ ! -f "$MODEL_DIR/embedding.onnx" ]; then
    echo "==> Downloading embedding model (free, no account)"
    curl -fL --retry 5 --retry-all-errors --retry-delay 4 "https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/3dspeaker_speech_eres2net_sv_en_voxceleb_16k.onnx" -o "$MODEL_DIR/embedding.onnx"
fi

echo "==> Done. CedarNotes will now split speakers after each meeting."
