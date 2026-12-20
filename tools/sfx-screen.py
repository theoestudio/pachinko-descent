#!/usr/bin/env python3
"""Screen a sweep's raw takes before Nate hears them: CLAP's read plus the level check.

Reads the CLAP report from tools/sfx-clap.py (staging mode) and measures every
staged take. A take fails the screen when any of these hold:

  silent    peak under -32 dBFS (boosted to level, it would be mostly hiss)
  blip      under 0.08 s of sound
  off       CLAP ranks it past `--rank` on both the caption and the prompt
  stray     CLAP hears music, speech or noise over the row's own caption

Prints one line per take and writes a JSON of {failed: [...], passed: {key: [...]}}
ranked best first (prompt rank, then caption rank), for the round file's
`exclude` list and for picking the takes worth Nate's time.

    python3 tools/sfx-screen.py tools/sfx-manifests/sweep-2.json --clap <clap>.json \\
        --staging ~/Rime/games/pachinko-descent/sfx/raw --out <screen>.json
"""
import argparse, json, pathlib, subprocess
import numpy as np

ap = argparse.ArgumentParser()
ap.add_argument("manifest")
ap.add_argument("--clap", required=True)
ap.add_argument("--staging", required=True)
ap.add_argument("--rank", type=int, default=6)
ap.add_argument("--out", required=True)
args = ap.parse_args()
rows = json.loads(pathlib.Path(args.manifest).read_text())
clap = {r.get("id", r["key"]): {t["id"]: t for t in r["takes"]} for r in json.loads(pathlib.Path(args.clap).read_text())}
staging = pathlib.Path(args.staging).expanduser()


def measure(path):
    raw = subprocess.run(["ffmpeg", "-v", "error", "-i", str(path), "-f", "f32le", "-ac", "1", "-ar", "48000", "-"],
                         capture_output=True, check=True).stdout
    x = np.frombuffer(raw, np.float32).astype(np.float64)
    x -= x.mean()
    peak = np.abs(x).max() + 1e-12
    on = np.where(np.abs(x) > peak * 0.03)[0]
    return 20 * np.log10(peak), (on[-1] - on[0]) / 48000 if len(on) else 0.0


failed, passed = [], {}
for r in rows:
    for n in range(1, r["takes"] + 1):
        src = f"{r['id']}_{n}"
        wav = staging / f"{src}.wav"
        if not wav.exists():
            continue
        peak, active = measure(wav)
        t = clap.get(r["id"], {}).get(str(n), {})
        why = []
        if peak < -32:
            why.append("silent")
        if active < 0.08:
            why.append("blip")
        if t and t["rank"] > args.rank and t["rank_prompt"] > args.rank:
            why.append("off")
        if t and t.get("stray"):
            why.append("stray " + t["stray"]["what"])
        print(f"{src:<34} {peak:6.1f} dB {active:5.2f}s  c{t.get('rank', '?'):<3} p{t.get('rank_prompt', '?'):<3}"
              f" {', '.join(t.get('hears', [])[:3]):<46} {'FAIL ' + ', '.join(why) if why else ''}")
        if why:
            failed.append(src)
        else:
            passed.setdefault(r["key"], []).append((t.get("rank_prompt", 99), t.get("rank", 99), src))
best = {k: [s for _, _, s in sorted(v)] for k, v in passed.items()}
pathlib.Path(args.out).write_text(json.dumps({"failed": failed, "passed": best}, indent=1) + "\n")
print(f"{len(failed)} failed; keys with no passing take: {[r['key'] for r in rows if r['key'] not in best]}")
