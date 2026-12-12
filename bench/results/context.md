# Giving the recognizer airport context (2026-12-12)

The app's model (jacktol whisper-medium.en ATC fine-tune) was trained only on European
radio. On US audio it substitutes European words: "Hawthorne tower" -> "Praha tower",
"altimeter" -> "lufthansa"/"cimber", "dew point" -> "two point", "zulu" -> "two".

What the app now does (`Sources/LiveATC/Services/ATCContext.swift`):

1. **Context prompt** for non-European feeds: the feed airport's spoken names, up to
   three neighbours, and one line of US phraseology, passed to WhisperKit as `promptTokens`.
   If a prompted decode of a clip longer than 1.5 s returns two words or fewer, the clip is
   decoded again without the prompt and the longer reading wins.
2. **Facility-name correction**: a misheard 1-3 word span right before tower / ground /
   clearance / radar / ... is replaced with the closest local name, and European names
   (praha, ruzyne, ...) there become the feed's own airport.

Benchmark: `LiveATC --benchmark --engine whisperkit --context on|prompt|correct|off`, with
the manifest's `airport` ICAO giving the context.

## Results

Synthetic US set (`make_synth_us.py`: 120 clips of macOS TTS voices, radio band-pass,
noise, 16 kbps MP3; 30 US airports; tower, ground and ATIS lines). Synthetic speech, so
treat the numbers as directional.

| app run | WER | numbers right | airport named right | ATIS time right | s / segment |
|---|---:|---:|---:|---:|---:|
| context off | 30.2% | 88.6% | 1 / 120 | 26 / 30 | 1.08 |
| context on | 19.1% | 92.3% | 86 / 120 | 30 / 30 | 2.41 |

The prompt costs latency because WhisperKit skips its prefill cache when a prompt is set
(RTF 0.14 -> 0.31, still well under real time).

European test set (atcasr_mp3, first 300 clips, HF transformers, same weights): a prompt
made no WER difference (7.3% -> 7.2-7.5%) and cost callsigns (85.6% -> ~82%), so European
feeds (ICAO E.../L...) get the name correction but no prompt.

Real US audio (VASAviation JFK clearance video, 84 segments, unlabeled): the prompt fixes
"canady/kenody/can any one departure" -> "kennedy one departure" and "kennedy clearance"
about a dozen times; it also caused a few new errors ("scandinavian" -> "kennedy",
"request clearance to geneva" -> "request to dme one").

## Tried and rejected

* Logit boosting of local phrases (prefix trie): no change at +1.5/+4, WER 37.5% at +4/+8.
* Callsigns and fix lists in the prompt: leaked into short, unclear transmissions.

## Next step that would help most

US training data (LDC ATC0, or a few hundred hand-corrected LiveATC clips via
`make_us_set.py`), and a real labeled US test set to replace the synthetic one.
