#!/usr/bin/env python3
"""Screen finished candidates for harshness against the clip in the game now.

Jackpot Science showed (Nate, 2026-11-29) that a take that is brighter, spikier or busier than the synthesized clip it would replace reads as obnoxious, even at the
same level. For every candidate in a candidates.json from tools/sfx-finish.py
this measures, next to the clip in the game now:

  bright   spectral centroid, in octaves above the current clip (+1 = twice as bright)
  air      share of energy above 4 kHz, in dB against the current clip's, or against
           AIR_FLOOR when the clip has less (a pure-tone synth clip can sit at -80 dB,
           and a take 20 dB over that is still far too little air to hear)
  spike    peak over the loudest 100 ms RMS (crest), in dB against the current clip
  busy     onsets per second (sharp rises in a 10 ms envelope; a clip under 1 s counts as 1 s),
           against the current clip

and a harshness score, the sum of how far each goes past the current clip
(bright > +0.5 oct, air > +3 dB, spike > +3 dB, busy > 2x). Writes the candidates
per key, gentlest first, with their numbers, for picking what Nate hears.

    python3 tools/sfx-gentle.py ~/Rime/games/pachinko-descent/sfx/round-1b/candidates.json --out <file>.json
"""
import argparse, json, pathlib, subprocess, sys
import numpy as np

sys.dont_write_bytecode = True
from serve_ambient import find  # noqa: E402  (a ref may be served, not packed)

REPO = pathlib.Path(__file__).resolve().parent.parent
SR = 44100
AIR_FLOOR = 10 ** (-30 / 10)  # -30 dB of the energy above 4 kHz

ap = argparse.ArgumentParser()
ap.add_argument("candidates")
ap.add_argument("--out", required=True)
ap.add_argument("--manifest", help="a sweep manifest whose rows' finish.ref names the house sound a new effect is measured against")
ap.add_argument("--round", help="a round file whose finish.<key>.ref does the same for sounds made in code")
args = ap.parse_args()


def load(path):
    raw = subprocess.run(["ffmpeg", "-v", "error", "-i", str(path), "-f", "f32le", "-ac", "1", "-ar", str(SR), "-"],
                         capture_output=True, check=True).stdout
    x = np.frombuffer(raw, np.float32).astype(np.float64)
    return x - x.mean()


def features(x):
    spec = np.abs(np.fft.rfft(x * np.hanning(len(x)))) ** 2
    f = np.fft.rfftfreq(len(x), 1 / SR)
    centroid = (spec * f).sum() / (spec.sum() + 1e-12)
    air = spec[f > 4000].sum() / (spec.sum() + 1e-12)
    n = int(SR * 0.1)
    c = np.concatenate([[0], np.cumsum(x ** 2)])
    loud = np.sqrt((c[n:] - c[:-n]).max() / n) if len(x) > n else np.sqrt(np.mean(x ** 2))
    crest = np.abs(x).max() / (loud + 1e-12)
    w = int(SR * 0.01)
    env = np.array([np.sqrt(np.mean(x[i:i + w] ** 2)) for i in range(0, len(x) - w, w)])
    rise = np.diff(20 * np.log10(env + 1e-9))
    onsets = int(((rise > 6) & (env[1:] > env.max() * 0.1)).sum())
    return {"centroid": centroid, "air": air, "crest": crest, "busy": onsets / max(len(x) / SR, 1.0)}


cands = json.loads(pathlib.Path(args.candidates).expanduser().read_text())
refs = {r["key"]: r.get("finish", {}).get("ref") for r in json.loads(pathlib.Path(args.manifest).read_text())} if args.manifest else {}
if args.round:
    refs.update({k: f.get("ref") for k, f in json.loads(pathlib.Path(args.round).read_text()).get("finish", {}).items()})
ref = {}
out = {}
for c in cands:
    key = c["key"]
    if not find(refs.get(key) or f"{key}.wav").exists():
        continue  # an ambience bed: nothing in the game to measure it against
    if key not in ref:
        ref[key] = features(load(find(refs.get(key) or f"{key}.wav")))
    r, m = ref[key], features(load(c["file"]))
    bright = float(np.log2(m["centroid"] / r["centroid"]))
    air = float(10 * np.log10((m["air"] + 1e-9) / max(r["air"], AIR_FLOOR)))
    spike = float(20 * np.log10(m["crest"] / r["crest"]))
    busy = float(m["busy"] / max(r["busy"], 0.5))
    harsh = max(0, bright - 0.5) * 4 + max(0, air - 3) / 3 + max(0, spike - 3) / 3 + max(0, busy - 2)
    out.setdefault(key, []).append({"id": c["id"], "label": c["label"], "file": c["file"], "bright": round(bright, 2),
                                    "air": round(air, 1), "spike": round(spike, 1), "busy": round(busy, 1),
                                    "harsh": round(harsh, 2)})
for key, rows in out.items():
    rows.sort(key=lambda t: t["harsh"])
    for t in rows:
        print(f"{key:<12} {t['id']:>3} bright {t['bright']:+5.2f} oct  air {t['air']:+5.1f} dB  spike {t['spike']:+5.1f} dB"
              f"  busy {t['busy']:4.1f}x  harsh {t['harsh']:.2f}")
pathlib.Path(args.out).expanduser().write_text(json.dumps(out, indent=1) + "\n")
