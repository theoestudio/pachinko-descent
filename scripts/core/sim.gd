class_name Sim
extends RefCounted
## One run of Pachinko Descent as plain data, stepped at a fixed 60 Hz. The House
## (the invaders) marches down; every one you shoot drops balls through the pins.
## Pockets pay balls into your tray, the start chucker spins the reels, and the
## tray is both your ammunition and your score. No nodes: the view reads this, and
## the tests and the autopilot drive it headless.
##
## Everything random comes from the run's seed, split into streams so the board,
## each wave's formation and the reel outcomes do not depend on how you play.

enum Phase { PLAYING, CLEARED, SETTLED, BUST, CASHED }
## The House's pieces. The first three are the launch game's; the rest arrive on
## the lower floors (docs/descent.md): a chip stack sheds a layer and a ball per
## hit, a dealt card dives at the launcher, a loaded die rerolls its pips (its hits
## left; hits taken stick, so it breaks when it rolls no more pips than it has
## taken hits), a roulette disc glances bolts off except through its gap, and a bandit
## spins its reels and fires a volley on three of a kind.
enum Kind { CHIP, DIE, CARD, STACK, DEALT, LOADED, DISC, BANDIT }

const KIND_NAMES := ["Chip", "Die", "Card", "Chip stack", "Dealt card", "Loaded die", "Roulette disc", "Bandit"]
const KIND_HP := [1, 2, 1, 3, 1, 3, 1, 2]
## Balls a break drops (a chip stack also drops one for each layer it sheds).
const KIND_BALLS := [1, 2, 1, 1, 1, 2, 2, 2]
## How likely a piece at the front is to be the one that fires.
const KIND_FIRE := [1.0, 1.0, 2.6, 1.0, 1.6, 1.0, 1.0, 0.4]
## The launch piece each new one is drawn and sounded like until it has art.
const BASE_KIND := [0, 1, 2, 0, 2, 1, 0, 2]
class Invader:
	## Where the piece sits from the formation's origin, and on a turning shape the
	## oval it travels and its angle on it before any turn (Formations.Slot).
	var home: Vector2
	var radius := Vector2.ZERO
	var angle := 0.0
	var row: int
	var kind: int
	var hp: int
	var gold := false
	var alive := true
	## A dealt card's dive: progress 0..1 while diving, -1 in the formation; where
	## it left from and the launcher x it aims at.
	var dive := -1.0
	var dive_from := Vector2.ZERO
	var dive_x := 0.0
	## A loaded die's, a disc's and a bandit's clocks: seconds to the next reroll
	## or pull, and a disc's turn (its gap faces this angle).
	var clock := 0.0
	var spin := 0.0
	## Hits a loaded die has taken: they stick through its rerolls.
	var dmg := 0
	## A bandit's last pull, three symbols 0..3.
	var reels := PackedInt32Array([0, 1, 2])
	## Seconds since last hit, for the view's flash.
	var hit_t := 9.0


class Ball:
	var pos: Vector2
	var vel: Vector2
	var gold := false
	var age := 0.0
	## Where the ball was when it last made progress (see _stalled), and how long ago.
	var anchor: Vector2
	var still := 0.0
	var kicks := 0
	## It has struck a gold pin (and been paid for it).
	var struck := false


class Bolt:
	var pos: Vector2
	var vel: Vector2
	var pierce := false
	var last_hit: Object = null


var run_seed := 0
## The floor's board: each floor has its own, built when the run reaches it.
var board: Board
var board_floor := 0
var wave := 0
## The last wave this run may ride to: Tune.VAULT_WAVE for the daily, which ends
## when the House breaks; Tune.MAX_WAVE for arcade, which goes on into After Hours.
var last_wave := Tune.MAX_WAVE
var tray := 0
var phase := Phase.PLAYING
## "invaded" or "empty" once the run is bust.
var bust_reason := ""
var time := 0.0

var ship_x := Tune.W / 2.0
var ship_vx := 0.0
var cool := 0.0
var invuln := 0.0
var shield := false
var _dry := false

var bolts: Array[Bolt] = []
var invaders: Array[Invader] = []
## Centre of the column-0, row-0 slot; every invader sits on the grid from here.
var origin := Vector2()
var march_dir := 1.0
## The wave's Formations shape, and how far a turning shape has turned (radians).
var shape := Formations.GRID
var turn := 0.0
## Seconds until the next dealt card dives.
var _dive_t := 0.0
## The guard wave's boss (Bosses), or null.
var boss: Bosses.Boss = null
var shots := PackedVector2Array()
var _fire_t := 0.0

var balls: Array[Ball] = []

var saucer_on := false
var saucer_x := 0.0
var saucer_dir := 1.0
var _saucer_t := 0.0

var holds := 0
## The spin on the reels now: {} or Reels.roll() plus {t, len, stopped}.
var spin := {}
var last_symbols := PackedInt32Array([Reels.Sym.SEVEN, Reels.Sym.BAR, Reels.Sym.CHERRY])

## The kill chain: bolt kills each within Tune.CHAIN_WINDOW of the last, and
## seconds since the last one.
var chain := 0
var _chain_t := 99.0

var fever_t := 0.0
var spread_t := 0.0
var pierce_t := 0.0
var magnet_t := 0.0

## Things that happened during the last step, for sound and effects:
## {kind: StringName, pos?: Vector2, ...}
var events: Array[Dictionary] = []

## Totals for the result screen and telemetry.
var stats := {
	shots = 0, kills = 0, hits = 0, spins = 0, fevers = 0, prizes = 0,
	pocketed = 0, caught = 0, drained = 0, peak = 0, saucers = 0,
	bought = 0, spent = 0,
	## Tray change over each finished wave, bonus included.
	waves = [],
}
var clear_bonus := 0
var wave_start_tray := 0

## The cashier (Fixtures): what this run has bought, id -> stacks, and what it
## paid for each; buys so far (prices grow with them); this visit's offers (an
## empty StringName once bought) and rerolls.
var fixtures := {}
var paid := {}
var buys := 0
var offers: Array[StringName] = []
var rerolls := 0
var _insured := false
var _volleys := 0

## The launcher (Club.LAUNCHERS) and the cashier's pool (Fixtures.ORDER plus the
## club's fixtures in arcade). Set before the first step; the daily keeps both.
var launcher := &"classic"
var pool: Array[StringName] = Fixtures.ORDER.duplicate()

var _rng := RandomNumberGenerator.new()
var _reel_rng := RandomNumberGenerator.new()
var _pin_events := 0


static func create(seed_value: int) -> Sim:
	var s := Sim.new()
	s.run_seed = seed_value
	s._rng.seed = mix(seed_value, 1)
	s._reel_rng.seed = mix(seed_value, 2)
	s.tray = Tune.START_BALLS
	s.stats.peak = s.tray
	s.start_wave(1)
	return s


## A 32-bit splitmix-style hash of (seed, stream).
static func mix(a: int, b: int) -> int:
	var z := (a * 0x9E3779B9 + b * 0x7F4A7C15 + 0x632BE5AB) & 0xFFFFFFFF
	z = ((z ^ (z >> 16)) * 0x85EBCA6B) & 0xFFFFFFFF
	z = ((z ^ (z >> 13)) * 0xC2B2AE35) & 0xFFFFFFFF
	return z ^ (z >> 16)


func start_wave(n: int) -> void:
	wave = n
	phase = Phase.PLAYING
	wave_start_tray = tray
	clear_bonus = 0
	offers.clear()
	_insured = false
	invaders.clear()
	shots.clear()
	saucer_on = false
	_enter_floor(Floors.floor_of(n))
	chain = 0
	_chain_t = 99.0
	var wrng := RandomNumberGenerator.new()
	wrng.seed = mix(run_seed, 100 + n)
	var plan := Floors.plan(n, wrng)
	var shape_id := Floors.shape(n, wrng)
	var bid := Bosses.for_wave(n)
	boss = Bosses.make(bid) if bid >= 0 else null
	form(Formations.ESCORT if boss else shape_id, plan)
	var golds := 2 + n / 3 + (Tune.GUARD_GOLDS if Floors.is_guard(n) else 0) + Fixtures.GOLD_LEAF * level(&"gold_leaf")
	for i in golds:
		invaders[wrng.randi_range(0, invaders.size() - 1)].gold = true
	origin = Vector2((Tune.W - (Tune.COLS - 1) * Tune.CELL.x) / 2.0,
		Tune.FORMATION_TOP + Floors.start_drop(n))
	march_dir = 1.0 if wrng.randf() < 0.5 else -1.0
	_fire_t = _fire_gap() * 1.5
	_saucer_t = _saucer_gap(wrng)


## Builds floor `f`'s board when the run arrives on it. Each floor's board has its
## own seeded stream (the Lobby keeps the run's first board stream), so a floor's
## board depends only on the run's seed, never on the way down.
func _enter_floor(f: int) -> void:
	if board != null and f == board_floor:
		return
	board = board_for(run_seed, f)
	board_floor = f
	# A fever running across the elevator keeps the new attacker open.
	board.attacker().open = fever_t > 0.0


## The board floor `f` of the run seeded `seed_value` gets.
static func board_for(seed_value: int, f: int) -> Board:
	var rng := RandomNumberGenerator.new()
	rng.seed = mix(seed_value, 3 if f == 1 else 50 + f)
	return Board.build(rng, f)


## Lays out the House in `shape_id`, kinds by plan row (Floors.plan). start_wave
## calls it; the tests call it to try every shape.
func form(shape_id: StringName, plan: Array) -> void:
	shape = shape_id
	turn = 0.0
	invaders.clear()
	for slot in Formations.slots(shape):
		var inv := Invader.new()
		inv.home = slot.home
		inv.radius = slot.radius
		inv.angle = slot.angle
		inv.row = slot.row
		inv.kind = Floors.kind_at(plan[slot.row], slot.col)
		inv.hp = KIND_HP[inv.kind]
		inv.clock = _rng.randf_range(0.5, 1.0) * (Tune.BANDIT_GAP if inv.kind == Kind.BANDIT else Tune.LOADED_REROLL)
		inv.spin = _rng.randf_range(0.0, TAU)
		invaders.append(inv)
	_dive_t = Tune.DIVE_GAP


func next_wave() -> void:
	if can_ride():
		start_wave(wave + 1)


## Whether the settled run may go on to another wave.
func can_ride() -> bool:
	return phase == Phase.SETTLED and wave < mini(last_wave, Tune.MAX_WAVE)


func floor_number() -> int:
	return Floors.floor_of(wave)


func wave_in_floor() -> int:
	return Floors.wave_in_floor(wave)


## The settled wave was its floor's guard: the floor is cleared.
func floor_cleared() -> bool:
	return Floors.is_guard(wave) and phase in [Phase.CLEARED, Phase.SETTLED, Phase.CASHED]


## The Vault's guard is down: the House is broken.
func broke_house() -> bool:
	return wave == Tune.VAULT_WAVE and phase in [Phase.CLEARED, Phase.SETTLED, Phase.CASHED]


## What clearing wave `n` pays, before Comps, interest and the Vault.
static func clear_bonus_for(n: int) -> int:
	var bonus := Tune.CLEAR_BONUS + Tune.CLEAR_BONUS_PER_WAVE * (n - 1)
	return bonus * (Tune.GUARD_BONUS_MULT if Floors.is_guard(n) else 1)


## What clearing wave `n` pays this run, Comps included (interest comes on top).
func clear_bonus_at(n: int) -> int:
	var bonus := clear_bonus_for(n)
	if level(&"comps") > 0:
		bonus = roundi(bonus * Fixtures.COMPS_MULT)
	return bonus


# --- the cashier ---------------------------------------------------------------

## Stacks of a fixture this run has bought.
func level(id: StringName) -> int:
	return fixtures.get(id, 0)


func price(id: StringName) -> int:
	return roundi(Fixtures.ALL[id].price * pow(Fixtures.PRICE_GROWTH, buys))


func reroll_price() -> int:
	return Fixtures.REROLL_PRICE << rerolls


func sell_price(id: StringName) -> int:
	return int(paid.get(id, 0) * Fixtures.SELL_SHARE)


func shot_cost() -> int:
	return Tune.SHOT_COST * (2 if launcher == &"twin" else 1)


func can_reroll() -> bool:
	return can_ride() and tray - reroll_price() >= shot_cost()


## Whether offer `i` can be bought now: settled with a next wave, on sale,
## affordable without leaving less than a shot, a slot free (or already owned
## and not maxed).
func can_buy(i: int) -> bool:
	if not can_ride() or i < 0 or i >= offers.size() or offers[i] == &"":
		return false
	var id := offers[i]
	if level(id) >= Fixtures.ALL[id].stacks or tray - price(id) < shot_cost():
		return false
	return fixtures.has(id) or fixtures.size() < Fixtures.SLOTS


func buy(i: int) -> bool:
	if not can_buy(i):
		return false
	var id := offers[i]
	var cost := price(id)
	tray -= cost
	fixtures[id] = level(id) + 1
	paid[id] = paid.get(id, 0) + cost
	buys += 1
	offers[i] = &""
	stats.bought += 1
	stats.spent += cost
	_emit(&"bought", {id = id, cost = cost})
	return true


func sell(id: StringName) -> bool:
	if not can_ride() or not fixtures.has(id):
		return false
	var back := sell_price(id)
	tray += back
	stats.peak = maxi(stats.peak, tray)
	fixtures.erase(id)
	paid.erase(id)
	_emit(&"sold", {id = id, back = back})
	return true


func reroll() -> bool:
	if not can_reroll():
		return false
	var cost := reroll_price()
	tray -= cost
	stats.spent += cost
	rerolls += 1
	_draw_offers()
	_emit(&"reroll")
	return true


## This visit's offers, from a stream seeded by the run, the wave and the reroll,
## so everyone on the same daily sees the same first offers at each wave.
func _draw_offers() -> void:
	var orng := RandomNumberGenerator.new()
	orng.seed = mix(run_seed, 1000 + wave * 64 + rerolls)
	var open: Array[StringName] = []
	for id in pool:
		if level(id) < Fixtures.ALL[id].stacks:
			open.append(id)
	offers.clear()
	for i in mini(Fixtures.OFFERS, open.size()):
		offers.append(open.pop_at(orng.randi_range(0, open.size() - 1)))


func max_holds() -> int:
	return Tune.MAX_HOLDS + Fixtures.DEEP_HOLDS * level(&"deep_holds")


func fever_len() -> float:
	return Tune.FEVER_TIME + Fixtures.LONG_FEVER * level(&"long_fever")


func power_len() -> float:
	return Tune.POWER_TIME * (Fixtures.STICKY_PRIZES if level(&"sticky_prizes") > 0 else 1.0)


func _pocket_pay(pk: Dictionary) -> int:
	match pk.kind:
		Board.Pocket.START:
			return pk.pay + Fixtures.BENT_NAIL * level(&"bent_nail")
		Board.Pocket.SIDE:
			return pk.pay + level(&"side_comps")
		Board.Pocket.TULIP:
			return pk.pay + 3 * level(&"tulip_bonus")
	return pk.pay


func pocket_pay(pk: Dictionary) -> int:
	return _pocket_pay(pk)


func insurance_ready() -> bool:
	return level(&"insurance") > 0 and not _insured


func pierce_primed() -> bool:
	return (level(&"piercing_tips") > 0 and (_volleys + 1) % Fixtures.PIERCE_EVERY == 0) \
		or (launcher == &"lancer" and (_volleys + 1) % Club.LANCER_EVERY == 0)


func cash_out() -> void:
	if phase == Phase.SETTLED:
		phase = Phase.CASHED


func is_over() -> bool:
	return phase == Phase.BUST or phase == Phase.CASHED


## What the run pays: the tray if cashed out, nothing if bust.
func payout() -> int:
	return tray if phase == Phase.CASHED else 0


func invader_pos(inv: Invader) -> Vector2:
	return invader_pos_at(inv, 0.0)


## Where a piece will be in `t` seconds if the formation keeps marching and turning
## the way it is (no edge in between): for aiming.
func invader_pos_at(inv: Invader, t: float) -> Vector2:
	if inv.dive >= 0.0:
		return _dive_pos(inv)
	var a := inv.angle + turn
	var o := origin
	if t > 0.0:
		o.x += march_dir * march_speed() * t
		if Formations.turns(shape):
			a += Tune.RING_TURN * march_dir * t
	return o + inv.home + Vector2(cos(a) * inv.radius.x, sin(a) * inv.radius.y)


func alive_count() -> int:
	var n := 0
	for inv in invaders:
		if inv.alive:
			n += 1
	return n


func tray_half() -> float:
	var bonus := Fixtures.WIDE_CUP * level(&"wide_cup")
	var half := Tune.TRAY_HALF + bonus
	if launcher == &"twin":
		half *= Club.TWIN_CUP
	elif launcher == &"lancer":
		half *= Club.LANCER_CUP
	return maxf(half, Tune.TRAY_HALF_MAGNET + bonus) if magnet_t > 0.0 or launcher == &"magnet" else half


func march_speed() -> float:
	var dead := 1.0 - float(alive_count()) / float(invaders.size())
	return (Tune.MARCH_SPEED + Tune.MARCH_SPEED_PER_WAVE * (wave - 1)) * (1.0 + Tune.RUSH * dead * dead)


func _fire_gap() -> float:
	return maxf(Tune.FIRE_GAP - Tune.FIRE_GAP_PER_WAVE * (wave - 1), Tune.FIRE_GAP_MIN)


func _emit(kind: StringName, data := {}) -> void:
	data.kind = kind
	events.append(data)


# --- the step ----------------------------------------------------------------

## `move` is -1..1 from keys; `target` is a board x to steer toward (pointer), or
## NAN for none. `fire` holds the trigger.
func step(move: float, target: float, fire: bool) -> void:
	events.clear()
	if is_over():
		return
	var dt := Tune.STEP
	time += dt
	_pin_events = 0
	var playing := phase == Phase.PLAYING

	var before := ship_x
	if not is_nan(target):
		ship_x = move_toward(ship_x, target, Tune.SHIP_SPEED * dt)
	else:
		ship_x += clampf(move, -1.0, 1.0) * Tune.SHIP_SPEED * dt
	ship_x = clampf(ship_x, Tune.LEFT + Tune.SHIP_HALF, Tune.RIGHT - Tune.SHIP_HALF)
	ship_vx = (ship_x - before) / dt

	cool -= dt
	invuln -= dt
	if playing:
		_chain_t += dt
		_tick_powers(dt)
		if fire:
			_fire()
		else:
			_dry = false
	_move_bolts(dt)
	if playing:
		_march(dt)
		_tick_pieces(dt)
		if boss_alive():
			_tick_boss(dt)
		_enemy_fire(dt)
	_move_shots(dt)
	if playing:
		_move_saucer(dt)
	_move_balls(dt)
	for s in board.spinners:
		s.angle = fmod(s.angle + s.spin * dt, TAU)
	if playing:
		_run_reels(dt)
	for inv in invaders:
		inv.hit_t += dt
	_check_phase()
	stats.peak = maxi(stats.peak, tray)


func _tick_powers(dt: float) -> void:
	if fever_t > 0.0:
		fever_t -= dt
		if fever_t <= 0.0:
			board.attacker().open = false
			_emit(&"fever_end")
	spread_t = maxf(spread_t - dt, 0.0)
	pierce_t = maxf(pierce_t - dt, 0.0)
	magnet_t = maxf(magnet_t - dt, 0.0)


func _fire() -> void:
	var fever := fever_t > 0.0
	var twin := launcher == &"twin"
	var limit := (Tune.MAX_BOLTS_RAPID if fever else Tune.MAX_BOLTS) + level(&"twin_barrel")
	if twin:
		limit *= 2
	var spread := spread_t > 0.0
	if spread:
		limit *= 3
	if cool > 0.0 or bolts.size() >= limit:
		return
	var cost := shot_cost()
	if not fever and tray < cost:
		if not _dry:
			_dry = true
			_emit(&"dry")
		return
	if not fever:
		tray -= cost
	_volleys += 1
	var tipped := level(&"piercing_tips") > 0 and _volleys % Fixtures.PIERCE_EVERY == 0
	tipped = tipped or (launcher == &"lancer" and _volleys % Club.LANCER_EVERY == 0)
	var muzzle := Vector2(ship_x, Tune.SHIP_Y - 22)
	var angles := [0.0]
	if spread:
		angles = [-0.16, 0.0, 0.16]
	var offsets := [-Club.TWIN_GAP, Club.TWIN_GAP] if twin else [0.0]
	for a: float in angles:
		for dx: float in offsets:
			var b := Bolt.new()
			b.pos = muzzle + Vector2(dx, 0)
			b.vel = Vector2(sin(a), -cos(a)) * Tune.BOLT_SPEED
			b.pierce = pierce_t > 0.0 or tipped
			bolts.append(b)
	cool = (Tune.BOLT_COOLDOWN_RAPID if fever else Tune.BOLT_COOLDOWN) * pow(Fixtures.QUICK_RELOAD, level(&"quick_reload"))
	if launcher == &"magnet":
		cool *= Club.MAGNET_COOLDOWN
	stats.shots += 1
	_emit(&"fire", {pos = muzzle, free = fever})


func _move_bolts(dt: float) -> void:
	var keep: Array[Bolt] = []
	for b in bolts:
		b.pos += b.vel * dt
		var gone := b.pos.y < 70.0 or b.pos.x < Tune.LEFT or b.pos.x > Tune.RIGHT
		# Bolts meet House shots head-on and both burst.
		if not gone:
			for i in shots.size():
				if absf(shots[i].x - b.pos.x) < 9.0 and absf(shots[i].y - b.pos.y) < 16.0:
					_emit(&"clash", {pos = shots[i]})
					shots.remove_at(i)
					gone = not b.pierce
					break
		if not gone and boss_alive():
			gone = _bolt_hits_boss(b)
		if not gone:
			gone = _bolt_hits_invader(b)
		if not gone and saucer_on and absf(b.pos.x - saucer_x) < 30.0 and absf(b.pos.y - Tune.SAUCER_Y) < 14.0:
			_kill_saucer()
			gone = true
		# Passing through a shut tulip springs it open.
		for pk in board.pockets:
			if pk.kind == Board.Pocket.TULIP and not pk.open and absf(b.pos.x - pk.pos.x) < 16.0 and absf(b.pos.y - pk.pos.y) < 14.0:
				pk.open = true
				_emit(&"tulip", {pos = pk.pos, open = true})
		if not gone:
			keep.append(b)
	bolts = keep


func _bolt_hits_invader(b: Bolt) -> bool:
	for inv in invaders:
		if not inv.alive or inv == b.last_hit:
			continue
		var p := invader_pos(inv)
		if absf(b.pos.x - p.x) < Tune.INVADER_HALF.x + 3.0 and absf(b.pos.y - p.y) < Tune.INVADER_HALF.y + 8.0:
			b.last_hit = inv
			if inv.kind == Kind.DISC and not disc_open(inv, b.vel):
				# Off the rim: the bolt glances away sideways and flies on.
				var side := signf(b.pos.x - p.x)
				if side == 0.0:
					side = 1.0 if _rng.randf() < 0.5 else -1.0
				b.vel = Vector2(side * 0.8, -0.6).normalized() * b.vel.length()
				_emit(&"glance", {pos = p})
				return false
			inv.hp -= 1
			inv.dmg += 1
			inv.hit_t = 0.0
			if inv.hp <= 0:
				_kill(inv, p)
				_chain_kill(p)
			else:
				if inv.kind == Kind.STACK:
					_drop(p + Vector2(0, 6), inv.gold)
				_emit(&"dent", {pos = p, type = inv.kind, hp = inv.hp})
			return not b.pierce
	return false


func _kill(inv: Invader, p: Vector2) -> void:
	inv.alive = false
	stats.kills += 1
	_emit(&"kill", {pos = p, type = inv.kind, gold = inv.gold, row = inv.row})
	for i in KIND_BALLS[inv.kind]:
		_drop(p + Vector2(_rng.randf_range(-8, 8), _rng.randf_range(-4, 4)), inv.gold)


## A bolt broke a piece: the chain grows if it came within CHAIN_WINDOW of the
## last, and every CHAIN_STEP-th link pays CHAIN_PAY.
## Each link from the second on emits `chain` with its count and pay (often 0).
func _chain_kill(p: Vector2) -> void:
	chain = chain + 1 if _chain_t <= Tune.CHAIN_WINDOW else 1
	_chain_t = 0.0
	if chain < 2:
		return
	var pay := Tune.CHAIN_PAY if chain % Tune.CHAIN_STEP == 0 else 0
	tray += pay
	_emit(&"chain", {pos = p, n = chain, pay = pay})


func _drop(p: Vector2, gold: bool) -> void:
	var ball := Ball.new()
	ball.pos = p
	ball.anchor = p
	ball.vel = Vector2(_rng.randf_range(-70, 70), _rng.randf_range(-90, -10))
	ball.gold = gold
	balls.append(ball)


func _march(dt: float) -> void:
	var lo := INF
	var hi := -INF
	var bottom := -INF
	# A turning piece counts its whole oval, so the turn alone never bumps the
	# formation off an edge or over the line.
	for inv in invaders:
		if inv.alive and inv.dive < 0.0:
			var c := origin + inv.home
			lo = minf(lo, c.x - inv.radius.x)
			hi = maxf(hi, c.x + inv.radius.x)
			bottom = maxf(bottom, c.y + inv.radius.y)
	if boss_alive():
		bottom = maxf(bottom, boss_pos().y + Bosses.HALF[boss.id].y)
		if lo == INF:
			# The escort is gone: the boss comes down on its own.
			origin.y += Tune.BOSS_SINK * dt
			if bottom >= Tune.INVADED_Y:
				phase = Phase.BUST
				bust_reason = "invaded"
			return
	if bottom == -INF:
		return
	if Formations.turns(shape):
		turn = fmod(turn + Tune.RING_TURN * march_dir * dt, TAU)
	origin.x += march_dir * march_speed() * dt
	var edge := Tune.INVADER_HALF.x + 6.0
	if (march_dir > 0.0 and hi + march_dir * march_speed() * dt > Tune.RIGHT - edge) or \
			(march_dir < 0.0 and lo + march_dir * march_speed() * dt < Tune.LEFT + edge):
		march_dir = -march_dir
		origin.y += Tune.MARCH_DROP * (Tune.RING_DROP if Formations.turns(shape) else 1.0)
		_emit(&"drop")
	if bottom + Tune.INVADER_HALF.y >= Tune.INVADED_Y:
		phase = Phase.BUST
		bust_reason = "invaded"


func _enemy_fire(dt: float) -> void:
	_fire_t -= dt
	if _fire_t > 0.0:
		return
	_fire_t = _fire_gap() * _rng.randf_range(0.6, 1.35)
	if shots.size() >= Tune.SHOTS_MAX_BASE + wave / Tune.SHOTS_PER_WAVES:
		return
	var lowest := _front()
	if lowest.is_empty():
		return
	var shooter: Invader
	if _rng.randf() < 0.35:
		var best := INF
		for inv: Invader in lowest:
			var d := absf(invader_pos(inv).x - ship_x)
			if d < best:
				best = d
				shooter = inv
	else:
		var total := 0.0
		for inv: Invader in lowest:
			total += KIND_FIRE[inv.kind]
		var pick := _rng.randf() * total
		for inv: Invader in lowest:
			pick -= KIND_FIRE[inv.kind]
			shooter = inv
			if pick <= 0.0:
				break
	var p := invader_pos(shooter) + Vector2(0, Tune.INVADER_HALF.y)
	shots.append(p)
	_emit(&"enemy_fire", {pos = p})


## The live pieces with no live piece just below them: the ones that can fire.
func _front() -> Array[Invader]:
	var live: Array[Invader] = []
	var at: Array[Vector2] = []
	for inv in invaders:
		if inv.alive and inv.dive < 0.0:
			live.append(inv)
			at.append(invader_pos(inv))
	var out: Array[Invader] = []
	for i in live.size():
		var clear := true
		for j in live.size():
			if j != i and at[j].y > at[i].y + 1.0 and absf(at[j].x - at[i].x) < Tune.CELL.x * 0.5:
				clear = false
				break
		if clear:
			out.append(live[i])
	return out


func _move_shots(dt: float) -> void:
	var speed := Tune.SHOT_SPEED + Tune.SHOT_SPEED_PER_WAVE * (wave - 1)
	var keep := PackedVector2Array()
	for s in shots:
		s.y += speed * dt
		if s.y > Tune.H:
			continue
		if phase == Phase.PLAYING and absf(s.x - ship_x) < Tune.SHIP_HALF - 8.0 and absf(s.y - Tune.SHIP_Y) < 16.0:
			_hit_ship(s)
			continue
		keep.append(s)
	shots = keep


## Something of the House's struck the launcher at `at`: the shield takes it, or
## the tray spills (unless the launcher is still blinking from the last hit).
func _hit_ship(at: Vector2) -> void:
	if invuln > 0.0:
		return
	invuln = Tune.HIT_INVULN
	if shield:
		shield = false
		_emit(&"shielded", {pos = at})
		return
	var spill := maxi(Tune.HIT_SPILL, roundi(tray * Tune.HIT_SPILL_SHARE))
	if level(&"padded_rail") > 0:
		spill = roundi(spill * Fixtures.PADDED_SHARE)
	if level(&"insurance") > 0 and not _insured:
		_insured = true
		spill = 0
	var lost := mini(tray, spill)
	tray -= lost
	stats.hits += 1
	_emit(&"hit", {pos = Vector2(ship_x, Tune.SHIP_Y), lost = lost})


# --- bosses ------------------------------------------------------------------

func boss_alive() -> bool:
	return boss != null and boss.hp > 0


func boss_pos() -> Vector2:
	return Vector2(boss.x, origin.y + Bosses.RIDE_Y)


## The boss's hit boxes' centers: the Pit Boss has two dice, the others one body.
func boss_parts() -> Array[Vector2]:
	var c := boss_pos()
	if boss.id == Bosses.Id.PIT_BOSS:
		return [c - Vector2(Bosses.PIT_GAP, 0), c + Vector2(Bosses.PIT_GAP, 0)]
	return [c]


func _tick_boss(dt: float) -> void:
	var b := boss
	b.hit_t += dt
	b.fire_t -= dt
	b.cycle_t -= dt
	var half: Vector2 = Bosses.HALF[b.id]
	var c := boss_pos()
	match b.id:
		Bosses.Id.DOORMAN:
			b.x += b.dir * Bosses.DOORMAN_SPEED * dt
			if b.x < Tune.LEFT + half.x or b.x > Tune.RIGHT - half.x:
				b.dir = -b.dir
				b.x = clampf(b.x, Tune.LEFT + half.x, Tune.RIGHT - half.x)
			if b.fire_t <= 0.0:
				b.fire_t = Bosses.DOORMAN_FIRE * _rng.randf_range(0.8, 1.2)
				_boss_shot(c + Vector2(0, half.y))
		Bosses.Id.DEALER:
			b.x = Tune.W / 2.0 + sin(time * 0.7) * 90.0
			if b.cycle_t <= 0.0:
				b.cycle_t = Bosses.DEALER_DEAL
				_deal(c)
			if b.fire_t <= 0.0:
				b.fire_t = Bosses.DEALER_FIRE * _rng.randf_range(0.8, 1.2)
				_boss_shot(c + Vector2(-22, half.y))
				_boss_shot(c + Vector2(22, half.y))
		Bosses.Id.PIT_BOSS:
			if b.cycle_t <= 0.0:
				b.cycle_t = Bosses.PIT_ROLL * _rng.randf_range(0.85, 1.15)
				b.faces[0] = _rng.randi_range(1, 6)
				b.faces[1] = _rng.randi_range(1, 6)
				_emit(&"boss_roll", {pos = c, faces = b.faces})
				var volley := ceili((b.faces[0] + b.faces[1]) / 4.0)
				for i in volley:
					_boss_shot(Vector2(clampf(ship_x + _rng.randf_range(-150, 150), Tune.LEFT + 10, Tune.RIGHT - 10), c.y + half.y))
		Bosses.Id.WHEEL:
			b.spin = wrapf(b.spin + Bosses.WHEEL_SPIN * dt, -PI, PI)
			b.x += b.dir * Bosses.WHEEL_SPEED * dt
			if b.x < Tune.LEFT + half.x + 40.0 or b.x > Tune.RIGHT - half.x - 40.0:
				b.dir = -b.dir
			if b.fire_t <= 0.0:
				b.fire_t = Bosses.WHEEL_FIRE * _rng.randf_range(0.8, 1.2)
				_boss_shot(c + Vector2.from_angle(_rng.randf_range(0.3, PI - 0.3)) * half.x)
		Bosses.Id.HOUSE:
			if b.cycle_t <= 0.0:
				if b.lit:
					b.lit = false
					b.cycle_t = Bosses.HOUSE_SPIN
					_emit(&"boss_spin", {pos = c})
				else:
					b.lit = true
					b.cycle_t = Bosses.HOUSE_LIT
					for i in 3:
						b.faces[i] = _rng.randi_range(0, Bosses.HOUSE_SYMBOLS - 1)
					var same := 3 if b.faces[0] == b.faces[1] and b.faces[1] == b.faces[2] else \
						(2 if b.faces[0] == b.faces[1] or b.faces[1] == b.faces[2] or b.faces[0] == b.faces[2] else 1)
					var n: int = [0, 2, 4, 7][same]
					for i in n:
						var x := lerpf(Tune.LEFT + 40.0, Tune.RIGHT - 40.0, (i + 0.5) / n)
						_boss_shot(Vector2(x, c.y + half.y))
					_emit(&"boss_reels", {pos = c, faces = b.faces, same = same})


func _boss_shot(p: Vector2) -> void:
	shots.append(p)
	_emit(&"enemy_fire", {pos = p})


## The Dealer deals a card into an empty place in its escort.
func _deal(from: Vector2) -> void:
	var empty: Array[Invader] = []
	for inv in invaders:
		if not inv.alive:
			empty.append(inv)
	if empty.is_empty():
		return
	var inv := empty[_rng.randi_range(0, empty.size() - 1)]
	inv.alive = true
	inv.kind = Kind.DEALT
	inv.hp = KIND_HP[Kind.DEALT]
	inv.gold = false
	inv.dive = -1.0
	inv.hit_t = 9.0
	_emit(&"deal", {from = from, pos = invader_pos(inv)})


## Whether a bolt is spent on the boss: a hit, or armor (the Wheel glances it).
func _bolt_hits_boss(b: Bolt) -> bool:
	if b.last_hit == boss:
		return false
	var half: Vector2 = Bosses.HALF[boss.id]
	var parts := boss_parts()
	for i in parts.size():
		var c: Vector2 = parts[i]
		var inside := b.pos.distance_to(c) < half.x if boss.id == Bosses.Id.WHEEL \
			else (absf(b.pos.x - c.x) < half.x and absf(b.pos.y - c.y) < half.y)
		if not inside:
			continue
		b.last_hit = boss
		var open := true
		match boss.id:
			Bosses.Id.PIT_BOSS:
				open = boss.faces[i] <= Bosses.PIT_OPEN
			Bosses.Id.WHEEL:
				open = absf(angle_difference(boss.spin, (-b.vel).angle())) < Bosses.WHEEL_GAP
				if not open:
					var side := signf(b.pos.x - c.x)
					b.vel = Vector2((side if side != 0.0 else 1.0) * 0.8, -0.6).normalized() * b.vel.length()
					_emit(&"glance", {pos = b.pos})
					return false
			Bosses.Id.HOUSE:
				open = boss.lit
		if not open:
			_emit(&"boss_armor", {pos = b.pos})
			return true
		boss.hp -= 1
		boss.hit_t = 0.0
		if boss.id == Bosses.Id.DOORMAN:
			_drop(b.pos + Vector2(0, 10), false)
		_emit(&"boss_hit", {pos = b.pos, hp = boss.hp})
		if boss.hp <= 0:
			_break_boss()
		return not b.pierce
	return false


## The boss breaks: its escort breaks with it and balls shower down.
func _break_boss() -> void:
	var c := boss_pos()
	stats.kills += 1
	_emit(&"boss_break", {pos = c, id = boss.id})
	for inv in invaders:
		if inv.alive:
			_kill(inv, invader_pos(inv))
	var n: int = Bosses.SHOWER[boss.id]
	for i in n:
		_drop(c + Vector2(_rng.randf_range(-60, 60), _rng.randf_range(-20, 20)), i % 4 == 3)


# --- the new pieces ----------------------------------------------------------

## Whether a bolt flying along `vel` meets a disc through its gap.
func disc_open(inv: Invader, vel: Vector2) -> bool:
	var toward := (-vel).angle()
	return absf(angle_difference(inv.spin, toward)) < Tune.DISC_GAP


func _tick_pieces(dt: float) -> void:
	var dealt: Array[Invader] = []
	for inv in invaders:
		if not inv.alive:
			continue
		match inv.kind:
			Kind.LOADED:
				inv.clock -= dt
				if inv.clock <= 0.0:
					inv.clock = Tune.LOADED_REROLL * _rng.randf_range(0.8, 1.2)
					var pips := _rng.randi_range(1, 6)
					inv.hp = pips - inv.dmg
					_emit(&"reroll_die", {pos = invader_pos(inv), hp = pips})
					if inv.hp <= 0:
						_kill(inv, invader_pos(inv))
			Kind.DISC:
				inv.spin = wrapf(inv.spin + Tune.DISC_SPIN * dt, -PI, PI)
			Kind.BANDIT:
				inv.clock -= dt
				if inv.clock <= 0.0:
					inv.clock = Tune.BANDIT_GAP * _rng.randf_range(0.8, 1.2)
					for i in 3:
						inv.reels[i] = _rng.randi_range(0, Tune.BANDIT_SYMBOLS - 1)
					var p := invader_pos(inv)
					var won := inv.reels[0] == inv.reels[1] and inv.reels[1] == inv.reels[2]
					_emit(&"bandit", {pos = p, won = won})
					if won:
						for dx in [-16.0, 0.0, 16.0]:
							shots.append(p + Vector2(dx, Tune.INVADER_HALF.y))
			Kind.DEALT:
				if inv.dive >= 0.0:
					_move_dive(inv, dt)
				else:
					dealt.append(inv)
	_dive_t -= dt
	if _dive_t <= 0.0 and not dealt.is_empty():
		_dive_t = Tune.DIVE_GAP * _rng.randf_range(0.7, 1.3)
		var inv := dealt[_rng.randi_range(0, dealt.size() - 1)]
		inv.dive_from = invader_pos(inv)
		inv.dive_x = ship_x
		inv.dive = 0.0
		_emit(&"dive", {pos = inv.dive_from})


## A diving card's path: a curve from its place in the formation, swinging out and
## down through the launcher's row, then back up into its place.
func _dive_pos(inv: Invader) -> Vector2:
	var t := inv.dive
	var low := Vector2(inv.dive_x, Tune.SHIP_Y + 10.0)
	var home := origin + inv.home
	var swing := Vector2(signf(inv.dive_x - inv.dive_from.x + 0.01) * -140.0, 0.0)
	if t < 0.5:
		var u := t * 2.0
		return inv.dive_from.bezier_interpolate(inv.dive_from + swing, low + Vector2(0, -260), low, u)
	var v := (t - 0.5) * 2.0
	return low.bezier_interpolate(low + Vector2(0, 160), home + Vector2(-swing.x, -220), home, v)


func _move_dive(inv: Invader, dt: float) -> void:
	inv.dive += dt / Tune.DIVE_TIME
	if inv.dive >= 1.0:
		inv.dive = -1.0
		return
	var p := _dive_pos(inv)
	if phase == Phase.PLAYING and absf(p.x - ship_x) < Tune.SHIP_HALF and absf(p.y - Tune.SHIP_Y) < 18.0:
		_hit_ship(p)


func _move_saucer(dt: float) -> void:
	if not saucer_on:
		_saucer_t -= dt
		if _saucer_t <= 0.0:
			saucer_on = true
			saucer_dir = 1.0 if _rng.randf() < 0.5 else -1.0
			saucer_x = Tune.LEFT - 40.0 if saucer_dir > 0.0 else Tune.RIGHT + 40.0
			_emit(&"saucer")
		return
	saucer_x += saucer_dir * Tune.SAUCER_SPEED * dt
	if saucer_x < Tune.LEFT - 60.0 or saucer_x > Tune.RIGHT + 60.0:
		saucer_on = false
		_saucer_t = _saucer_gap(_rng)


func _saucer_gap(rng: RandomNumberGenerator) -> float:
	var gap := rng.randf_range(Tune.SAUCER_GAP.x, Tune.SAUCER_GAP.y)
	return gap * (Fixtures.SAUCER_BAIT if level(&"saucer_bait") > 0 else 1.0)


func gold_mult() -> int:
	return Tune.GOLD_MULT + level(&"golden_touch")


func _kill_saucer() -> void:
	saucer_on = false
	_saucer_t = _saucer_gap(_rng)
	stats.saucers += 1
	var p := Vector2(saucer_x, Tune.SAUCER_Y)
	holds = mini(holds + 1, max_holds())
	_emit(&"saucer_kill", {pos = p})
	for i in Tune.SAUCER_BALLS:
		_drop(p + Vector2((i - 2) * 9.0, 0), false)


# --- balls -------------------------------------------------------------------

func _move_balls(dt_frame: float) -> void:
	var dt := dt_frame / Tune.BALL_SUBSTEPS
	var lid_shut: bool = not board.attacker().open
	var keep: Array[Ball] = []
	for ball in balls:
		var live := true
		ball.age += dt_frame
		for sub in Tune.BALL_SUBSTEPS:
			var prev := ball.pos
			ball.vel.y += Tune.GRAVITY * dt
			ball.pos += ball.vel * dt
			for i in board.pins_near(ball.pos):
				if _bounce(ball, board.pins[i], Tune.PIN_R, true) != Vector2.ZERO and not ball.struck and board.is_gold(i):
					ball.struck = true
					var pay := Tune.GOLD_PIN_PAY * (gold_mult() if ball.gold else 1)
					tray += pay
					_emit(&"gold_pin", {pos = board.pins[i], pay = pay})
			for pk in board.pockets:
				if pk.kind == Board.Pocket.TULIP and ball.pos.distance_squared_to(pk.pos) < 3600.0:
					for w in Board.wings(pk):
						_bounce(ball, w, Tune.PIN_R + 1.0, true)
			for s in board.spinners:
				var n := _bounce(ball, s.pos, s.r, false)
				if n != Vector2.ZERO:
					ball.vel += Vector2(-n.y, n.x) * s.spin * s.r * 1.4
			for w in board.walls:
				_bounce(ball, Board.closest_on_segment(ball.pos, w[0], w[1]), w[2], false)
			if lid_shut:
				_bounce(ball, Board.closest_on_segment(ball.pos, board.lid[0], board.lid[1]), board.lid[2], false)
			if ball.pos.x < Tune.LEFT + Tune.BALL_R:
				ball.pos.x = Tune.LEFT + Tune.BALL_R
				ball.vel.x = absf(ball.vel.x) * 0.6
			elif ball.pos.x > Tune.RIGHT - Tune.BALL_R:
				ball.pos.x = Tune.RIGHT - Tune.BALL_R
				ball.vel.x = -absf(ball.vel.x) * 0.6
			ball.vel = ball.vel.limit_length(Tune.MAX_BALL_SPEED)
			if _pocketed(ball, prev) or _caught(ball):
				live = false
				break
			if ball.pos.y > Tune.DRAIN_Y or ball.age > 14.0:
				stats.drained += 1
				_emit(&"drain", {pos = ball.pos})
				live = false
				break
		if live and _stalled(ball, dt_frame):
			stats.drained += 1
			_emit(&"drain", {pos = ball.pos})
			live = false
		if live:
			keep.append(ball)
	balls = keep


## A ball that has neither dropped STALL_RADIUS nor gone four times that far in
## any direction for STALL_TIME is wedged, balanced on a pin or creeping along the
## shut lid: hop it up and sideways. Returns true once it has been kicked
## STALL_KICKS times and is stuck again, so the caller drains it.
func _stalled(ball: Ball, dt: float) -> bool:
	var d := ball.pos - ball.anchor
	if d.y > Tune.STALL_RADIUS or d.length() > Tune.STALL_RADIUS * 4.0:
		ball.anchor = ball.pos
		ball.still = 0.0
		return false
	ball.still += dt
	if ball.still < Tune.STALL_TIME:
		return false
	if ball.kicks >= Tune.STALL_KICKS:
		return true
	ball.kicks += 1
	ball.still = 0.0
	var side := -1.0 if _rng.randf() < 0.5 else 1.0
	ball.vel = Vector2(side * _rng.randf_range(120, 200), _rng.randf_range(-260, -180))
	return false


## Pushes the ball out of a circle at `c` and reflects it. Returns the contact
## normal, or ZERO when they do not touch.
func _bounce(ball: Ball, c: Vector2, r: float, pin: bool) -> Vector2:
	var d := ball.pos - c
	var reach := r + Tune.BALL_R
	var d2 := d.length_squared()
	if d2 >= reach * reach:
		return Vector2.ZERO
	var n := d / sqrt(d2) if d2 > 0.0001 else Vector2(1.0 if _rng.randf() < 0.5 else -1.0, -1.0).normalized()
	ball.pos = c + n * reach
	var vn := ball.vel.dot(n)
	if vn < 0.0:
		ball.vel -= (1.0 + Tune.RESTITUTION) * vn * n
		ball.vel *= Tune.FRICTION
		ball.vel.x += _rng.randf_range(-14.0, 14.0)
		if pin and vn < -140.0 and _pin_events < 2:
			_pin_events += 1
			_emit(&"pin", {pos = c, speed = -vn})
	return n


func _pocketed(ball: Ball, prev: Vector2) -> bool:
	for pk in board.pockets:
		if pk.kind == Board.Pocket.ATTACKER and not pk.open:
			continue
		if prev.y < pk.pos.y and ball.pos.y >= pk.pos.y and absf(ball.pos.x - pk.pos.x) < Board.mouth(pk) and ball.vel.y > 0.0:
			var pay: int = _pocket_pay(pk) * (gold_mult() if ball.gold else 1)
			tray += pay
			stats.pocketed += 1
			if ball.gold and level(&"hot_rail") > 0 and pk.kind != Board.Pocket.START:
				holds = mini(holds + 1, max_holds())
			match pk.kind:
				Board.Pocket.START:
					var held := holds < max_holds()
					holds = mini(holds + 1, max_holds())
					_emit(&"pocket", {pos = pk.pos, pocket = pk.kind, pay = pay, gold = ball.gold, held = held, ball_pos = ball.pos, vel = ball.vel})
				Board.Pocket.TULIP:
					pk.open = not pk.open
					_emit(&"pocket", {pos = pk.pos, pocket = pk.kind, pay = pay, gold = ball.gold, ball_pos = ball.pos, vel = ball.vel})
					_emit(&"tulip", {pos = pk.pos, open = pk.open})
				_:
					_emit(&"pocket", {pos = pk.pos, pocket = pk.kind, pay = pay, gold = ball.gold, ball_pos = ball.pos, vel = ball.vel})
			return true
	return false


func _caught(ball: Ball) -> bool:
	var top := Tune.SHIP_Y - 16.0
	if ball.pos.y + Tune.BALL_R >= top and ball.pos.y < Tune.SHIP_Y + 4.0 and absf(ball.pos.x - ship_x) <= tray_half():
		var pay := (Tune.CATCH_PAY + level(&"deep_cup")) * (gold_mult() if ball.gold else 1)
		tray += pay
		stats.caught += 1
		_emit(&"catch", {pos = ball.pos, pay = pay, gold = ball.gold, vel = ball.vel, rel_x = ball.pos.x - ship_x})
		return true
	return false


# --- reels -------------------------------------------------------------------

## When each reel stops, as a fraction of the base spin time; the third waits for
## the spin's full length, which is longer on a reach.
const REEL_STOPS := [0.5, 0.78]


func _run_reels(dt: float) -> void:
	if spin.is_empty():
		if holds > 0:
			holds -= 1
			spin = Reels.roll(_reel_rng, roundi(Reels.FEVER_ODDS * (1.0 + level(&"loaded_seven") / 3.0)))
			spin.t = 0.0
			spin.len = Tune.SPIN_TIME + (Tune.REACH_EXTRA if spin.reach else 0.0)
			spin.stopped = 0
			stats.spins += 1
			tray += Fixtures.CROUPIER_TIP * level(&"croupier_tip")
			_emit(&"spin")
		return
	spin.t += dt
	while spin.stopped < 2 and spin.t >= REEL_STOPS[spin.stopped] * Tune.SPIN_TIME:
		spin.stopped += 1
		_emit(&"reel_stop", {reel = spin.stopped - 1})
		if spin.stopped == 2 and spin.reach:
			_emit(&"reach")
	if spin.t >= spin.len:
		last_symbols = spin.symbols
		_emit(&"reel_stop", {reel = 2})
		var won: bool = spin.triple
		var sym: int = spin.symbols[0]
		spin = {}
		if won:
			_award(sym)


func _award(sym: int) -> void:
	var prize: String = Reels.PRIZE[sym]
	stats.prizes += 1
	match prize:
		"fever":
			stats.fevers += 1
			fever_t = fever_len()
			board.attacker().open = true
			for i in Tune.FEVER_SHOWER:
				_drop(Vector2(_rng.randf_range(Tune.LEFT + 30, Tune.RIGHT - 30), _rng.randf_range(330, 410)), false)
		"pierce":
			pierce_t = power_len()
		"spread":
			spread_t = power_len()
		"shield":
			shield = true
		"magnet":
			magnet_t = power_len()
		"chips":
			tray += Reels.CHIPS_PAY
	_emit(&"prize", {prize = prize, symbol = sym})


# --- phases ------------------------------------------------------------------

func _check_phase() -> void:
	match phase:
		Phase.PLAYING:
			if alive_count() == 0 and not boss_alive():
				phase = Phase.CLEARED
				clear_bonus = clear_bonus_at(wave)
				tray += clear_bonus
				var lv := level(&"interest")
				if lv > 0:
					var interest := mini(roundi(tray * Fixtures.INTEREST_RATE * lv), Fixtures.INTEREST_CAP * lv)
					clear_bonus += interest
					tray += interest
				shots.clear()
				saucer_on = false
				_emit(&"clear", {bonus = clear_bonus})
				if wave == Tune.VAULT_WAVE:
					# Breaking the House doubles the tray.
					clear_bonus += tray
					tray *= 2
					_emit(&"broke_house", {bonus = clear_bonus})
			elif tray < shot_cost() and fever_t <= 0.0 and balls.is_empty() and bolts.is_empty() \
					and holds == 0 and spin.is_empty():
				phase = Phase.BUST
				bust_reason = "empty"
		Phase.CLEARED:
			if balls.is_empty() and bolts.is_empty():
				phase = Phase.SETTLED
				stats.waves.append(tray - wave_start_tray)
				rerolls = 0
				if can_ride():
					_draw_offers()
				_emit(&"settled")
	if phase == Phase.BUST and stats.waves.size() < wave:
		stats.waves.append(tray - wave_start_tray)
		_emit(&"bust", {reason = bust_reason})
