# Pachinko Descent: Godot 4.7 (GDScript) + a Cloudflare Worker in web/.
# `make help` lists targets. GODOT must be the standard (non-.NET) build: the web
# export cannot run C#, and the .NET editor looks for .NET export templates.

GODOT ?= godot
# Mesa's GLX: on a machine with NVIDIA drivers Xvfb otherwise picks theirs and fails
# with BadAlloc in X_GLXMakeCurrent.
XVFB  := __GLX_VENDOR_LIBRARY_NAME=mesa xvfb-run -a -s "-screen 0 1920x1080x24"

.PHONY: help import test test-run selfplay selfplay-run shots shots-wide export sounds music art dev deploy hooks

help: ## Show this help
	@grep -E '^[a-z-]+:.*##' $(MAKEFILE_LIST) | awk -F ':.*## ' '{printf "  %-12s %s\n", $$1, $$2}'

import: ## Import assets and build the class cache (needed once after a fresh clone)
	@if [ -z "$$YARD_PLACE" ]; then $(GODOT) --headless --import >/dev/null 2>&1 || true; fi

test: ## Sim, board and telemetry checks, headless boot, plus Worker typecheck and tests
	LOWPRIO_MEM=2G lowprio $(MAKE) --no-print-directory test-run
	cd web && npm run typecheck && npm test --silent

test-run: import
	$(GODOT) --headless --script tests/run_tests.gd
	@# Boot the real game (autoloads, UI and view) for a few seconds: any script error fails.
	@! $(GODOT) --headless --quit-after 300 2>&1 | grep -E "SCRIPT ERROR|Parse Error|Failed to load script"

selfplay: ## Autopilot runs at three skill levels: busts, payouts per cash-out wave (ARGS="48 12")
	LOWPRIO_MEM=2G lowprio $(MAKE) --no-print-directory selfplay-run ARGS="$(ARGS)"

selfplay-run: import
	$(GODOT) --headless --script tests/selfplay.gd -- $(ARGS)

shots: import ## Screenshots of every screen at phone size into /tmp/pachinko/shots (virtual display)
	$(XVFB) $(GODOT) --rendering-driver opengl3 --resolution 390x844 res://tests/shot.tscn -- /tmp/pachinko/shots

shots-wide: import ## Same at desktop size into /tmp/pachinko/shots-wide
	$(XVFB) $(GODOT) --rendering-driver opengl3 --resolution 1440x900 res://tests/shot.tscn -- /tmp/pachinko/shots-wide

export: import ## Web export into build/web
	mkdir -p build/web
	find build/web -mindepth 1 -delete
	@# The editor can crash while shutting down after a successful export, so
	@# judge the result by the files rather than the exit code.
	-$(GODOT) --headless --export-release "Web" build/web/index.html >/dev/null 2>&1
	@test -s build/web/index.wasm && test -s build/web/index.pck && echo "exported build/web"

sounds: ## Re-render synth effects that have no picked take (none today)
	python3 tools/make-sounds.py

MUSIC_SRC ?= $(HOME)/Rime/games/pachinko-descent/music
music: ## Re-encode web/music and data/music.json from the Suno WAVs in MUSIC_SRC
	lowprio python3 tools/encode-music.py $(MUSIC_SRC)

art: ## Re-render assets/art from tools/art_src via Blender Cycles
	LOWPRIO_MEM=24G lowprio blender --background --python tools/render-art.py

dev: export ## Serve the web build through the Worker locally on :8787
	cd web && npm run dev

hooks: ## Turn on the tracked .githooks/pre-push gate for this clone
	git config core.hooksPath .githooks && chmod +x .githooks/pre-push

deploy: test export ## Ship to pachinko.twinspear.com
	cd web && broker exec --request --reason "deploy pachinko.twinspear.com" CLOUDFLARE_API_TOKEN CLOUDFLARE_ACCOUNT_ID -- npm run deploy
	@[ -n "$$YARD_TASK" ] || ! command -v yard >/dev/null 2>&1 || yard mark pachinko-web >/dev/null 2>&1 || true
