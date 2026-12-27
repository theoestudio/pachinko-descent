#!/bin/sh
# Runs before every job on a Switchyard place. `.godot` is gitignored, so the
# tree arrives without it; .yard.toml keeps it as a cache on the place, so
# this import only redoes what changed. Without the class cache, scripts that
# use another script's class_name fail to parse.
#
# Jobs of this repo on one place share the cache, so the import holds a lock
# and parallel sweeps wait for one import. An import that fails on its own
# (exit below 128) is not fatal, as with `make import`; one killed by a signal,
# usually the memory cap, would leave a half-imported project and a partial
# cache, so the job stops there.
set -e
mkdir -p /src/.godot
rc=0
flock /src/.godot/.yard-import.lock \
  godot --headless --path /src --import > /tmp/yard-import.log 2>&1 || rc=$?
if [ "$rc" -ge 128 ]; then
  tail -n 20 /tmp/yard-import.log >&2
  echo "yard-entry: godot --import was killed (exit $rc, signal $((rc - 128))); if it hit the memory cap, raise LOWPRIO_MEM" >&2
  exit "$rc"
fi
exec "$@"
