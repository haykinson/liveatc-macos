# ATC speech recognition benchmark

Measures how well each recognizer transcribes ATC radio, using the app's own
WhisperKit code path and Python runners for candidates (Parakeet, other Whisper
fine-tunes, Moonshine...). The app now ships a single model, the medium.en ATC
fine-tune, chosen from these results (`results/results.md`).

## Quick start (on the Mac)

```bash
cd bench
python3 -m venv .venv && source .venv/bin/activate
pip install -r requirements.txt          # brew install ffmpeg for --codec-sim / US set
python prepare_data.py --out data --codec-sim
./run_baseline.sh atcasr                 # builds LiveATC.app if needed
cat results/results.md
```

## Pieces

| file | what it does |
|---|---|
| `prepare_data.py` | downloads public labeled ATC test sets, writes 16 kHz WAV + `data/<set>.jsonl` |
| `make_synth_us.py` | synthetic US set (macOS TTS through a radio/MP3 chain) for US phraseology and airport names; see `results/context.md` |
| `make_us_set.py` | cuts transmissions out of your own LiveATC recordings for hand-labeling (US set) |
| `run_python.py` | runs a Python engine over a manifest -> `hyps/<set>/<name>.jsonl` |
| `LiveATC --benchmark` | runs the app's WhisperKit path with its exact settings (`--model medium` = the app's model, or `--model <CoreML folder>` for any other WhisperKit conversion), plus self-contained Apple Speech engines kept only for comparison (`Sources/LiveATC/Services/BenchmarkRunner.swift`) |
| `LiveATC --benchmark --replay feed.wav --airport KJFK --out conv.txt` | replays a recorded feed (16 kHz WAV, e.g. `ffmpeg -i rec.mp3 -ar 16000 -ac 1 feed.wav`) through the live path: segmentation per transmission, Whisper, controller/pilot labels. `--reuse conv.txt` re-labels without Whisper |
| `run_app.sh` | launches one `--benchmark` run through `open` (direct launch aborts on the speech-permission check) |
| `score.py` | WER + number accuracy + callsign accuracy + real-time factor -> `results/results.md` |
| `atcbench/normalize.py` | ATC-aware normalization (digits, ICAO alphabet, FL350, 121.5, 28R...) |

## Metrics

* **WER** after normalization. Every number is compared one digit per token, so
  "FL350", "flight level three five zero" and "flight level 350" all match, and
  "three thousand five hundred" equals "3,500".
* **Numbers right**: share of reference digit runs (frequencies, headings,
  altitudes, squawks, callsign numbers) reproduced exactly. Often matters more than WER.
* **Callsigns right**: share of callsigns (telephony word or registration letters
  plus digits/letters) reproduced exactly.
* **Empty outputs**: clips with speech where the engine returned nothing (the
  app's hallucination filter and no-speech threshold can cause these).
* **RTF**: compute time / audio time on this Mac (lower is faster; must be well
  under 1 for live use with two radios).

## Test sets and caveats

* `atcasr` - `jacktol/ATC-ASR-Dataset` test split (UWB-ATCC + ATCO2). Held out from
  the jacktol Whisper and qenneth Parakeet ATC fine-tunes, so it is the fair
  European set for them.
* `atco2` - ATCO2 1 h corpus. Real VHF, but was in the training data of the ATC
  fine-tunes above: only fair for general-purpose models.
* `uwb` - UWB-ATCC test split.
* `*_mp3` - the same clips round-tripped through 16 kbps mono MP3 like LiveATC streams.
* **US gap**: all public labeled sets are European (Czech/Swiss/Australian ATC).
  LiveATC is mostly US, with different phraseology, accents and speech rate, and
  European-trained models degrade badly there. Build a US set with
  `make_us_set.py` (about 150 clips, roughly an hour of correcting drafts) before
  making final decisions.
