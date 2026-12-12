"""Synthetic US set (no real labeled US audio exists yet): macOS TTS voices -> radio band-pass + noise + 16 kbps MP3 -> 16 kHz WAV.
Writes data/synth_us.jsonl with fields text, facility, region (for context prompts)."""
import json, random, subprocess, tempfile
from pathlib import Path
import numpy as np, soundfile as sf
from scipy.signal import butter, sosfiltfilt
random.seed(7)
OUT = Path(__file__).resolve().parent / "data" / "synth_us"
VOICES = ["Eddy (English (US))", "Flo (English (US))", "Reed (English (US))", "Rocko (English (US))",
          "Samantha", "Sandy (English (US))", "Shelley (English (US))", "Grandpa (English (US))"]
REG = {"socal": ["hawthorne", "torrance", "santa monica", "van nuys", "burbank", "long beach", "camarillo", "fullerton", "el monte", "whiteman", "chino", "riverside", "palomar", "gillespie"],
       "norcal": ["oakland", "hayward", "livermore", "concord", "palo alto", "san carlos", "reid hillview", "napa"],
       "ny": ["teterboro", "republic", "islip", "westchester", "kennedy", "la guardia", "morristown", "caldwell"]}
ICAO = {"hawthorne":"KHHR","torrance":"KTOA","santa monica":"KSMO","van nuys":"KVNY","burbank":"KBUR","long beach":"KLGB","camarillo":"KCMA","fullerton":"KFUL","el monte":"KEMT","whiteman":"KWHP","chino":"KCNO","riverside":"KRAL","palomar":"KCRQ","gillespie":"KSEE","oakland":"KOAK","hayward":"KHWD","livermore":"KLVK","concord":"KCCR","palo alto":"KPAO","san carlos":"KSQL","reid hillview":"KRHV","napa":"KAPC","teterboro":"KTEB","republic":"KFRG","islip":"KISP","westchester":"KHPN","kennedy":"KJFK","la guardia":"KLGA","morristown":"KMMU","caldwell":"KCDW"}
D = "zero one two three four five six seven eight niner".split()
L = "alpha bravo charlie delta echo foxtrot golf hotel india juliett kilo lima mike november oscar papa quebec romeo sierra tango uniform victor whiskey xray yankee zulu".split()
def dig(n, k): return " ".join(D[int(c)] for c in str(n).zfill(k))
def tail(): return f"{random.choice(['cessna','skyhawk','cirrus','piper','bonanza','november'])} {dig(random.randint(1,9),1)} {dig(random.randint(0,99),2)} {random.choice(L)} {random.choice(L)}"
OUT.mkdir(parents=True, exist_ok=True)
rows = []
k = 0
for region, facs in REG.items():
    for fac in facs:
        rwy = dig(random.choice([7, 12, 25, 28, 30, 33, 1, 19]), 2)
        t = tail()
        temps = [
            f"{fac} tower {t} holding short runway {rwy} ready for departure",
            f"{t} {fac} tower runway {rwy} cleared to land wind {dig(random.randint(0,35)*10,3)} at {dig(random.randint(3,15),1) if random.random()<.5 else dig(random.randint(10,19),2)}",
            f"{fac} ground {t} at the fuel island with information {random.choice(L)} request taxi",
            f"{fac} airport information {random.choice(L)} {dig(random.randint(0,23),2)} {dig(random.choice([15,35,45,53,55]),2)} zulu wind {dig(random.randint(0,35)*10,3)} at {dig(random.randint(3,9),1)} visibility one zero sky clear temperature {dig(random.randint(5,30),2)} dew point {dig(random.randint(0,15),2)} altimeter {'two niner' if random.random()<.5 else 'three zero'} {dig(random.randint(0,99),2)}",
        ]
        for text in temps:
            voice = VOICES[k % len(VOICES)]; k += 1
            with tempfile.TemporaryDirectory() as td:
                aiff = Path(td) / "a.aiff"; mp3 = Path(td) / "a.mp3"
                rate = random.choice([190, 210, 230, 250])
                subprocess.run(["say", "-v", voice, "-r", str(rate), "-o", str(aiff), text], check=True)
                raw = subprocess.run(["ffmpeg", "-loglevel", "error", "-i", str(aiff), "-ac", "1", "-ar", "16000", "-f", "f32le", "-"], capture_output=True, check=True).stdout
                x = np.frombuffer(raw, dtype=np.float32).copy()
                x = sosfiltfilt(butter(4, [300, 3000], "bandpass", fs=16000, output="sos"), x)
                x = x / (np.max(np.abs(x)) + 1e-9) * 0.5
                p = np.mean(x ** 2); snr = random.uniform(8, 18)
                x = x + np.random.default_rng(k).normal(0, np.sqrt(p / 10 ** (snr / 10)), len(x))
                x = np.concatenate([np.zeros(4000), x, np.zeros(4000)]).astype(np.float32)
                sf.write(Path(td) / "n.wav", x, 16000)
                subprocess.run(["ffmpeg", "-loglevel", "error", "-y", "-i", str(Path(td) / "n.wav"), "-b:a", "16k", "-ac", "1", str(mp3)], check=True)
                wav = OUT / f"synth-{k:03d}.wav"
                subprocess.run(["ffmpeg", "-loglevel", "error", "-y", "-i", str(mp3), "-ac", "1", "-ar", "16000", str(wav)], check=True)
            d = sf.info(str(wav)).duration
            rows.append(dict(id=f"synth-{k:03d}", audio=str(wav), text=text.upper(), dataset="synth_us", duration=round(d, 2), facility=fac, region=region, airport=ICAO[fac]))
(OUT.parent / "synth_us.jsonl").write_text("".join(json.dumps(r) + "\n" for r in rows))
print(len(rows))
