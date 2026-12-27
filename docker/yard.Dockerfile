# The environment Pachinko Descent's heavy jobs run in on a Switchyard place
# (.yard.toml): Godot at the project's version and make. No game code is in
# it; the run mounts the synced tree at /src. There is no X server, GL, broker
# or ~/Rime here, so jobs that render (shots), `make music`, `make export` and
# `make deploy` stay on the desktop.

FROM debian:trixie-slim
ARG GODOT_VERSION=4.7.2
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl unzip make libfontconfig1 \
 && curl -fsSL -o /tmp/godot.zip \
    "https://github.com/godotengine/godot/releases/download/${GODOT_VERSION}-stable/Godot_v${GODOT_VERSION}-stable_linux.x86_64.zip" \
 && unzip -q /tmp/godot.zip -d /tmp/godot \
 && install -m 755 "/tmp/godot/Godot_v${GODOT_VERSION}-stable_linux.x86_64" /usr/local/bin/godot \
 && rm -rf /tmp/godot /tmp/godot.zip /var/lib/apt/lists/* \
 && command -v flock

COPY --chmod=755 docker/lowprio.sh /usr/local/bin/lowprio
COPY --chmod=755 docker/yard-entry.sh /usr/local/bin/yard-entry
ENTRYPOINT ["yard-entry"]
