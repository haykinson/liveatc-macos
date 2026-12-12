#!/usr/bin/env bash
# Convert jacktol/whisper-large-v3-finetuned-for-ATC to Apple CoreML format for LiveATC
set -e

MODEL_NAME="${MODEL_NAME:-jacktol/whisper-large-v3-finetuned-for-ATC}"
DEFAULT_OUTPUT="${DEFAULT_OUTPUT:-$HOME/Models/whisper-large-v3-atc-coreml}"
OUTPUT_DIR="${1:-$DEFAULT_OUTPUT}"

echo "======================================================================"
echo " LiveATC - CoreML Converter for ATC Fine-Tuned Whisper Model"
echo " Source Model: $MODEL_NAME"
echo " Output Path:  $OUTPUT_DIR"
echo "======================================================================"

mkdir -p "$OUTPUT_DIR"

VENV_DIR="/tmp/whisperkit-convert-env"

if command -v uv >/dev/null 2>&1; then
    echo "-> Using 'uv' python environment..."
    uv venv --python 3.10 "$VENV_DIR"
    source "$VENV_DIR/bin/activate"
    uv pip install --upgrade pip
    uv pip install "scipy==1.14.1" "scikit-learn<=1.5.1"
    uv pip install git+https://github.com/argmaxinc/whisperkittools.git
else
    echo "-> Using system python3 virtualenv..."
    python3 -m venv "$VENV_DIR"
    source "$VENV_DIR/bin/activate"
    pip install --upgrade pip
    pip install "scipy==1.14.1" "scikit-learn<=1.5.1"
    pip install git+https://github.com/argmaxinc/whisperkittools.git
fi

echo "-> Tracing PyTorch weights and compiling Apple Silicon Neural Engine (ANE) graphs..."
echo "-> Note: Requires ~6GB Hugging Face download and several minutes for CoreML graph compilation."

whisperkit-generate-model \
    --model-version "$MODEL_NAME" \
    --output-dir "$OUTPUT_DIR"

echo "======================================================================"
echo " Conversion Completed Successfully!"
echo " Compiled CoreML model directory:"
echo "   $OUTPUT_DIR"
echo ""
echo " To load into LiveATC:"
echo " 1. Open LiveATC"
echo " 2. Click 'Scrollback' under the radio (or 'Live Transcripts' in the sidebar)"
echo " 3. Click 'Model' -> Select 'Custom ATC Model (CoreML Folder)'"
echo " 4. Click 'Browse...' and choose: $OUTPUT_DIR"
echo "======================================================================"
