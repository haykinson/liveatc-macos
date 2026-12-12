#!/usr/bin/env python3
"""Score every hypothesis file against its manifest and print a comparison table.

Layout convention: hyps/<set>/<engine-name>.jsonl scored against data/<set>.jsonl

  python score.py --data data --hyps hyps            # all sets, all engines
  python score.py --data data --hyps hyps --sets atcasr us --details results/details

Writes results/results.md and results/results.csv; with --details also one
per-utterance CSV per engine (sorted worst first) for error analysis.
"""
from __future__ import annotations

import argparse
import csv
import json
from pathlib import Path

from atcbench.metrics import score


def load_jsonl(p: Path):
    return [json.loads(l) for l in p.read_text().splitlines() if l.strip()]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--data", default="data")
    ap.add_argument("--hyps", default="hyps")
    ap.add_argument("--sets", nargs="*")
    ap.add_argument("--out", default="results")
    ap.add_argument("--details", default=None)
    args = ap.parse_args()

    data, hyps, out = Path(args.data), Path(args.hyps), Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    sets = args.sets or sorted(p.name for p in hyps.iterdir() if p.is_dir())
    table = []
    for s in sets:
        man = data / f"{s}.jsonl"
        if not man.exists():
            print(f"skip {s}: no manifest {man}")
            continue
        rows = load_jsonl(man)
        if not any(r["text"].strip() for r in rows):
            print(f"skip {s}: manifest has no labels yet")
            continue
        refs = {r["id"]: r for r in rows}
        for hf in sorted((hyps / s).glob("*.jsonl")):
            hyp_rows = {h["id"]: h for h in load_jsonl(hf)}
            missing = [i for i in refs if i not in hyp_rows]
            pairs = [(i, refs[i]["text"], hyp_rows[i]["hyp"], refs[i]["duration"]) for i in refs if i in hyp_rows]
            timings = {i: hyp_rows[i].get("seconds", 0.0) for i in hyp_rows}
            sc = score(pairs, timings)
            table.append(dict(set=s, engine=hf.stem, utts=sc.n_utts, missing=len(missing),
                              wer=sc.wer, sub=sc.subs, dele=sc.dels, ins=sc.ins,
                              numbers=sc.number_acc, callsigns=sc.callsign_acc,
                              empty=sc.empty_hyp_on_speech, rtf=sc.rtf))
            if args.details:
                d = Path(args.details) / s
                d.mkdir(parents=True, exist_ok=True)
                with open(d / f"{hf.stem}.csv", "w", newline="") as fh:
                    w = csv.DictWriter(fh, fieldnames=["id", "errors", "ref_words", "numbers", "callsigns", "ref", "hyp"])
                    w.writeheader()
                    for u in sorted(sc.per_utt, key=lambda u: -u["errors"]):
                        w.writerow({k: u.get(k, "") for k in w.fieldnames})

    if not table:
        raise SystemExit("nothing scored")
    with open(out / "results.csv", "w", newline="") as fh:
        w = csv.DictWriter(fh, fieldnames=list(table[0]))
        w.writeheader()
        w.writerows(table)

    def pct(v):
        return "–" if v != v else f"{100 * v:.1f}%"

    lines = ["| set | engine | utts | WER | sub/del/ins | numbers right | callsigns right | empty outputs | RTF |",
             "|---|---|---:|---:|---|---:|---:|---:|---:|"]
    for t in sorted(table, key=lambda t: (t["set"], t["wer"])):
        miss = f" ({t['missing']} missing)" if t["missing"] else ""
        rtf = "–" if t["rtf"] != t["rtf"] else f"{t['rtf']:.3f}"
        lines.append(f"| {t['set']} | {t['engine']} | {t['utts']}{miss} | {pct(t['wer'])} | "
                     f"{t['sub']}/{t['dele']}/{t['ins']} | {pct(t['numbers'])} | {pct(t['callsigns'])} | "
                     f"{t['empty']} | {rtf} |")
    md = "\n".join(lines) + "\n"
    (out / "results.md").write_text(md)
    print(md)


if __name__ == "__main__":
    main()
