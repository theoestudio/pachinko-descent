#!/usr/bin/env python3
"""Build the review page for one round of sound-effect candidates.

One card per sound, in the sweep's order: Nate's pick and note from the last
round, what changed, and a table of the clip in the game now (first, unless
--no-now; picking it keeps it) and the finished candidates from
tools/sfx-finish.py. Every row plays on click (another click cuts it off), has
a radio to pick the best, and the card has "None of these is usable" and a
"what should be better" note. Picks save to the artifact's db, collection
"picks", doc "s<sweep>-<key>" ({sweep, key, pick, note, at}), where an agent
reads them back with ArtifactData. Audio is embedded as MP3, so the page is one
file.

    python3 tools/sfx-round.py tools/sfx-manifests/sweep-1b-round.json \\
        --manifest tools/sfx-manifests/sweep-1.json \\
        --candidates ~/Rime/games/pachinko-descent/sfx/round-1b/candidates.json \\
        [--hears <staged name -> labels json>] --out <dir>/round-1b.html
"""
import argparse, base64, html, json, pathlib, subprocess

p = argparse.ArgumentParser()
p.add_argument("round")
p.add_argument("--manifest", required=True, help="the sweep's manifest, for order and descriptions")
p.add_argument("--candidates", required=True)
p.add_argument("--hears", help="JSON map of staged take name to what CLAP hears in it")
p.add_argument("--title", default="Pachinko Descent Sound Round")
p.add_argument("--no-now", action="store_true", help="leave out the row for the clip in the game now")
p.add_argument("--staging", default="~/Rime/games/pachinko-descent/sfx/raw", help="staged takes, whose render records hold the prompts")
p.add_argument("--out", required=True)
args = p.parse_args()

spec = json.loads(pathlib.Path(args.round).read_text())
man = json.loads(pathlib.Path(args.manifest).read_text())
man = list({r["key"]: r for r in reversed(man)}.values())[::-1]  # one card per key (a key may have several prompt rows)
cands = json.loads(pathlib.Path(args.candidates).expanduser().read_text())
for key in dict.fromkeys(c["key"] for c in cands):  # a sound made only in code has no manifest row: give it a card
    if key not in {r["key"] for r in man}:
        man.append({"key": key, "what": spec.get("what", {}).get(key, "")})
hears = json.loads(pathlib.Path(args.hears).read_text()) if args.hears else {}
src_of = {}  # (key, label) -> staged name, for the hears column
for key, cs in spec.get("candidates", {}).items():
    for c in cs:
        if "src" in c:
            src_of[(key, c["label"])] = c["src"]
if spec.get("renders"):
    count = {}
    skip = set(spec.get("exclude", []))
    root = pathlib.Path(__file__).resolve().parent.parent
    for r in json.loads((root / spec["renders"]).read_text()):
        for n in range(1, r["takes"] + 1):
            s = f"{r['id']}_{n}"
            if s in skip:
                continue
            count[r["key"]] = count.get(r["key"], 0) + 1
            src_of[(r["key"], f"new {count[r['key']]}")] = s


staging = pathlib.Path(args.staging).expanduser()
recipes = {(k, c["label"]): c for k, cs in spec.get("candidates", {}).items() for c in cs}


def prompts_of(key, c):
    """The prompts behind a candidate: one per staged take it uses, from the render records."""
    r = recipes.get((key, c["label"]), {})
    srcs = [p["src"] for p in r.get("mix", [])] or ([r["src"]] if "src" in r else [src_of.get((key, c["label"])) or c.get("src")])
    out = []
    for src in srcs:
        rec = staging / f"{src}.json" if src else None
        if rec and rec.exists():
            out.append(json.loads(rec.read_text())["request"]["text"])
        elif src:
            out.append("")  # written in code (tools/sfx-tones.py)
    return out


def mp3(path):
    out = subprocess.run(["ffmpeg", "-v", "error", "-i", str(path), "-c:a", "libmp3lame", "-b:a", "128k", "-f", "mp3", "-"],
                         capture_output=True, check=True).stdout
    return "data:audio/mpeg;base64," + base64.b64encode(out).decode()


E = html.escape
sweep = str(spec["sweep"])
clips, cards = {}, []
for row in man:
    key = row["key"]
    mine = [c for c in cands if c["key"] == key]
    r1 = spec.get("round1", {}).get(key)
    prev = ""
    if r1:
        pick = {"none": "none of them"}.get(r1[0], f"take {r1[0]}")
        prev = f'<p class="prev"><b>Last round you picked {E(pick)}.</b> {E(r1[1]) if r1[1] else "No note."}</p>'
    changed = spec.get("changed", {}).get(key, "")
    letters, plist = {}, []  # each distinct prompt in this card gets a letter
    for c in mine:
        for t in prompts_of(key, c):
            if t and t not in letters:
                letters[t] = chr(ord("A") + len(letters))
                plist.append(t)
    trs = []
    now_file = pathlib.Path(__file__).resolve().parent.parent / "assets/audio" / f"{key}.wav"
    if mine and not args.no_now and now_file.exists():
        # the clip in the game today, first, to compare against and to keep if nothing beats it
        mine = [{"id": "now", "label": "in game now", "desc": "the sound the game plays today, unchanged",
                 "file": str(now_file), "secs": round(float(subprocess.run(
                     ["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", str(now_file)],
                     capture_output=True, text=True).stdout), 2)}] + mine
    for c in mine:
        clips.setdefault(key, {})[c["id"]] = mp3(c["file"])
        h = hears.get(src_of.get((key, c["label"])) or c.get("src") or "", [])
        if c["id"] != "now":
            ps = prompts_of(key, c)
            tag = ", ".join(sorted({f"prompt {letters[t]}" if t else "written in code" for t in ps}))
            src = src_of.get((key, c["label"])) or c.get("src")
            rec = staging / f"{src}.json" if src else None
            if rec and rec.exists():  # which model rendered it, when a sweep tries more than one
                tag += ", " + json.loads(rec.read_text())["request"]["model_id"].replace("eleven_text_to_sound_", "")
            c = {**c, "desc": tag + (f"; {c['desc']}" if c.get("desc") and "wording" not in c["desc"] else "")}
        trs.append(f"""<tr class="take" data-key="{key}" data-id="{c['id']}">
<td class="pick"><input type="radio" name="pick-{key}" id="pick-{key}-{c['id']}" value="{c['id']}" aria-label="Pick {E(c['label'])}"></td>
<td class="id"><button class="play" type="button" aria-label="Play {key} {E(c['label'])}"><span class="tri" aria-hidden="true"></span>{E(c['label'])}</button></td>
<td class="desc">{E(c['desc'])}</td><td class="num">{c['secs']:.2f}</td><td class="hears">{E(', '.join(h[:3]))}</td></tr>""")
    table = ""
    if trs:
        table = f"""<div class="tw"><table><thead><tr><th class="pick">Best</th><th>Take</th><th>What it is</th><th class="r">Length s</th><th>CLAP hears (raw)</th></tr></thead>
<tbody>{''.join(trs)}</tbody></table></div>
<label class="none"><input type="radio" name="pick-{key}" id="pick-{key}-none" value="none"> None of these is usable</label>"""
    cards.append(f"""<section class="card" id="{key}">
<div class="head"><h3>{key}</h3><span class="what">{E(row.get('what', ''))}</span><span class="mine" id="mine-{key}"></span></div>
{prev}<p class="changed">{E(changed)}</p>
{''.join(f'<p class="prompt"><b>Prompt {letters[t]}</b> {E(t)}</p>' for t in plist)}
{table}
<label class="improve-label" for="note-{key}">{'What should be better about your pick?' if trs else 'Anything to add?'}</label>
<textarea id="note-{key}" class="improve" rows="2" placeholder="e.g. lower still, shorter, less hiss, more weight at the start"></textarea>
<span class="saved" id="saved-{key}" aria-live="polite"></span>
</section>""")

page = (pathlib.Path(__file__).parent / "sfx-round.html").read_text()
page = (page.replace("__TITLE__", E(args.title)).replace("__SWEEP__", json.dumps(sweep))
        .replace("__CARDS__", "\n".join(cards))
        .replace("__CLIPS__", json.dumps(clips).replace("<", "\\u003c"))
        .replace("__COUNT__", str(len(man))))
out = pathlib.Path(args.out).expanduser()
out.write_text(page)
print(f"wrote {out} ({out.stat().st_size / 1e6:.1f} MB, {sum(len(v) for v in clips.values())} clips)")
