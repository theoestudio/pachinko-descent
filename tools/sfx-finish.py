#!/usr/bin/env python3
"""Finish staged ElevenLabs takes into candidates that play the way the game sounds.

Pachinko Descent's effects are made in code (tools/make-sounds.py), clean and much
darker than a raw ElevenLabs take, which comes back with a room of its own,
20 to 35 dB more top end and at any level. So every candidate goes through one chain
before Nate hears it or the game plays it (the chain from Jackpot Science):

  rate     optional varispeed (0.9 = lower and longer, like slow tape)
  pitch    optional shift in semitones (rubberband, length kept)
  tone     high-pass (default 40 Hz), optional low-pass
  tail     cut where the sound falls `tail_db` under its peak (the take's own room),
           then a closing fade
  cap      an optional length cap, with the same fade
  level    loudest 100 ms matched to the clip in the game now, held under -1 dBFS

A loop (`"loop": true`, rendered with the API's loop flag) is an ambience bed: it
skips the trim, the tail cut, the fades and the tone match so it still wraps; it is
filtered, its last 30 ms folded over its first (so the seam never clicks), and
levelled so its floor (see floor()) sits at BED_FLOOR_DB, the same for every bed, so
the beds that crossfade into each other match. A bed's loudness under the effects is
set in the game (Sfx.AMBIENT_DB). The beds of one set can differ a lot in tone, and Nate
prefers the darkest (2026-11-29): a round file's `bed_match` ({"bed_caves":
"bed_caves-b_2"}) tone-matches every bed of that sound to the named staged take
(see match()), filtering around the loop so the seam stays clean.

Finish settings come from the sweep manifest's `finish` per row, and a round
file's candidate may override any of them. A round file lists candidates per
sound, each one staged take (`src`), parts of several mixed in time (`mix`), or
one part repeated (`repeat`):

    {"sweep": "1", "renders": "tools/sfx-manifests/sweep-1.json",
     "exclude": ["click_3"],
     "candidates": {"thunk_a": [{"label": "2 at -2", "src": "thunk_a_2", "pitch": -2}]}}

Every take of every row in `renders` becomes a candidate of its key too, except
the staged names in `exclude`, plus one candidate per take for each shift in
`pitch_variants` ({"win_huge": [-5, -12]}: semitones, for tonal takes that came
out brighter than the clip they replace). `"match": true` in a finish reshapes
the take's tonal balance toward the clip in the game now (see match()). A new
sound with no clip of its own names a house sound to level and tone-match to
(`"ref": "tick.wav"`) and an offset from its level (`"level_db": -6`). Output: <out>/<key>/<n>.wav and candidates.json
for tools/sfx-round.py. Files are 44.1 kHz mono 16-bit, like the rest of
audio/.

    python3 tools/sfx-finish.py tools/sfx-manifests/sweep-1-round.json \\
        --staging ~/Rime/games/pachinko-descent/sfx/raw --out ~/Rime/games/pachinko-descent/sfx/round-1
"""
import argparse, json, pathlib, subprocess, sys
import numpy as np

REPO = pathlib.Path(__file__).resolve().parent.parent
AUDIO = REPO / "assets/audio"
SR = 44100
CEILING = 10 ** (-1 / 20)
DEFAULTS = {"pitch": 0, "rate": 1, "highpass": 40, "lowpass": 0, "tail_db": 36, "fade": 0.06, "cap": 0,
            "loop": False, "match": None, "ref": None, "level_db": 0}

BED_FLOOR_DB = -26.0

sys.dont_write_bytecode = True
from serve_ambient import find  # noqa: E402  (a ref may be served, not packed)


def load(path, filters=None):
    cmd = ["ffmpeg", "-v", "error", "-i", str(path)]
    if filters:
        cmd += ["-af", filters]
    cmd += ["-f", "f32le", "-ac", "1", "-ar", str(SR), "-"]
    x = np.frombuffer(subprocess.run(cmd, capture_output=True, check=True).stdout, np.float32).astype(np.float64)
    return x - x.mean() if len(x) else x


def loudest(x, win=0.1):
    n = max(1, int(SR * win))
    if len(x) <= n:
        return float(np.sqrt(np.mean(x ** 2)) + 1e-12)
    c = np.concatenate([[0], np.cumsum(x ** 2)])
    return float(np.sqrt((c[n:] - c[:-n]).max() / n) + 1e-12)


def chain(o):
    f = []
    if o["rate"] != 1:
        f += [f"asetrate={int(48000 * o['rate'])}", "aresample=48000"]
    if o["pitch"]:
        f.append(f"rubberband=pitch={2 ** (o['pitch'] / 12):.5f}")
    if o["highpass"]:
        f.append(f"highpass=f={o['highpass']}")
    if o["lowpass"]:
        f += [f"lowpass=f={o['lowpass']}"] * 2
    return ",".join(f) or None


def part(staging, p, o):
    x = load(staging / f"{p['src']}.wav", chain({**o, **{k: p[k] for k in ("pitch", "rate", "highpass", "lowpass") if k in p}}))
    a, b = p.get("from", 0), p.get("to")
    x = x[int(a * SR): int(b * SR) if b else len(x)]
    if "fade" in p:
        n = min(len(x), int(p["fade"] * SR))
        x[len(x) - n:] *= np.linspace(1, 0, n) ** 2
    return x * p.get("gain", 1.0)


def floor(x, win=3.0):
    """A bed's floor: the median loudness of its 3 s windows. Levelling beds on it, not on
    whole-clip RMS, keeps one gust or bird from dragging a bed down (DET-33, 2026-10-31)."""
    n = int(SR * win)
    w = [np.sqrt(np.mean(x[i:i + n] ** 2)) for i in range(0, max(1, len(x) - n + 1), n // 2)]
    return float(np.median(w)) + 1e-12


def bands(x, edges):
    s = np.abs(np.fft.rfft(x * np.hanning(len(x)))) ** 2
    f = np.fft.rfftfreq(len(x), 1 / SR)
    e = np.array([s[(f >= a) & (f < b)].sum() for a, b in zip(edges[:-1], edges[1:])]) + 1e-12
    return e / e.sum()


def match(y, ref, boost=6, cut=40, step=1 / 3, circular=False):
    """Reshape y's tonal balance toward ref's (the clip in the game now): band energies in
    `step`-octave bands, each band's gain the ratio of the two, held between -cut and
    +boost dB, applied as one zero-phase filter. It darkens a bright take the way the
    synthesized set is dark without touching its timing or texture."""
    edges = 30 * 2 ** np.arange(0, np.log2(20000 / 30) + step, step)
    g = 10 * np.log10(bands(ref, edges) / bands(y, edges))
    g = np.clip(g, -cut, boost)
    centers = np.sqrt(edges[:-1] * edges[1:])
    n = len(y) if circular else 1 << int(np.ceil(np.log2(len(y) * 2)))  # a loop filters around itself
    f = np.fft.rfftfreq(n, 1 / SR)
    gain = 10 ** (np.interp(np.log2(np.maximum(f, 1)), np.log2(centers), g) / 20)
    return np.fft.irfft(np.fft.rfft(y, n) * gain, n)[: len(y)]


def build(c, staging, base, target, ref=None):
    o = {**DEFAULTS, **base, **{k: c[k] for k in DEFAULTS if k in c}}
    if "mix" in c:
        parts = [(part(staging, p, o), p.get("at", 0)) for p in c["mix"]]
    elif "repeat" in c:
        r = c["repeat"]
        parts = [(part(staging, {"src": c["src"], "from": c.get("from", 0), "to": c.get("to"), "fade": r.get("fade", 0.04),
                                 "pitch": o["pitch"] + i * r.get("pitch_step", 0),
                                 "gain": r["gain"][i] if "gain" in r else 1.0}, o), i * r["gap"]) for i in range(r["n"])]
    else:
        parts = [(part(staging, {"src": c["src"], "from": c.get("from", 0), "to": c.get("to")}, o), 0)]
    y = np.zeros(max(int(at * SR) + len(x) for x, at in parts))
    for x, at in parts:
        s = int(at * SR)
        y[s:s + len(x)] += x
    if not o["loop"]:
        peak = np.abs(y).max() + 1e-12
        idx = np.where(np.abs(y) > peak * 10 ** (-40 / 20))[0]
        if len(idx):
            y = y[max(0, idx[0] - int(SR * 0.003)):]
        if not c.get("no_tail_cut"):
            w = int(SR * 0.01)
            env = np.array([np.abs(y[i:i + w]).max() for i in range(0, len(y), w)])
            loud = np.where(env > peak * 10 ** (-o["tail_db"] / 20))[0]
            if len(loud):
                y = y[: min(len(y), (loud[-1] + 1) * w)]
        if o["cap"]:
            y = y[: int(o["cap"] * SR)]
        k = int(min(o["fade"], 0.4 * len(y) / SR) * SR)
        if k:
            y[-k:] *= np.linspace(1, 0, k) ** 2
        y[: int(SR * 0.002)] *= np.linspace(0, 1, int(SR * 0.002))
    else:
        # fold the last 30 ms over the first so the wrap has no click, even where the
        # filters or the render left a step at the seam
        k = int(SR * 0.03)
        ramp = np.linspace(0, 1, k)
        y[:k] = y[:k] * ramp + y[-k:] * (1 - ramp)
        y = y[:-k]
    if o["loop"]:
        if ref is not None:
            y = match(y, ref, circular=True)
        y *= 10 ** (BED_FLOOR_DB / 20) / floor(y)
    else:
        if o["match"]:
            y = match(y, ref, **({} if o["match"] is True else o["match"]))
        y *= target / loudest(y)
    if np.abs(y).max() > CEILING:
        y = np.tanh(y / CEILING) * CEILING
    return y


def write(path, y):
    path.parent.mkdir(parents=True, exist_ok=True)
    pcm = (np.clip(y, -1, 1) * 32767).astype("<i2").tobytes()
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "s16le", "-ar", str(SR), "-ac", "1", "-i", "-", str(path)],
                   input=pcm, check=True)


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("round")
    ap.add_argument("--staging", required=True)
    ap.add_argument("--out", required=True)
    args = ap.parse_args()
    spec = json.loads(pathlib.Path(args.round).read_text())
    staging, out = pathlib.Path(args.staging).expanduser(), pathlib.Path(args.out).expanduser()
    rows = json.loads((REPO / spec["renders"]).read_text()) if spec.get("renders") else []
    base = {r["key"]: r.get("finish", {}) for r in rows}
    for k, f in spec.get("finish", {}).items():  # finish settings for sounds made in code, which have no manifest row
        base[k] = {**base.get(k, {}), **f}
    cands = {k: list(v) for k, v in spec.get("candidates", {}).items()}
    skip = set(spec.get("exclude", []))
    count = {}
    for r in rows:
        for n in range(1, r["takes"] + 1):
            src = f"{r['id']}_{n}"
            if (staging / f"{src}.wav").exists() and src not in skip:
                count[r["key"]] = count.get(r["key"], 0) + 1
                cands.setdefault(r["key"], []).append({"label": f"new {count[r['key']]}", "src": src, "new": True})
                for st in spec.get("pitch_variants", {}).get(r["key"], []):
                    cands[r["key"]].append({"label": f"new {count[r['key']]} {st:+d}", "src": src, "pitch": st, "new": True,
                                            "desc": f"{st:+d} semitones"})
    listing = []
    for key, cs in cands.items():
        b = base.get(key, {})
        ref = target = None
        if not b.get("loop"):
            ref = load(find(b.get("ref") or f"{key}.wav"))
            target = loudest(ref) * 10 ** (b.get("level_db", 0) / 20)
        elif key in spec.get("bed_match", {}):
            ref = load(staging / f"{spec['bed_match'][key]}.wav", chain({**DEFAULTS, **b}))
        for i, c in enumerate(cs, 1):
            f = out / key / f"{i}.wav"
            y = build(c, staging, base.get(key, {}), target, ref)
            write(f, y)
            listing.append({"key": key, "id": str(i), "label": c["label"], "desc": c.get("desc", ""), "file": str(f),
                            "secs": round(len(y) / SR, 2), "new": c.get("new", False), "src": c.get("src")})
            print(f"{key:<16} {i:>2} {c['label']:<16} {len(y) / SR:.2f}s")
    out.mkdir(parents=True, exist_ok=True)
    (out / "candidates.json").write_text(json.dumps(listing, indent=1) + "\n")
