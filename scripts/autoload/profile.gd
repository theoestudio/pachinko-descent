extends Node
## Local settings and the player's own record, saved to user:// (IndexedDB on the web).
## Nothing here leaves the device; Telemetry sends its own coarse, identifier-free row.

const PATH := "user://pachinko.cfg"

signal changed

var sound := true
var music := true
var seen_rules := false
## {runs, cashed, best, best_wave}
var arcade := {runs = 0, cashed = 0, best = 0, best_wave = 0}
## Run number -> {payout, waves (cleared), outcome, nets: Array[int], floor}. Only
## the first finished attempt counts. Records from before the floors have no floor.
var daily := {}
## Challenges met (id -> the daily number of the day it was met) and the comp
## points they paid (Challenges).
var challenges := {}
var comps := 0
## The arcade launcher picked on the menu (Club.LAUNCHERS).
var launcher := &"classic"

var path := PATH
var _cfg := ConfigFile.new()


func _ready() -> void:
	load_file()


func load_file() -> void:
	_cfg = ConfigFile.new()
	if _cfg.load(path) != OK:
		return
	sound = _cfg.get_value("settings", "sound", true)
	music = _cfg.get_value("settings", "music", true)
	seen_rules = _cfg.get_value("settings", "seen_rules", false)
	arcade.merge(_cfg.get_value("record", "arcade", {}), true)
	var raw_daily: Variant = _cfg.get_value("record", "daily", {})
	daily = {}
	if raw_daily is Dictionary:
		for k in raw_daily:
			daily[int(k)] = raw_daily[k]
	var raw_ch: Variant = _cfg.get_value("record", "challenges", {})
	challenges = {}
	if raw_ch is Dictionary:
		for k in raw_ch:
			challenges[StringName(k)] = int(raw_ch[k])
	comps = _cfg.get_value("record", "comps", 0)
	launcher = StringName(_cfg.get_value("settings", "launcher", "classic"))


func save() -> void:
	_cfg.set_value("settings", "sound", sound)
	_cfg.set_value("settings", "music", music)
	_cfg.set_value("settings", "seen_rules", seen_rules)
	_cfg.set_value("record", "arcade", arcade)
	_cfg.set_value("record", "daily", daily)
	_cfg.set_value("record", "challenges", challenges)
	_cfg.set_value("record", "comps", comps)
	_cfg.set_value("settings", "launcher", String(launcher))
	var err := _cfg.save(path)
	if err != OK:
		push_error("could not save profile: %s" % error_string(err))
	changed.emit()


## Returns true when this run set a new best payout.
func record_arcade(payout: int, cleared: int, cashed: bool) -> bool:
	arcade.runs += 1
	if cashed:
		arcade.cashed += 1
	var best := payout > int(arcade.best)
	arcade.best = maxi(int(arcade.best), payout)
	arcade.best_wave = maxi(int(arcade.best_wave), cleared)
	save()
	return best


func has_daily(number: int) -> bool:
	return daily.has(number)


## Returns true when this was the official (first) attempt.
func record_daily(number: int, result: Dictionary) -> bool:
	if daily.has(number):
		return false
	daily[number] = result
	save()
	return true


## Whether a saved daily result was a cash-out rather than a bust. Older records
## without an outcome field fall back to payout > 0.
static func is_cashed(r: Dictionary) -> bool:
	var outcome := str(r.get("outcome", ""))
	if outcome != "":
		return outcome == "cashed"
	return int(r.get("payout", 0)) > 0


## Consecutive daily runs cashed out ending today (or yesterday, if today is unplayed).
func daily_streak(today: int) -> int:
	var n := today if daily.has(today) else today - 1
	var streak := 0
	while daily.has(n) and is_cashed(daily[n]):
		streak += 1
		n -= 1
	return streak


func daily_totals() -> Dictionary:
	var played := daily.size()
	var cashed := 0
	var best := 0
	for r: Dictionary in daily.values():
		if is_cashed(r):
			cashed += 1
		best = maxi(best, int(r.get("payout", 0)))
	return {played = played, cashed = cashed, best = best}


## Marks challenges met and pays their comp points; returns the ones met for the
## first time.
func record_challenges(ids: Array[StringName], today: int) -> Array[StringName]:
	var fresh: Array[StringName] = []
	for id in ids:
		if not challenges.has(id) and Challenges.ALL.has(id):
			challenges[id] = today
			comps += Challenges.comps_of(id)
			fresh.append(id)
	if not fresh.is_empty():
		save()
	return fresh


## The last `days` dailies up to `today`, oldest first: {number, played, payout,
## outcome, waves (cleared), floor (0 when unknown)}.
func daily_history(today: int, days := 14) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for n in range(today - days + 1, today + 1):
		if n < 1:
			continue
		var r: Dictionary = daily.get(n, {})
		out.append({
			number = n, played = not r.is_empty(), payout = int(r.get("payout", 0)),
			outcome = str(r.get("outcome", "")), waves = int(r.get("waves", 0)), floor = int(r.get("floor", 0)),
		})
	return out


## Adds a finished run's comp points (Club.run_comps).
func add_comps(n: int) -> void:
	if n > 0:
		comps += n
		save()


## The picked launcher if the club still allows it, else Classic.
func arcade_launcher() -> StringName:
	return launcher if Club.unlocked(launcher, comps) else &"classic"


## Moves the arcade pick to the next unlocked launcher.
func next_launcher() -> void:
	var ids := Club.LAUNCHER_ORDER.filter(func(id: StringName) -> bool: return Club.unlocked(id, comps))
	launcher = ids[(ids.find(arcade_launcher()) + 1) % ids.size()]
	save()
