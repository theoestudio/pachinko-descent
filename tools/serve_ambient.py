"""Long audio (ambience beds) is served by the site, never packed.

serve(name, ogg) moves an encoded Ogg to web/ambient/<name>.<hash>.ogg, named by
its bytes so the site can let browsers keep it for good, and drops the file it
replaces. index_set(set, files) records a set's beds in data/ambient.json
({"<set>": ["<file>", ...]}), which the game packs and reads: scripts/sfx.gd plays a
set's beds in shuffled order, fetching each the first time it is wanted. Used by
tools/sfx-install.py (picked beds).
"""
import hashlib
import json
import pathlib
import shutil

REPO = pathlib.Path(__file__).resolve().parent.parent
DIR = REPO / "web/ambient"
INDEX = REPO / "data/ambient.json"


def serve(name, ogg):
    """Move the Ogg at `ogg` into web/ambient for `name`; returns its served file name."""
    ogg = pathlib.Path(ogg)
    DIR.mkdir(parents=True, exist_ok=True)
    file = f"{name}.{hashlib.sha256(ogg.read_bytes()).hexdigest()[:10]}.ogg"
    for old in DIR.glob(f"{name}.*.ogg"):
        if old.name != file and old.name.count(".") == 2:
            old.unlink()
    shutil.move(ogg, DIR / file)
    return file


def index_set(set_name, files):
    """List `files` (served names) as the beds of `set_name` in data/ambient.json."""
    index = json.loads(INDEX.read_text()) if INDEX.exists() else {}
    index[set_name] = list(files)
    INDEX.write_text(json.dumps(dict(sorted(index.items())), indent=1) + "\n")


def find(ref):
    """The file behind an audio reference such as "pop.wav": packed in audio/, or a
    served bed whose file name starts with the reference's stem."""
    packed = REPO / "assets/audio" / ref
    if packed.exists():
        return packed
    stem = pathlib.Path(ref).stem
    served = sorted(DIR.glob(f"{stem}.*.ogg"))
    return served[0] if served else packed
