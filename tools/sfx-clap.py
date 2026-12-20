#!/usr/bin/env python3
"""Score staged sound-effect takes with CLAP (laion/larger_clap_general).

CLAP embeds audio and text in one space, so it can say how well a take matches
words. For every take, and for the clip in the game now, this reports:

  fit      cosine similarity to the row's short caption ("caption" in the
           manifest), and to its full prompt
  rank     where the row's own caption lands among every row's caption in the
           manifest (1 = this take sounds more like itself than like any
           other sound in the sweep)
  rank_prompt  the same, against every row's full prompt
  rival    the caption that beat it, when rank > 1
  hears    the top labels from a fixed vocabulary of everyday sounds, to say
           what the take sounds like in plain words
  stray    the strongest of music, speech and noise when it outscores the
           row's own caption (skipped where the row asks for that sound)

A model's scores, not ears: use them to screen and to explain, never to pick.
Calibration (2026-11-28, on 117 effects already approved by ear in det33): the
right prompt ranks first among 18 candidates 39% of the time and in the top 3
67% (chance: 6% and 17%). A low rank is a reason to listen hard, not a verdict.
Runs in its own venv (torch is heavy), kept off the repo:

    uv venv /scratch/clap/.venv --python 3.12
    uv pip install --python /scratch/clap/.venv/bin/python \\
        --index-url https://download.pytorch.org/whl/cpu torch torchaudio
    uv pip install --python /scratch/clap/.venv/bin/python transformers numpy
    HF_HOME=/scratch/clap/hf lowprio /scratch/clap/.venv/bin/python tools/sfx-clap.py \\
        tools/sfx-manifests/sweep-1.json --staging ~/Rime/games/pachinko-descent/sfx/raw --out <file>.json

A round's finished candidates (tools/sfx-finish.py) instead, with the round's
captions laid over the sweep's:

    ... tools/sfx-clap.py tools/sfx-manifests/sweep-1.json tools/sfx-manifests/sweep-1b.json \
        --candidates ~/Rime/games/pachinko-descent/sfx/round-1b/candidates.json --out <file>.json
"""
import argparse, json, pathlib, subprocess
import numpy as np
import torch
from transformers import ClapModel, ClapProcessor

REPO = pathlib.Path(__file__).resolve().parent.parent
SFX = REPO / "assets/audio"
SR = 48000
MODEL = "laion/larger_clap_general"

VOCAB = [
    "steel ball", "metal ball rolling", "marbles", "pinball", "pachinko machine", "slot machine", "slot reels",
    "coins", "coin drop", "coin jingle", "jackpot payout", "ratchet", "click", "tap", "tick", "knock", "thud",
    "metal clang", "metal ping", "glass clink", "spring", "mechanical latch", "lever", "laser", "zap",
    "electric buzz", "power up", "power down", "explosion", "impact", "crash", "shatter", "chips clacking",
    "dice rolling", "card shuffle", "bell", "chime", "glockenspiel", "vibraphone", "synthesizer", "arpeggio",
    "fanfare", "electronic beep", "error buzzer", "alarm", "siren", "whoosh", "UFO", "warble", "crowd",
    "casino ambience", "music", "speech", "noise", "static", "silence", "video game sound",
    "arcade game sound", "user interface sound", "retro 8-bit sound",
]
STRAY = {"music": "music", "speech": "a person speaking", "noise": "static white noise"}

p = argparse.ArgumentParser()
p.add_argument("manifest", nargs="+", help="later manifests override earlier rows of the same key")
p.add_argument("--staging")
p.add_argument("--candidates", help="candidates.json from tools/sfx-finish.py: score those files instead of staged takes")
p.add_argument("--out", required=True)
args = p.parse_args()

by_id = {}
for m in args.manifest:
    for r in json.loads(pathlib.Path(m).read_text()):
        by_id[r.get("id", r["key"])] = r
rows = list(by_id.values())
# one caption and one prompt per sound (a sound may have several prompt rows), so a take
# ranks against the other sounds, not against its own sound's other wordings
keys = list(dict.fromkeys(r["key"] for r in rows))
cap_of = {r["key"]: r["caption"] for r in rows}
staging = pathlib.Path(args.staging).expanduser() if args.staging else None
cands = json.loads(pathlib.Path(args.candidates).read_text()) if args.candidates else None
model = ClapModel.from_pretrained(MODEL).eval()
proc = ClapProcessor.from_pretrained(MODEL)


def load(path):
    raw = subprocess.run(["ffmpeg", "-v", "error", "-i", str(path), "-f", "f32le", "-ac", "1", "-ar", str(SR), "-"],
                         capture_output=True, check=True).stdout
    x = np.frombuffer(raw, np.float32).astype(np.float64)
    x = x - x.mean()
    peak = np.abs(x).max()
    if peak > 0:  # trim leading and trailing silence, as the finished take would be
        idx = np.where(np.abs(x) > peak * 0.01)[0]
        x = x[max(0, idx[0] - int(SR * 0.004)): idx[-1] + int(SR * 0.02)]
        x = x / peak * 0.5
    return x.astype(np.float32)


@torch.no_grad()
def embed_text(texts):
    t = proc(text=texts, return_tensors="pt", padding=True)
    e = model.get_text_features(**t)
    e = e if isinstance(e, torch.Tensor) else e.pooler_output
    return torch.nn.functional.normalize(e, dim=-1)


@torch.no_grad()
def embed_audio(x):
    a = proc(audio=[x], sampling_rate=SR, return_tensors="pt")
    e = model.get_audio_features(**a)
    e = e if isinstance(e, torch.Tensor) else e.pooler_output
    return torch.nn.functional.normalize(e, dim=-1)[0]


cap_e = embed_text([cap_of[k] for k in keys])
prompt_e = embed_text([r["prompt"] for r in rows])
vocab_e = embed_text(VOCAB)
stray_e = embed_text(list(STRAY.values()))

report = []
for j, r in enumerate(rows):
    i = keys.index(r["key"])
    allowed = set(r.get("allow", []))
    if cands is not None:
        clips = [(c["id"], pathlib.Path(c["file"])) for c in cands if c["key"] == r["key"]]
    else:
        first = rows.index(next(x for x in rows if x["key"] == r["key"])) == j
        clips = ([("now", SFX / f"{r['key']}.wav")] if first else []) + [(str(n), staging / f"{r['id']}_{n}.wav") for n in range(1, r["takes"] + 1)]
    out = {"id": r.get("id", r["key"]), "key": r["key"], "caption": r["caption"], "takes": []}
    if not clips:
        continue
    for cid, path in clips:
        if not path.exists():
            continue
        a = embed_audio(load(path))
        sims = (cap_e @ a).numpy()
        order = np.argsort(-sims)
        rank = int(np.where(order == i)[0][0]) + 1
        psims = (prompt_e @ a).numpy()
        mine = np.array([x["key"] == r["key"] for x in rows])
        prank = int((psims[~mine] > psims[j]).sum()) + 1  # this row's prompt against other sounds' prompts
        hears = [VOCAB[j] for j in np.argsort(-(vocab_e @ a).numpy())[:4]]
        stray = None
        st = (stray_e @ a).numpy()
        for (name, _), s in sorted(zip(STRAY.items(), st), key=lambda z: -z[1]):
            if name not in allowed and s > sims[i]:
                stray = {"what": name, "sim": round(float(s), 3)}
                break
        out["takes"].append({
            "id": cid,
            "fit": round(float(sims[i]), 3),
            "fit_prompt": round(float(psims[j]), 3),
            "rank_prompt": prank,
            "rank": rank,
            "rival": None if rank == 1 else keys[order[0]],
            "margin": round(float(sims[i] - sims[order[1] if order[0] == i else order[0]]), 3),
            "hears": hears,
            "stray": stray,
        })
    report.append(out)
    print(f"{out['id']:<22} " + "  ".join(f"{t['id']}:{t['fit']:.2f}#{t['rank']}" for t in out["takes"]))

pathlib.Path(args.out).expanduser().write_text(json.dumps(report, indent=1) + "\n")
