"""Scoring: corpus WER plus ATC-specific checks that matter more than WER for a
listener: did we get the numbers (frequencies, headings, altitudes, squawks)
and the callsigns right?"""
from __future__ import annotations

from dataclasses import dataclass, field

import jiwer

from .normalize import NATO_WORDS, normalize

# Telephony designators. Not exhaustive: covers what shows up in US LiveATC feeds
# and the European test corpora (ATCO2 is mostly LKPR/LKTB/LSGS/LSZH/YSSY).
AIRLINES = {
    "delta", "united", "american", "southwest", "alaska", "jetblue", "spirit",
    "frontier", "allegiant", "sun", "breeze", "moxy", "hawaiian", "canada", "rouge",
    "jazz", "westjet", "skywest", "endeavor", "envoy", "republic", "brickyard",
    "piedmont", "horizon", "compass", "mesa", "gojet", "lindbergh", "commutair",
    "fedex", "ups", "giant", "polar", "kalitta", "connie", "ameriflight", "amflight",
    "cactus", "shuttle", "speedbird", "dynasty", "shamrock", "springbok",
    "airfrance", "airfrans", "easyjet", "sunturk", "eurotrans", "germanwings", "sunexpress", "omanair", "twinjet", "jetstar", "rex", "lufthansa", "klm", "swiss", "austrian", "iberia", "scandinavian",
    "ryanair", "easy", "wizzair", "wizz", "aeroflot", "turkish", "emirates",
    "qatari", "etihad", "saudia", "qantas", "virgin", "singapore", "cathay",
    "korean", "asiana", "eva", "aeromexico", "volaris", "copa", "avianca",
    "csa", "oksair", "skytravel", "smartwings", "condor", "eurowings", "edelweiss",
    "brussels", "finnair", "nordic", "norshuttle", "transavia", "vueling",
    "tap", "alitalia", "itarrow", "aegean", "lot", "pobeda", "belavia",
    "baltic", "topswiss", "helvetic", "netjets", "fraction", "jetlink",
    "jet", "executive", "citation", "flexjet", "medevac", "lifeguard",
    "guard", "reach", "navy", "army", "coast", "cessna", "piper", "cirrus",
    "skyhawk", "bonanza", "baron", "king", "mooney", "diamond", "beech",
    "november", "oscar", "hotel",  # registration prefixes (N, OK-, HB-...)
}
DIGITS = set("0123456789")


@dataclass
class Score:
    n_utts: int = 0
    ref_words: int = 0
    errors: int = 0
    subs: int = 0
    dels: int = 0
    ins: int = 0
    num_total: int = 0
    num_hit: int = 0
    cs_total: int = 0
    cs_hit: int = 0
    empty_hyp_on_speech: int = 0
    audio_seconds: float = 0.0
    compute_seconds: float = 0.0
    per_utt: list = field(default_factory=list)

    @property
    def wer(self):
        return self.errors / self.ref_words if self.ref_words else float("nan")

    @property
    def number_acc(self):
        return self.num_hit / self.num_total if self.num_total else float("nan")

    @property
    def callsign_acc(self):
        return self.cs_hit / self.cs_total if self.cs_total else float("nan")

    @property
    def rtf(self):
        return self.compute_seconds / self.audio_seconds if self.audio_seconds else float("nan")


def digit_runs(tokens: list[str], min_len: int = 2) -> list[tuple[str, ...]]:
    """Maximal runs of digit tokens ("point" joins a frequency). Each run is one
    number a pilot would need: 1 2 0 point 5, 3 5 0 0, 2 7 0."""
    runs, cur = [], []
    for t in tokens:
        if t in DIGITS or (t == "point" and cur):
            cur.append(t)
        else:
            if cur and cur[-1] == "point":
                cur.pop()
            if len([c for c in cur if c in DIGITS]) >= min_len:
                runs.append(tuple(cur))
            cur = []
    if cur and cur[-1] == "point":
        cur.pop()
    if len([c for c in cur if c in DIGITS]) >= min_len:
        runs.append(tuple(cur))
    return runs


def callsigns(tokens: list[str]) -> list[tuple[str, ...]]:
    """Airline/registration word followed by >=1 digit and optional NATO letters,
    or >=3 NATO letters with digits mixed in (e.g. 'oscar kilo papa delta 1')."""
    out = []
    i = 0
    while i < len(tokens):
        t = tokens[i]
        if t in AIRLINES or t in NATO_WORDS:
            j = i + 1
            while j < len(tokens) and (tokens[j] in DIGITS or tokens[j] in NATO_WORDS):
                j += 1
            span = tokens[i:j]
            n_digits = sum(1 for x in span if x in DIGITS)
            n_letters = sum(1 for x in span if x in NATO_WORDS)
            if (t in AIRLINES and n_digits >= 1) or (n_letters >= 3 and len(span) >= 3) or (n_letters >= 1 and n_digits >= 2):
                out.append(tuple(span))
                i = j
                continue
        i += 1
    return out


def _contains(hay: list[str], needle: tuple[str, ...]) -> bool:
    n = len(needle)
    return any(tuple(hay[k:k + n]) == needle for k in range(len(hay) - n + 1))


def score(pairs, timings=None) -> Score:
    """pairs: iterable of (utt_id, reference, hypothesis, audio_seconds)."""
    s = Score()
    timings = timings or {}
    for utt_id, ref, hyp, dur in pairs:
        r = normalize(ref)
        h = normalize(hyp or "")
        s.n_utts += 1
        s.audio_seconds += dur or 0.0
        s.compute_seconds += timings.get(utt_id, 0.0)
        rt, ht = r.split(), h.split()
        if not rt:
            # utterance with no reference words: count insertions only
            s.ins += len(ht)
            s.errors += len(ht)
            s.per_utt.append(dict(id=utt_id, ref=r, hyp=h, errors=len(ht), ref_words=0))
            continue
        if ht:
            o = jiwer.process_words(r, h)
            sub, dele, ins = o.substitutions, o.deletions, o.insertions
        else:
            sub, dele, ins = 0, len(rt), 0
            s.empty_hyp_on_speech += 1
        s.ref_words += len(rt)
        s.subs += sub
        s.dels += dele
        s.ins += ins
        s.errors += sub + dele + ins
        nr = digit_runs(rt)
        s.num_total += len(nr)
        nh = sum(1 for run in nr if _contains(ht, run))
        s.num_hit += nh
        cr = callsigns(rt)
        s.cs_total += len(cr)
        ch = sum(1 for c in cr if _contains(ht, c))
        s.cs_hit += ch
        s.per_utt.append(dict(id=utt_id, ref=r, hyp=h, errors=sub + dele + ins, ref_words=len(rt),
                              numbers=f"{nh}/{len(nr)}", callsigns=f"{ch}/{len(cr)}"))
    return s
