#!/usr/bin/env python3
"""Render sound-effect takes from a manifest through the ElevenLabs API.

A manifest is a JSON file of rows. Each row is one prompt, rendered `takes`
times into a staging directory (never into audio/: a take is a candidate until
Nate picks it by ear on a review page (tools/sfx-round.py)):

    {"id": "gale_wisp_hurt@plain-v2",   # staging name, unique in the file
     "key": "gale_wisp_hurt",           # the logical sound it is a take of
     "prompt": "...",
     "duration": 0.5,                   # 0.5 to 30 s; omit to let the model guess
     "loop": false,
     "prompt_influence": 0.3,           # 0 to 1; higher = closer to the prompt
     "model": "eleven_text_to_sound_v3",   # optional; v3 is the default
     "takes": 2}

Each take lands as <out>/<id>_<n>.wav with a <id>_<n>.json provenance record
beside it (prompt, every request parameter, date). The API has no seed, so a
render cannot be reproduced; the record is the provenance. Takes already on
disk are skipped, so a re-run only fills gaps.

The key never touches this file: run it under broker, which puts it in the
environment.

    broker exec --request --reason "render sfx takes" ELEVENLABS_API_KEY -- \\
        python3 tools/render-sfx.py tools/sfx-manifests/<file>.json --out <dir>
"""
import argparse, datetime, json, os, pathlib, time, urllib.error, urllib.request

API = "https://api.elevenlabs.io/v1/sound-generation"
REQUIRED = ("id", "key", "prompt", "takes")
# Nate (2026-11-29, after sweep 1): render on v3 unless a row names another model
MODEL = "eleven_text_to_sound_v3"

p = argparse.ArgumentParser()
p.add_argument("manifest")
p.add_argument("--out", required=True, help="staging directory, outside the repo")
p.add_argument("--only", action="append", default=[], help="row id to render (repeatable)")
p.add_argument("--format", default="wav_48000", help="API output_format")
p.add_argument("--dry-run", action="store_true")
args = p.parse_args()

rows = json.loads(pathlib.Path(args.manifest).read_text())
ids = [r["id"] for r in rows]
if len(ids) != len(set(ids)):
    raise SystemExit(f"duplicate row ids in {args.manifest}")
for r in rows:
    missing = [k for k in REQUIRED if k not in r]
    if missing:
        raise SystemExit(f"row {r.get('id')!r} lacks {missing}")
unknown = set(args.only) - set(ids)
if unknown:
    raise SystemExit(f"--only names rows not in the manifest: {sorted(unknown)}")
if args.only:
    rows = [r for r in rows if r["id"] in args.only]

out = pathlib.Path(args.out).expanduser()
if pathlib.Path(__file__).resolve().parent.parent in out.resolve().parents:
    raise SystemExit("--out must be a staging directory outside the repo (~/Rime/games/pachinko-descent/sfx/raw)")
out.mkdir(parents=True, exist_ok=True)

key = os.environ.get("ELEVENLABS_API_KEY")
if not key and not args.dry_run:
    raise SystemExit("ELEVENLABS_API_KEY is not set: run under broker exec")

seconds = 0.0
for r in rows:
    body = {"text": r["prompt"], "model_id": r.get("model", MODEL), "loop": r.get("loop", False)}
    if "duration" in r:
        body["duration_seconds"] = r["duration"]
    if "prompt_influence" in r:
        body["prompt_influence"] = r["prompt_influence"]
    for n in range(1, r["takes"] + 1):
        wav = out / f"{r['id']}_{n}.wav"
        if wav.exists():
            rec = wav.with_suffix(".json")
            old = json.loads(rec.read_text())["request"] if rec.exists() else body
            if old.get("text") != body["text"] or old.get("model_id") != body["model_id"]:
                raise SystemExit(f"{wav.name} is on disk from another prompt or model: give row {r['id']!r} a new id")
            print(f"skip   {wav.name}")
            continue
        if args.dry_run:
            print(f"would  {wav.name}  {body}")
            continue
        req = urllib.request.Request(
            f"{API}?output_format={args.format}",
            data=json.dumps(body).encode(),
            headers={"xi-api-key": key, "Content-Type": "application/json"},
        )
        # the account allows 5 requests in flight, so batches run side by side
        # wait their turn on a 429 rather than dying; a 5xx or a dropped
        # connection gets a few retries too
        for attempt in range(60):
            try:
                with urllib.request.urlopen(req, timeout=120) as resp:
                    audio = resp.read()
                    headers = dict(resp.headers)
                break
            except urllib.error.HTTPError as e:
                detail = e.read().decode(errors="replace")
                if e.code == 429 or (e.code >= 500 and attempt < 5):
                    time.sleep(min(30, 3 + 2 * attempt))
                    continue
                raise SystemExit(f"{wav.name}: HTTP {e.code}: {detail}")
            except (urllib.error.URLError, TimeoutError) as e:
                if attempt >= 5:
                    raise SystemExit(f"{wav.name}: {e}")
                time.sleep(5)
        else:
            raise SystemExit(f"{wav.name}: still rate-limited after 60 tries")
        wav.write_bytes(audio)
        record = {
            "id": r["id"], "key": r["key"], "take": n,
            "request": {**body, "output_format": args.format},
            "rendered": datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds"),
            "request_id": headers.get("request-id"),
            "character_cost": headers.get("character-cost"),
        }
        wav.with_suffix(".json").write_text(json.dumps(record, indent=2) + "\n")
        seconds += r.get("duration", 0)
        print(f"render {wav.name}  cost={record['character_cost']}")
print(f"done ({seconds:.1f} s of set-duration audio rendered)")
