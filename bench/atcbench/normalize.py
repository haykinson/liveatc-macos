"""ATC-aware text normalization so that references and hypotheses from very
different engines (Whisper writes "FL350, 121.5", Apple writes "Delta 1234",
corpora write "flight level three five zero") compare fairly.

Canonical form:
  * lowercase, no punctuation, fillers and annotation tags removed
  * every number becomes one token per digit:
      "one two zero point five" / "120.5"           -> 1 2 0 point 5
      "three thousand five hundred" / "3,500"         -> 3 5 0 0
      "one twenty five" (heading)                     -> 1 2 5
      "niner", "tree", "fife"                         -> 9, 3, 5
  * ICAO alphabet spellings unified (alfa->alpha, juliett->juliet, x-ray->xray)
  * mixed alphanumerics split: "N123AB" -> november 1 2 3 alpha bravo,
    runway "28R" -> 2 8 right
"""
from __future__ import annotations

import re

DIGIT_WORDS = {
    "zero": 0, "oh": None,  # "oh" is ambiguous; handled only between digits
    "one": 1, "two": 2, "three": 3, "tree": 3, "four": 4, "fower": 4,
    "five": 5, "fife": 5, "six": 6, "seven": 7, "eight": 8,
    "nine": 9, "niner": 9,
}
TEENS = {
    "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14,
    "fifteen": 15, "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19,
}
TENS = {
    "twenty": 20, "thirty": 30, "forty": 40, "fourty": 40, "fifty": 50,
    "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90,
}

NATO = {
    "a": "alpha", "b": "bravo", "c": "charlie", "d": "delta", "e": "echo",
    "f": "foxtrot", "g": "golf", "h": "hotel", "i": "india", "j": "juliet",
    "k": "kilo", "l": "lima", "m": "mike", "n": "november", "o": "oscar",
    "p": "papa", "q": "quebec", "r": "romeo", "s": "sierra", "t": "tango",
    "u": "uniform", "v": "victor", "w": "whiskey", "x": "xray", "y": "yankee",
    "z": "zulu",
}
NATO_WORDS = set(NATO.values())

SPELLING = {
    "alfa": "alpha", "juliett": "juliet", "whisky": "whiskey", "x-ray": "xray",
    "xray": "xray", "okay": "ok", "o.k.": "ok",
    "hundred": "hundred", "thousand": "thousand",
    "decimal": "point", "dot": "point",
}

# Words that corpora and engines write either joined or split ("ryan air" /
# "Ryanair", "good bye" / "goodbye"); always compared in the joined form.
COMPOUNDS = {
    "goodbye", "ryanair", "easyjet", "skytravel", "pushback", "startup", "takeoff",
    "standby", "taxiway", "speedbird", "sunturk", "finnair", "eurowings", "germanwings",
    "eurotrans", "sunexpress", "wizzair", "omanair", "belavia", "twinjet", "airfrance",
    "airforce", "jetstar", "flybe", "norshuttle", "skywest", "southwest", "jetblue",
    "airberlin", "airchina", "aircanada", "airindia", "airbaltic", "airdolomiti",
}
# Corpus misspellings / variants mapped to the compound spelling.
VARIANTS = {"airfrans": "airfrance", "goodbye": "goodbye", "gday": "good day", "goodday": "good day"}

FILLERS = {"uh", "um", "uhm", "er", "erm", "ah", "eh", "hm", "hmm", "mm"}

RUNWAY_SUFFIX = {"l": "left", "r": "right", "c": "center"}

# Annotation tags used by ATCO2 / UWB / jacktol corpora, e.g. [noise] <unk> [hes] (spk)
_TAG_RE = re.compile(r"\[[^\]]*\]|<[^>]*>|\([^)]*\)")
_DECIMAL_RE = re.compile(r"(?<![\d.])(\d+)\.(\d+)(?![\d.])")
_THOUSANDS_RE = re.compile(r"(?<=\d),(?=\d{3}\b)")
_FL_RE = re.compile(r"\bfl(\d{2,3})\b")
_RUNWAY_RE = re.compile(r"^(\d{1,2})([lrc])$")


def _split_token(tok: str) -> list[str]:
    """Expand one already-lowercased token into canonical sub-tokens."""
    if not tok:
        return []
    if tok.isdigit():
        return list(tok)
    m = _RUNWAY_RE.match(tok)
    if m:
        return list(m.group(1)) + [RUNWAY_SUFFIX[m.group(2)]]
    if any(ch.isdigit() for ch in tok) and tok.isalnum():
        # "n123ab" -> november 1 2 3 alpha bravo, but "nine0zero" -> nine 0 zero:
        # letter runs are spelled out only if short (<=2) or vowel-less (dlh).
        out = []
        for run in re.findall(r"\d+|[a-z]+", tok):
            if run.isdigit():
                out.extend(run)
            elif len(run) <= 2 or not re.search(r"[aeiouy]", run):
                out.extend(NATO.get(ch, ch) for ch in run)
            else:
                out.extend(_split_token(run))
        return out
    return [SPELLING.get(tok, tok)]


def _number_value(tok: str):
    if tok.isdigit() and len(tok) == 1:
        return int(tok)
    if tok in DIGIT_WORDS and DIGIT_WORDS[tok] is not None:
        return DIGIT_WORDS[tok]
    return None


def _words_to_digits(tokens: list[str]) -> list[str]:
    """Turn spoken number words into digit tokens (see module docstring)."""
    out: list[str] = []
    i = 0
    n = len(tokens)

    def is_num(t):
        return _number_value(t) is not None or t in TEENS or t in TENS

    while i < n:
        t = tokens[i]

        # A cardinal expression with "thousand"/"hundred": parse it as a whole.
        if is_num(t) or (t == "a" and i + 1 < n and tokens[i + 1] in ("hundred", "thousand")):
            j = i
            group: list[str] = []
            while j < n and (is_num(tokens[j]) or tokens[j] in ("hundred", "thousand", "and")
                             or (tokens[j] == "a" and j + 1 < n and tokens[j + 1] in ("hundred", "thousand"))
                             or (tokens[j] == "oh" and out_or_group_has_digit(group))):
                group.append(tokens[j])
                j += 1
            # don't swallow a trailing "and"
            while group and group[-1] == "and":
                group.pop()
                j -= 1
            if "hundred" in group or "thousand" in group:
                out.extend(_cardinal_to_digits(group))
            else:
                out.extend(_digit_sequence(group))
            i = j if j > i else i + 1
            continue

        out.append(t)
        i += 1
    return out


def out_or_group_has_digit(group: list[str]) -> bool:
    return bool(group) and group[-1] not in ("and",)


def _digit_sequence(group: list[str]) -> list[str]:
    """'one twenty five' -> 1 2 5 ; 'two seven zero' -> 2 7 0 ; 'twenty' -> 2 0."""
    out: list[str] = []
    k = 0
    while k < len(group):
        t = group[k]
        if t == "oh":
            out.append("0")
        elif t in TEENS:
            out.extend(list(str(TEENS[t])))
        elif t in TENS:
            nxt = group[k + 1] if k + 1 < len(group) else None
            v = _number_value(nxt) if nxt else None
            if v is not None and 1 <= v <= 9:
                out.extend([str(TENS[t] // 10), str(v)])
                k += 1
            else:
                out.extend(list(str(TENS[t])))
        elif t == "and" or t == "a":
            pass
        else:
            v = _number_value(t)
            out.append(str(v))
        k += 1
    return out


def _small_value(group: list[str]) -> int | None:
    """Value of a short spoken number like 'ten', 'one zero', 'twenty five', 'a'."""
    if not group:
        return None
    if group == ["a"]:
        return 1
    digits = _digit_sequence(group)
    if not digits:
        return None
    return int("".join(digits))


def _cardinal_to_digits(group: list[str]) -> list[str]:
    """'three thousand five hundred' -> 3 5 0 0 ; 'ten thousand' -> 1 0 0 0 0 ;
    'two hundred fifty' -> 2 5 0. Digits before the multiplier that are not part
    of it (e.g. 'one two three thousand' is unusual) are treated as a prefix run."""
    total = 0
    pending: list[str] = []
    prefix: list[str] = []
    seen_mult = False
    for t in group:
        if t == "thousand":
            v = _small_value(pending)
            total += (v if v is not None else 1) * 1000
            pending = []
            seen_mult = True
        elif t == "hundred":
            # only the last single number word multiplies; anything before is a prefix
            if len(pending) > 1 and not seen_mult and all(_number_value(p) is not None for p in pending):
                prefix.extend(_digit_sequence(pending[:-1]))
                pending = pending[-1:]
            v = _small_value(pending)
            total += (v if v is not None else 1) * 100
            pending = []
            seen_mult = True
        elif t == "and":
            continue
        else:
            pending.append(t)
    rest = _small_value(pending)
    if rest is not None:
        total += rest
    return prefix + list(str(total))


def _join_compounds(tokens: list[str]) -> list[str]:
    out: list[str] = []
    for t in tokens:
        t = VARIANTS.get(t, t)
        if out and out[-1] + t in COMPOUNDS:
            out[-1] = out[-1] + t
        else:
            out.extend(t.split())
    return out


def normalize(text: str) -> str:
    if not text:
        return ""
    s = text.lower()
    s = _TAG_RE.sub(" ", s)
    s = _THOUSANDS_RE.sub("", s)
    s = _FL_RE.sub(lambda m: "flight level " + m.group(1), s)
    s = _DECIMAL_RE.sub(lambda m: f"{m.group(1)} point {m.group(2)}", s)
    s = s.replace("x-ray", "xray")
    s = re.sub(r"[_/\-]", " ", s)
    s = re.sub(r"[^a-z0-9' ]", " ", s)
    s = s.replace("'", "")
    tokens: list[str] = []
    for raw in s.split():
        tokens.extend(_split_token(raw))
    tokens = [t for t in tokens if t not in FILLERS]
    tokens = _join_compounds(tokens)
    tokens = _words_to_digits(tokens)
    return " ".join(tokens)


if __name__ == "__main__":
    import sys
    for line in sys.stdin:
        print(normalize(line.rstrip("\n")))
