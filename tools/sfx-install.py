#!/usr/bin/env python3
"""Install the sound effects Nate picked into audio/ (long loops into web/ambient),
with their provenance.

A picks file names the round, its shortlist (the candidates.json-shaped file the
review page was built from) and, per effect, the candidate Nate picked there:

    {"round_file": "tools/sfx-manifests/sweep-1b-round.json",
     "candidates": "~/Rime/games/pachinko-descent/sfx/round-1b/shortlist.json",
     "effects": {"pop": "2", ...},
     "sets": [{"name": "marsh", "from": "bed_marsh", "ids": ["2", "4"], "ogg": true}]}

Each picked candidate's finished WAV (tools/sfx-finish.py) is copied over the
effect, and tools/sfx-provenance/<name>.json records where it came from: the
prompt and every request parameter (the staged take's render record), the
finish settings, and the date. tools/make-sounds.py skips every effect with a
provenance file, so `make sounds` never writes over a picked take.

`sets` installs several picked candidates as numbered files: an ambience set
{"name": "marsh", "from": "bed_marsh", "ids": ["2", "4"], "ogg": true} encodes each
as Ogg Vorbis and serves it from the site instead of packing it, as
web/ambient/marsh_1.<hash>.ogg and so on, listed under "marsh" in data/ambient.json
(tools/serve_ambient.py), and the provenance records where under `served`. `"from"`
may also be a list of keys, one per id, to put beds of several sounds in one set.
Only short one-shots go into audio/. `"rate": 22050` resamples first.

    python3 tools/sfx-install.py tools/sfx-manifests/sweep-1b-picks.json \\
        --staging ~/Rime/games/pachinko-descent/sfx/raw
"""
import argparse, datetime, importlib.util, json, pathlib, shutil, subprocess, sys

REPO = pathlib.Path(__file__).resolve().parent.parent
AUDIO = REPO / "assets/audio"
PROV = REPO / "tools/sfx-provenance"

sys.dont_write_bytecode = True
from serve_ambient import index_set, serve  # noqa: E402  (tools/ is on the path when run as a script)
_spec = importlib.util.spec_from_file_location("sfx_finish", REPO / "tools/sfx-finish.py")
fin = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(fin)
SR = fin.SR

ap = argparse.ArgumentParser()
ap.add_argument("picks")
ap.add_argument("--staging", required=True)
args = ap.parse_args()
picks = json.loads(pathlib.Path(args.picks).read_text())
staging = pathlib.Path(args.staging).expanduser()
spec = json.loads((REPO / picks["round_file"]).read_text())
rows = json.loads((REPO / spec["renders"]).read_text())
cands = json.loads(pathlib.Path(picks["candidates"]).expanduser().read_text())
PROV.mkdir(exist_ok=True)
today = datetime.date.today().isoformat()



def install(key, cid, name, ogg, rate=None):
    c = next(x for x in cands if x["key"] == key and x["id"] == str(cid))
    recipe = next((r for r in spec.get("candidates", {}).get(key, []) if r["label"] == c["label"]), {})
    srcs = [m["src"] for m in recipe.get("mix", [])] or [c.get("src") or recipe.get("src")]
    row = next((r for r in rows if srcs[0].startswith(r["id"] + "_")), {})
    served = None
    if ogg:
        out = AUDIO / f"_{name}.ogg"
        subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", c["file"], *(["-ar", str(rate)] if rate else []), "-c:a", "libvorbis", "-q:a", "4", str(out)], check=True)
        served = serve(name, out)
    else:
        shutil.copyfile(c["file"], AUDIO / f"{name}.wav")
    source = [{"take": t, "render": json.loads((staging / f"{t}.json").read_text())} for t in srcs]
    source = source[0] if len(source) == 1 else {"mix": recipe["mix"], "takes": source}
    (PROV / f"{name}.json").write_text(json.dumps({
        "effect": name, "installed": today, "picked_by": "Nate, by ear",
        "round": spec["sweep"], "candidate": f"{key} {c['label']}" + (f" ({c['desc']})" if c.get("desc") else ""),
        "finish": {"tool": "tools/sfx-finish.py", **row.get("finish", {}), **spec.get("finish", {}).get(key, {}),
                   **({"pitch": int(c["desc"].split()[0])} if c.get("desc", "").endswith("semitones") else {})},
        "source": source, **({"encoded": f"Ogg Vorbis q4" + (f" at {rate} Hz" if rate else "")} if ogg else {}),
        **({"served": f"web/ambient/{served}"} if served else {}),
    }, indent=1) + "\n")
    print(f"{name:<16} <- round {spec['sweep']} {key} {c['label']} ({', '.join(srcs)})" + (f" served as {served}" if served else ""))
    return served


for key, e in picks.get("effects", {}).items():
    e = e if isinstance(e, dict) else {"id": e}
    install(key, e["id"], key, e.get("ogg", False), e.get("rate"))
for st in picks.get("sets", []):
    src = st.get("from", st["name"])
    froms = src if isinstance(src, list) else [src] * len(st["ids"])
    files = [install(k, cid, f"{st['name']}_{i}", st.get("ogg", False), st.get("rate"))
             for i, (k, cid) in enumerate(zip(froms, st["ids"]), 1)]
    if st.get("ogg"):
        index_set(st["name"], files)

