#!/usr/bin/env bash
# Convert jacktol/whisper-large-v3-finetuned-for-ATC to CoreML and publish to Hugging Face
set -e

if [ -z "$1" ]; then
    echo "Usage: ./scripts/publish_atc_model_to_hf.sh <hf-username/repo-name> [optional_local_model_dir]"
    echo "Example: ./scripts/publish_atc_model_to_hf.sh myusername/whisper-large-v3-atc-coreml"
    exit 1
fi

REPO_ID="$1"
LOCAL_DIR="${2:-$HOME/Models/whisper-large-v3-atc-coreml}"
MODEL_SOURCE="jacktol/whisper-large-v3-finetuned-for-ATC"

echo "======================================================================"
echo " LiveATC - CoreML Converter & Hugging Face Publisher"
echo " Source Model:      $MODEL_SOURCE"
echo " Local Directory:   $LOCAL_DIR"
echo " Destination Repo:  https://huggingface.co/$REPO_ID"
echo "======================================================================"

VENV_DIR="/tmp/whisperkit-convert-env"

# 1. Setup Python Environment
if command -v uv >/dev/null 2>&1; then
    echo "-> Setting up environment with uv..."
    uv venv --python 3.10 "$VENV_DIR"
    source "$VENV_DIR/bin/activate"
    uv pip install --upgrade pip
    uv pip install "scipy==1.14.1" "scikit-learn<=1.5.1"
    uv pip install huggingface_hub
    uv pip install git+https://github.com/argmaxinc/whisperkittools.git
else
    echo "-> Setting up environment with python3..."
    python3 -m venv "$VENV_DIR"
    source "$VENV_DIR/bin/activate"
    pip install --upgrade pip
    pip install "scipy==1.14.1" "scikit-learn<=1.5.1"
    pip install huggingface_hub
    pip install git+https://github.com/argmaxinc/whisperkittools.git
fi

# 2. Check Hugging Face Authentication
echo "-> Checking Hugging Face authentication..."
if ! huggingface-cli whoami >/dev/null 2>&1; then
    echo "You are not logged in to Hugging Face."
    echo "Please log in with a write-permission token:"
    huggingface-cli login
fi

# 3. Convert Model (if not already converted)
if [ ! -f "$LOCAL_DIR/MelSpectrogram.mlmodelc" ] && [ ! -d "$LOCAL_DIR/MelSpectrogram.mlpackage" ]; then
    echo "-> Converting $MODEL_SOURCE to CoreML..."
    mkdir -p "$LOCAL_DIR"
    whisperkit-generate-model \
        --model-version "$MODEL_SOURCE" \
        --output-dir "$LOCAL_DIR"
else
    echo "-> Found existing converted model in $LOCAL_DIR, skipping conversion."
fi

# 4. Generate README for Hugging Face
README_FILE="$LOCAL_DIR/README.md"
if [ ! -f "$README_FILE" ]; then
    cat <<EOF > "$README_FILE"
---
language:
- en
license: mit
library_name: coreml
tags:
- coreml
- whisperkit
- apple-silicon
- neural-engine
- automatic-speech-recognition
- air-traffic-control
- atc
base_model: $MODEL_SOURCE
---

# Whisper Large v3 Fine-Tuned for ATC (CoreML / WhisperKit)

This repository contains Apple Silicon CoreML compiled models for **[$MODEL_SOURCE](https://huggingface.co/$MODEL_SOURCE)**, optimized for execution on Apple Neural Engine (ANE) and GPU using [WhisperKit](https://github.com/argmaxinc/WhisperKit).

## Model Details
- **Base Model**: [$MODEL_SOURCE](https://huggingface.co/$MODEL_SOURCE)
- **Architecture**: Whisper Large v3 (1.54B parameters)
- **Domain**: Air Traffic Control (ATC) aviation communications
- **Performance**: 6.5% Word Error Rate (WER) on the ATC ASR benchmark dataset

## Components Included
- \`MelSpectrogram.mlmodelc\` (Audio feature extractor)
- \`AudioEncoder.mlmodelc\` (Transformer encoder on Apple Neural Engine)
- \`TextDecoder.mlmodelc\` & \`TextDecoderContextPrefill.mlmodelc\` (Text decoder)
- Tokenizer files (\`vocab.json\`, \`tokenizer.json\`, etc.)

## Usage with WhisperKit (Swift)
\`\`\`swift
import WhisperKit

let whisperKit = try await WhisperKit(
    modelRepo: "$REPO_ID"
)

let results = try await whisperKit.transcribe(audioArray: pcm16kSamples)
print(results.map { \$0.text }.joined())
\`\`\`

## License
MIT (Inherited from the base model).
EOF
fi

# 5. Upload to Hugging Face
echo "-> Uploading CoreML model artifacts to Hugging Face: $REPO_ID..."
huggingface-cli upload "$REPO_ID" "$LOCAL_DIR" . --repo-type model

echo "======================================================================"
echo " Upload Complete!"
echo " Model is now publicly available at:"
echo "   https://huggingface.co/$REPO_ID"
echo "======================================================================"
