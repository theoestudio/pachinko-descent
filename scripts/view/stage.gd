class_name Stage
extends Node2D
## Draws a Sim in 6 depth-sorted layers so chrome balls visibly pass behind
## translucent pocket fronts and into the launcher catch cup. Turns sim events
## into sound, 3D break debris, sparks, sinking balls, and pay pop-ups.

const BOARD := Vector2(Tune.W, Tune.H)
const PAUSE_RECT := Rect2(Tune.RIGHT - 46, 30, 46, 46)

signal pause_pressed

var sim: Sim
## The attract demo runs silently with no HUD.
var demo := false
## Board x of the held pointer, or NAN.
var pointer_x := NAN
var pointer_down := false

var _face := Node2D.new()
var _field_back := Node2D.new()
var _balls := Node2D.new()
var _field_front := Node2D.new()
var _glow := Node2D.new()
var _hud := Node2D.new()

var _fx: Array[Dictionary] = []
var _sinking: Array[Dictionary] = []
var _pops: Array[Dictionary] = []
var _shake := 0.0
## Hit-stop: physics frames left to hold the run still (main skips the Sim's step
## while it is held, so the Sim itself never knows), and frames before another
## stop may start, so rapid fire does not stutter.
var _hold := 0
var _hold_cool := 0
var _t := 0.0
var _flash := 0.0
var _flash_color := Color.WHITE
var _rng := RandomNumberGenerator.new()
var _base := Vector2.ZERO
## Seconds since each pocket last paid, for its lamp.
var _pocket_lit := {}
## Smoothly animated visual states per tulip index (0.0 shut .. 1.0 open), cup width, recoil.
var _tulip_open := {}
var _cup_half := Tune.TRAY_HALF
var _barrel_recoil := 0.0
var _cup_bounce := 0.0
## The tray as the HUD shows it: it rolls toward the real count, like a cabinet's
## ball meter, and remembers which way it last rolled for its colour.
var _tray_shown := 0.0
var _tray_dir := 0
## Symbols the reach's last reel had left when it last ticked.
var _reach_tick := -1

const ELEV_LEN := 0.85
## Physics frames after a hit-stop before another may start.
const HOLD_GAP := 8
## Reel symbols a second, and how hard the reach's last reel eases into its stop.
const REEL_SPEED := 11.0
## A pocket paying this much or more sets off the jackpot sequence.
const JACKPOT_PAY := 15
const REACH_EASE := 2.4
var _face_state: Array = []
var _elev_t := 0.0
var _elev_from := 1
var _elev_to := 1


func _ready() -> void:
	Look.init()
	_rng.randomize()
	for n in [_face, _field_back, _balls, _field_front, _glow, _hud]:
		add_child(n)
	_glow.material = Look.additive()
	_face.draw.connect(_draw_face)
	_field_back.draw.connect(_draw_field_back)
	_balls.draw.connect(_draw_balls)
	_field_front.draw.connect(_draw_field_front)
	_glow.draw.connect(_draw_glow)
	_hud.draw.connect(_draw_hud)
	get_viewport().size_changed.connect(_layout)
	_layout()


func show_sim(s: Sim, is_demo: bool) -> void:
	sim = s
	demo = is_demo
	_fx.clear()
	_sinking.clear()
	_pops.clear()
	_pocket_lit.clear()
	_tulip_open.clear()
	_face_state.clear()
	_elev_t = 0.0
	_hold = 0
	_hold_cool = 0
	_cup_half = s.tray_half() if s else Tune.TRAY_HALF
	_tray_shown = float(s.tray) if s else 0.0
	_tray_dir = 0
	_barrel_recoil = 0.0
	_cup_bounce = 0.0
	_face.queue_redraw()


func play_elevator(from_floor: int, to_floor: int) -> void:
	_elev_from = clampi(from_floor, 1, Tune.FLOORS + 1)
	_elev_to = clampi(to_floor, 1, Tune.FLOORS + 1)
	_elev_t = ELEV_LEN


## Holds the run still for `frames` physics frames (2 to 4) to land a heavy hit.
## A stronger stop may cut into the cooldown a weaker one left.
func hit_stop(frames: int) -> void:
	if demo or frames <= _hold:
		return
	if _hold_cool > 0 and frames < 4:
		return
	_hold = frames
	_hold_cool = frames + HOLD_GAP


## Called once per physics frame before the Sim steps: true while a hit-stop
## holds the run, which skips that step.
func holding() -> bool:
	_hold_cool = maxi(_hold_cool - 1, 0)
	if _hold <= 0:
		return false
	_hold -= 1
	return true


## Shakes the board at least this hard (0..1); the offset grows as amount^1.5.
func shake(amount: float) -> void:
	_shake = maxf(_shake, amount)


func _layout() -> void:
	var size := get_viewport().get_visible_rect().size
	_base = ((size - BOARD) / 2.0).floor()
	position = _base


## Height of empty screen above and below the board, in board pixels.
func spare() -> Vector2:
	return get_viewport().get_visible_rect().size - BOARD


func _process(delta: float) -> void:
	# A hit-stop freezes the board's motion too; shake and flash play on.
	_shake = maxf(_shake - delta * 2.2, 0.0)
	position = _base + (Vector2(_rng.randf_range(-1, 1), _rng.randf_range(-1, 1)) * 10.0 * _shake * sqrt(_shake) if _shake > 0.0 else Vector2.ZERO)
	if _hold > 0:
		_flash = maxf(_flash - delta * 2.5, 0.0)
		_glow.queue_redraw()
		return
	_t += delta
	_flash = maxf(_flash - delta * 2.5, 0.0)
	_barrel_recoil = maxf(_barrel_recoil - delta * 7.5, 0.0)
	_cup_bounce = maxf(_cup_bounce - delta * 6.0, 0.0)
	_elev_t = maxf(_elev_t - delta, 0.0)

	if sim != null:
		_roll_tray(delta)
		_reach_ticks()
		_cup_half = lerpf(_cup_half, sim.tray_half(), clampf(delta * 10.0, 0.0, 1.0))
		for i in sim.board.pockets.size():
			var pk: Dictionary = sim.board.pockets[i]
			if pk.kind == Board.Pocket.TULIP:
				var cur: float = _tulip_open.get(i, 1.0 if pk.open else 0.0)
				_tulip_open[i] = lerpf(cur, 1.0 if pk.open else 0.0, clampf(delta * 14.0, 0.0, 1.0))
		var want := [
			sim.floor_number(),
			Floors.is_guard(sim.wave),
			sim.level(&"bent_nail"),
			sim.level(&"side_comps"),
			sim.level(&"tulip_bonus"),
			sim.level(&"padded_rail"),
		]
		if want != _face_state:
			_face_state = want
			_face.queue_redraw()

	var keep: Array[Dictionary] = []
	for f in _fx:
		f.t += delta
		if f.t < f.life:
			f.vel.y += f.get("grav", 0.0) * delta
			f.pos += f.vel * delta
			if f.has("rot"):
				f.rot += f.get("spin", 0.0) * delta
			keep.append(f)
	_fx = keep

	var ks: Array[Dictionary] = []
	for sb in _sinking:
		sb.t += delta
		if sb.t < sb.life:
			if sb.mode == &"cup":
				var settle_y := Tune.SHIP_Y - 5.0
				sb.y = lerpf(sb.y, settle_y, clampf(delta * 16.0, 0.0, 1.0))
			else:
				sb.pos.x = lerpf(sb.pos.x, sb.target.x, clampf(delta * 18.0, 0.0, 1.0))
				sb.vy = minf(sb.vy + 480.0 * delta, 240.0)
				sb.pos.y = minf(sb.pos.y + sb.vy * delta, sb.target.y + 18.0)
			ks.append(sb)
	_sinking = ks

	var kp: Array[Dictionary] = []
	for p in _pops:
		p.t += delta
		if p.t < 1.0:
			kp.append(p)
	_pops = kp

	for k in _pocket_lit.keys():
		_pocket_lit[k] += delta
	_field_back.queue_redraw()
	_balls.queue_redraw()
	_field_front.queue_redraw()
	_glow.queue_redraw()
	_hud.queue_redraw()


## Rolls the shown tray toward the real one: a ball or two ticks over at once,
## a big payout or spill takes about half a second whatever its size.
func _roll_tray(delta: float) -> void:
	var gap := float(sim.tray) - _tray_shown
	if absf(gap) < 0.5:
		_tray_shown = float(sim.tray)
		_tray_dir = 0
		return
	_tray_dir = 1 if gap > 0.0 else -1
	var rate := maxf(absf(gap) * 6.0, 24.0)
	_tray_shown = move_toward(_tray_shown, float(sim.tray), rate * delta)


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		if event.pressed and not demo and sim and PAUSE_RECT.grow(8).has_point(to_local(event.position)):
			pause_pressed.emit()
			get_viewport().set_input_as_handled()
			return
		pointer_down = event.pressed
		pointer_x = to_local(event.position).x if event.pressed else NAN
	elif event is InputEventMouseMotion and pointer_down:
		pointer_x = to_local(event.position).x


func release_pointer() -> void:
	pointer_down = false
	pointer_x = NAN


# --- events ------------------------------------------------------------------

func consume(events: Array[Dictionary]) -> void:
	var loud := not demo
	var boss_broke := events.any(func(ev: Dictionary) -> bool: return ev.kind == &"boss_break")
	var kill_sfx := 0
	for e in events:
		match e.kind:
			&"pin":
				if loud:
					Sfx.play(&"pin", _rng.randf_range(0.85, 1.35), lerpf(-22.0, -11.0, clampf((e.speed - 140.0) / 400.0, 0.0, 1.0)))
			&"fire":
				if loud:
					Sfx.play(&"fire", 1.25 if e.free else 1.0, -8.0)
				_barrel_recoil = 1.0
				_burst(e.pos, Look.CYAN, 4, 120.0, 0.18)
			&"dry":
				if loud:
					Sfx.play(&"dry")
				_pop(Vector2(sim.ship_x, Tune.SHIP_Y - 40), "EMPTY", Look.RED)
			&"enemy_fire":
				if loud:
					Sfx.play(&"zap", _rng.randf_range(0.9, 1.1), -14.0)
			&"clash":
				if loud:
					Sfx.play(&"clash", 1.0, -8.0)
				_burst(e.pos, Look.GOLD, 8, 160.0, 0.3)
			&"dent":
				if loud:
					Sfx.play(&"dent", _rng.randf_range(0.95, 1.1), -6.0)
				_burst(e.pos, Color(0.95, 0.92, 0.84), 6, 140.0, 0.3)
				shake(0.12)
			&"kill":
				if loud and not boss_broke and kill_sfx < 2:
					kill_sfx += 1
					Sfx.play(&"kill", [1.0, 0.8, 1.2][Sim.BASE_KIND[e.type]] * _rng.randf_range(0.95, 1.05), -3.0)
				var c: Color = Look.GOLD if e.gold else [Sprites.CHIP_COLORS[0], Color(0.95, 0.92, 0.84), Look.RED][Sim.BASE_KIND[e.type]]
				_burst(e.pos, c, 12, 240.0, 0.45, 500.0)
				_shatter(e.pos, e.type, e.get("row", 0), e.gold)
				_ring(e.pos, c, 34.0, 0.3)
				# Breaks land with a beat: a gold piece or a hard one (two hits and
				# up) holds a frame longer and shakes harder.
				var heavy: bool = e.gold or Sim.KIND_HP[e.type] > 1
				shake(0.3 if heavy else 0.2)
				hit_stop(3 if heavy else 2)
			&"gold_pin":
				if loud:
					Sfx.play(&"pin", 1.6, -9.0)
				_pop(e.pos + Vector2(0, -16), "+%d" % e.pay, Look.GOLD, 16)
				_burst(e.pos, Look.GOLD, 5, 110.0, 0.25)
			&"chain":
				if e.pay > 0:
					if loud:
						Sfx.play(&"prize", 1.0 + 0.05 * minf(e.n / float(Tune.CHAIN_STEP), 6.0), -6.0)
					_pop(e.pos + Vector2(0, -34), "CHAIN %d  +%d" % [e.n, e.pay], Look.GOLD, 26)
					_ring(e.pos, Look.GOLD, 46.0, 0.35)
				elif e.n >= 3:
					_pop(e.pos + Vector2(0, -30), "x%d" % e.n, Look.PINK, 18)
			&"boss_hit":
				if loud:
					Sfx.play(&"dent", _rng.randf_range(0.8, 0.9), -3.0)
				_burst(e.pos, Look.GOLD, 10, 200.0, 0.35)
				_ring(e.pos, Look.GOLD, 30.0, 0.25)
				shake(0.35)
				hit_stop(3)
			&"boss_armor":
				if loud:
					Sfx.play(&"clash", 0.8, -10.0)
				_burst(e.pos, Look.MUTED, 5, 120.0, 0.2)
			&"glance":
				if loud:
					Sfx.play(&"clash", _rng.randf_range(1.1, 1.3), -9.0)
				_burst(e.pos, Look.CYAN, 6, 150.0, 0.24)
			&"bandit":
				if e.won:
					if loud:
						Sfx.play(&"zap", 1.25, -8.0)
						Sfx.play(&"reel", 1.2, -9.0)
					_ring(e.pos, Look.RED, 42.0, 0.35)
					_burst(e.pos, Look.GOLD, 10, 180.0, 0.35)
				else:
					_burst(e.pos, Look.MUTED, 3, 70.0, 0.16)
			&"dive":
				if loud:
					Sfx.play(&"drop", 1.35, -10.0)
				_ring(e.pos, Look.RED, 28.0, 0.28)
			&"deal":
				if loud:
					Sfx.play(&"select", 1.15, -10.0)
				if e.has("from"):
					_burst(e.from, Look.PINK, 5, 110.0, 0.22)
				_burst(e.pos, Look.PINK, 6, 130.0, 0.25)
				_ring(e.pos, Look.PINK, 26.0, 0.25)
			&"boss_roll":
				if loud:
					Sfx.play(&"reel", _rng.randf_range(0.85, 1.0), -7.0)
				_ring(e.pos, Look.GOLD, 52.0, 0.35)
			&"boss_spin":
				if loud:
					Sfx.play(&"spin", 0.9, -9.0)
				_ring(e.pos, Look.MUTED, 56.0, 0.35)
			&"boss_reels":
				if loud:
					Sfx.play(&"reach" if int(e.get("same", 1)) >= 3 else &"reel", 1.1, -6.0)
				_ring(e.pos, Look.GOLD if int(e.get("same", 1)) >= 2 else Look.PINK, 68.0, 0.4)
			&"reroll_die":
				_ring(e.pos, Color(0.95, 0.92, 0.84), 22.0, 0.22)
			&"boss_break":
				if loud:
					Sfx.play(&"jackpot")
				shake(1.0)
				hit_stop(4)
				_flash = 0.8
				_flash_color = Look.GOLD
				_ring(e.pos, Look.GOLD, 150.0, 0.7)
				_ring(e.pos, Look.PINK, 95.0, 0.5)
				_burst(e.pos, Look.GOLD, 36, 340.0, 0.9, 420.0)
			&"hit":
				if int(e.lost) == 0:
					if loud:
						Sfx.play(&"shield")
					_ring(Vector2(sim.ship_x, Tune.SHIP_Y), Look.GOLD, 64.0, 0.4)
					_pop(e.pos + Vector2(0, -46), "INSURED!", Look.GOLD, 28)
				else:
					if loud:
						Sfx.play(&"hit")
					shake(1.0)
					hit_stop(3)
					_flash = 0.6
					_flash_color = Look.RED
					_pop(e.pos + Vector2(0, -50), "-%d" % e.lost, Look.RED, 34)
					for i in mini(e.lost, 12):
						_fx.append({kind = &"ball", pos = e.pos + Vector2(0, -20), vel = Vector2(_rng.randf_range(-220, 220), _rng.randf_range(-420, -160)), t = 0.0, life = 1.4, grav = 1100.0, gold = false})
			&"shielded":
				if loud:
					Sfx.play(&"shield")
				_ring(Vector2(sim.ship_x, Tune.SHIP_Y), Look.GOLD, 70.0, 0.4)
			&"saucer":
				if loud:
					Sfx.play(&"saucer", 1.0, -8.0)
			&"saucer_kill":
				if loud:
					Sfx.play(&"jackpot")
				_burst(e.pos, Look.VIOLET, 24, 300.0, 0.7, 400.0)
				_ring(e.pos, Look.GOLD, 60.0, 0.45)
				_pop(e.pos + Vector2(0, 30), "+SPIN", Look.GOLD, 26)
				shake(0.45)
				hit_stop(3)
			&"pocket":
				_pocket_lit[e.pos] = 0.0
				var col := _pocket_color(e.pocket)
				if loud:
					Sfx.play(&"start" if e.pocket == Board.Pocket.START else &"pocket", 1.15 if e.gold else 1.0, -2.0)
				_pop(e.pos + Vector2(0, -26), "+%d" % e.pay, Look.GOLD if e.gold else col, 26 if e.pay < 10 else 32)
				_burst(e.pos, col, 10, 180.0, 0.4)
				var bpos: Vector2 = e.get("ball_pos", e.pos)
				var bvel: Vector2 = e.get("vel", Vector2(0, 160))
				_sinking.append({
					mode = &"pocket", pos = bpos, target = e.pos,
					vy = clampf(bvel.y * 0.45, 70.0, 180.0), gold = e.gold, t = 0.0, life = 0.24,
				})
				if e.pay >= JACKPOT_PAY:
					_jackpot(e.pos, e.pay, loud)
			&"catch":
				if loud:
					Sfx.play(&"catch", 1.2 if e.gold else _rng.randf_range(0.95, 1.08), -6.0)
				_pop(e.pos + Vector2(0, -24), "+%d" % e.pay, Look.GOLD if e.gold else Look.INK, 20)
				_cup_bounce = 1.0
				var rx := clampf(float(e.get("rel_x", 0.0)), -_cup_half + 7.0, _cup_half - 7.0)
				_sinking.append({
					mode = &"cup", rel_x = rx, y = e.pos.y,
					gold = e.gold, t = 0.0, life = 0.20,
				})
			&"tulip":
				if loud:
					Sfx.play(&"tulip", 1.2 if e.open else 0.9, -8.0)
			&"drop":
				if loud:
					Sfx.play(&"drop", 1.0, -9.0)
			&"spin":
				if loud:
					Sfx.play(&"spin", 1.0, -8.0)
			&"reel_stop":
				if loud:
					Sfx.play(&"reel", 1.0 + e.reel * 0.08, -6.0)
			&"reach":
				if loud:
					Sfx.play(&"reach")
				_pop(Tune.REEL_CENTER + Vector2(0, -64), "REACH!", Look.PINK, 28)
			&"prize":
				_prize(e.prize, loud)
			&"fever_end":
				_pop(Tune.REEL_CENTER + Vector2(0, -64), "fever over", Look.MUTED, 22)
			&"clear":
				if loud:
					Sfx.play(&"clear")
				shake(0.3)
			&"broke_house":
				if loud:
					Sfx.play(&"jackpot")
				shake(0.65)
				_flash = 1.0
				_flash_color = Look.GOLD
				var center := Vector2(Tune.W * 0.5, 420.0)
				_ring(center, Look.GOLD, 240.0, 0.9)
				_ring(center, Look.PINK, 175.0, 0.7)
				_ring(center, Look.CYAN, 115.0, 0.5)
				_burst(center, Look.GOLD, 48, 360.0, 1.1, 320.0)
				for i in 24:
					var a := -PI * 0.5 + _rng.randf_range(-0.95, 0.95)
					var spd := _rng.randf_range(260.0, 520.0)
					_fx.append({
						kind = &"ball", pos = center + Vector2(_rng.randf_range(-120, 120), _rng.randf_range(-30, 30)),
						vel = Vector2(cos(a), sin(a)) * spd, t = 0.0, life = 1.6, grav = 900.0, gold = i % 2 == 0,
					})
			&"bust":
				if loud:
					Sfx.play(&"bust")
				shake(0.75)


func _prize(prize: String, loud: bool) -> void:
	var label: String = {
		fever = "FEVER!", pierce = "PIERCING BOLTS", spread = "SPREAD SHOT",
		shield = "SHIELD", magnet = "WIDE TRAY", chips = "+%d" % Reels.CHIPS_PAY,
	}[prize]
	if loud:
		Sfx.play(&"fever" if prize == "fever" else &"prize")
	_pop(Tune.REEL_CENTER + Vector2(0, -70), label, Look.GOLD if prize != "fever" else Look.PINK, 40 if prize == "fever" else 30)
	if prize == "fever":
		shake(0.5)
	_flash = 1.0 if prize == "fever" else 0.4
	_flash_color = Look.PINK if prize == "fever" else Look.GOLD
	_ring(Tune.REEL_CENTER, Look.GOLD, 160.0, 0.6)


## A pocket paid JACKPOT_PAY or more (a gold ball in a tulip or the open
## attacker): the cabinet goes off. Lamps flash, the board jolts and holds, and a
## fountain of balls jumps out of the pocket under a big count.
func _jackpot(at: Vector2, pay: int, loud: bool) -> void:
	if loud:
		Sfx.play(&"jackpot", 1.0, -4.0)
	shake(0.6)
	hit_stop(4)
	_flash = maxf(_flash, 0.7)
	_flash_color = Look.GOLD
	_ring(at, Look.GOLD, 120.0, 0.7)
	_ring(at, Look.PINK, 80.0, 0.55)
	_ring(at, Look.CYAN, 48.0, 0.4)
	_burst(at, Look.GOLD, 28, 300.0, 0.8, 360.0)
	for i in mini(pay, 24):
		var a := -PI * 0.5 + _rng.randf_range(-0.7, 0.7)
		var spd := _rng.randf_range(280.0, 560.0)
		_fx.append({
			kind = &"ball", pos = at + Vector2(_rng.randf_range(-10, 10), -6),
			vel = Vector2(cos(a), sin(a)) * spd, t = 0.0, life = 1.3, grav = 1000.0, gold = i % 3 == 0,
		})
	_pop(at + Vector2(0, -70), "JACKPOT", Look.GOLD, 40)


func _pocket_color(kind: int) -> Color:
	match kind:
		Board.Pocket.START:
			return Look.GREEN
		Board.Pocket.SIDE:
			return Look.CYAN
		Board.Pocket.TULIP:
			return Look.PINK
	return Look.GOLD


func _burst(p: Vector2, c: Color, n: int, speed: float, life: float, grav := 0.0) -> void:
	for i in n:
		var a := _rng.randf() * TAU
		_fx.append({kind = &"spark", pos = p, vel = Vector2(cos(a), sin(a)) * speed * _rng.randf_range(0.3, 1.0), t = 0.0, life = life * _rng.randf_range(0.6, 1.0), color = c, grav = grav})


func _shatter(p: Vector2, type: int, row: int, gold: bool) -> void:
	for i in 4:
		var a := _rng.randf() * TAU
		_fx.append({
			kind = &"shard", pos = p + Vector2(_rng.randf_range(-6, 6), _rng.randf_range(-6, 6)),
			vel = Vector2(cos(a) * _rng.randf_range(80, 210), _rng.randf_range(-240, -60)),
			rot = _rng.randf() * TAU, spin = _rng.randf_range(-14.0, 14.0),
			type = type, row = row, gold = gold,
			t = 0.0, life = _rng.randf_range(0.45, 0.72), grav = 880.0,
		})


func _ring(p: Vector2, c: Color, r: float, life: float) -> void:
	_fx.append({kind = &"ring", pos = p, vel = Vector2.ZERO, t = 0.0, life = life, color = c, r = r})


func _pop(p: Vector2, s: String, c: Color, size := 24) -> void:
	_pops.append({pos = p, text = s, color = c, size = size, t = 0.0})


# --- layer 1: the static face ------------------------------------------------

func _draw_face() -> void:
	var ci := _face
	var floor_num := sim.floor_number() if sim else 1
	var is_guard := sim != null and Floors.is_guard(sim.wave)
	var th := Look.floor_theme(floor_num)
	var bg_drawn := Art.draw(ci, Art.backglass(floor_num), Vector2(Tune.W * 0.5, 690.0), Vector2(720.0, 1200.0))
	var frame_drawn := Art.draw(ci, &"cabinet_frame", Vector2(Tune.W * 0.5, 690.0), Vector2(720.0, 1200.0))
	if not bg_drawn or not frame_drawn:
		var outer := Rect2(6, 96, Tune.W - 12, Tune.H - 104)
		Look.rounded(ci, outer.grow(4), 30, Color(0.02, 0.015, 0.05))
		var r := Rect2(Tune.LEFT - 6, 100, Tune.RIGHT - Tune.LEFT + 12, Tune.H - 112)
		ci.draw_polygon(PackedVector2Array([r.position, Vector2(r.end.x, r.position.y), r.end, Vector2(r.position.x, r.end.y)]),
			PackedColorArray([Look.FACE_TOP, Look.FACE_TOP, Look.FACE_BOTTOM, Look.FACE_BOTTOM]))
	var edge_col: Color = Look.GOLD if is_guard else th.edge
	var inner_col: Color = Look.RED if is_guard else th.inner
	Look.rounded(ci, Rect2(19, 109, 682, 1150), 22, Color(edge_col, 0.92), false, 3.0)
	Look.rounded(ci, Rect2(25, 115, 670, 1138), 20, Color(inner_col, 0.72), false, 2.0)
	if sim == null:
		return
	var b := sim.board
	# Danger line: the House must not reach it.
	var x := Tune.LEFT + 6.0
	while x < Tune.RIGHT - 10.0:
		ci.draw_line(Vector2(x, Tune.INVADED_Y), Vector2(x + 10.0, Tune.INVADED_Y), Color(Look.RED, 0.42), 2.2)
		x += 20.0
	# The ship's metallic rail (cushioned with cyan bumper pads if Padded rail is owned).
	if sim.level(&"padded_rail") > 0:
		var rr_pad := Rect2(Tune.LEFT + 6.0, Tune.SHIP_Y + 15.0, Tune.RIGHT - Tune.LEFT - 12.0, 10.0)
		Look.rounded(ci, rr_pad, 5.0, Color(0.08, 0.36, 0.48, 0.92))
		Look.rounded(ci, rr_pad, 5.0, Color(Look.CYAN, 0.65), false, 1.5)
		var sx := Tune.LEFT + 44.0
		while sx < Tune.RIGHT - 20.0:
			ci.draw_line(Vector2(sx, rr_pad.position.y + 1.0), Vector2(sx, rr_pad.end.y - 1.0), Color(0.02, 0.04, 0.08, 0.7), 2.0)
			sx += 38.0
		for bx in [Tune.LEFT + 9.0, Tune.RIGHT - 9.0]:
			ci.draw_rect(Rect2(bx - 3.0, rr_pad.position.y - 1.0, 6.0, rr_pad.size.y + 2.0), Look.BRASS)
	else:
		ci.draw_line(Vector2(Tune.LEFT + 4.0, Tune.SHIP_Y + 21), Vector2(Tune.RIGHT - 4.0, Tune.SHIP_Y + 21), Color(0, 0, 0, 0.45), 4.0)
		ci.draw_line(Vector2(Tune.LEFT + 4.0, Tune.SHIP_Y + 20), Vector2(Tune.RIGHT - 4.0, Tune.SHIP_Y + 20), Color(Look.CYAN, 0.35), 2.0)
	# Guide rails & shoulder walls (index 6+ skip the reel box and its roof).
	for w in b.walls.slice(6):
		Sprites.rail_brass(ci, w[0], w[1], w[2])
	# Reel roof & curved 3D slot drums behind the symbol layer.
	if not Art.draw(ci, &"reel_roof", Vector2(Tune.REEL_CENTER.x, Tune.REEL_CENTER.y - Tune.REEL_SIZE.y * 0.5 - 12.0), Vector2(260, 64)):
		for w in b.walls.slice(4, 6):
			Sprites.rail_brass(ci, w[0], w[1], w[2])
	if not Art.draw(ci, &"reel_drums", Tune.REEL_CENTER, Vector2(220, 96)):
		var rr := Rect2(Tune.REEL_CENTER - Tune.REEL_SIZE / 2.0, Tune.REEL_SIZE)
		Look.rounded(ci, rr, 8, Color(0.015, 0.01, 0.03))
	for i in b.pins.size():
		Sprites.pin(ci, b.pins[i], th.pin, b.is_gold(i))
	if sim.level(&"bent_nail") > 0:
		var spk := b.pockets[0]
		var lip_x: float = spk.half + Tune.PIN_R + 1.0
		for s_dir in [-1.0, 1.0]:
			var lp: Vector2 = spk.pos + Vector2(s_dir * lip_x, 0.0)
			ci.draw_arc(lp, 8.5, 0.0, TAU, 16, Color(Look.GREEN, 0.85), 2.0, true)
			ci.draw_line(lp, lp + Vector2(s_dir * 5.0, -5.0), Look.GOLD, 2.5, true)
	# Outlined pay labels under the pockets (reflecting bought fixture bonuses).
	for pk in b.pockets:
		var pay := sim.pocket_pay(pk)
		var boosted := pay > int(pk.pay)
		var label: String = "+%d" % pay
		var c := Look.GOLD if boosted else _pocket_color(pk.kind)
		var fsz := 14 if boosted else 13
		var off := Vector2(0, 38) if pk.kind != Board.Pocket.ATTACKER else Vector2(0, 36)
		_label_outlined(ci, pk.pos + off, label, fsz, Color(c, 0.96 if boosted else 0.88))
	_label_outlined(ci, b.pockets[0].pos + Vector2(0, 54), "SPIN", 10, Color(Look.GREEN, 0.78))


func _label_outlined(ci: CanvasItem, pos: Vector2, text: String, size: int, color: Color) -> void:
	ci.draw_string_outline(Look.display, pos - Vector2(120, 0), text, HORIZONTAL_ALIGNMENT_CENTER, 240, size, 4, Color(0.01, 0.01, 0.03, 0.85))
	ci.draw_string(Look.display, pos - Vector2(120, 0), text, HORIZONTAL_ALIGNMENT_CENTER, 240, size, color)


# --- layer 2: back field (behind balls) --------------------------------------

func _draw_field_back() -> void:
	if sim == null:
		return
	var ci := _field_back
	var s := sim
	var b := s.board
	var reach := _reach_k()
	if reach > 0.0:
		# The room dims around the reels while the last one crawls; the House,
		# balls and reels draw on top.
		ci.draw_rect(Rect2(Vector2.ZERO, BOARD), Color(0.0, 0.0, 0.02, 0.32 * minf(reach * 5.0, 1.0)))
	for sp in b.spinners:
		Sprites.windmill(ci, sp.pos, sp.angle, sp.r)
	for i in b.pockets.size():
		var pk: Dictionary = b.pockets[i]
		Sprites.pocket_back(ci, pk, _tulip_open.get(i, 1.0 if pk.open else 0.0))
	_reels(ci)
	var frame := int(s.origin.x / 14.0) % 2
	var phase := s.origin.x * 0.16
	var ship_pos := Vector2(s.ship_x, Tune.SHIP_Y)
	for inv in s.invaders:
		if inv.alive:
			var ip := s.invader_pos(inv)
			var look_dir := (ship_pos - ip).normalized()
			Sprites.invader(ci, ip, inv.kind, inv.gold, frame, inv.hit_t, inv.hp, inv.row, phase, look_dir, inv)
	if s.boss_alive():
		Sprites.boss(ci, s, _t)
	if s.saucer_on:
		Sprites.saucer(ci, Vector2(s.saucer_x, Tune.SAUCER_Y), _t)
	var blink := s.invuln > 0.0 and int(s.invuln * 14.0) % 2 == 0
	var barrels := 1 + s.level(&"twin_barrel")
	var p_primed := s.pierce_primed() or s.pierce_t > 0.0
	var deep_cup := s.level(&"deep_cup")
	if s.phase != Sim.Phase.BUST or s.bust_reason != "invaded":
		Sprites.ship_back(ci, s.ship_x, Tune.SHIP_Y, clampf(s.ship_vx / Tune.SHIP_SPEED, -1, 1),
			_cup_half, s.fever_t > 0.0, blink, _barrel_recoil, _cup_bounce, barrels, p_primed, deep_cup, s.launcher)


func _reels(ci: CanvasItem) -> void:
	var s := sim
	var center := Tune.REEL_CENTER
	var w := Tune.REEL_SIZE.x / 3.0
	var radius := Tune.REEL_SIZE.y * 0.5
	for i in 3:
		var cx := center.x + (i - 1) * w
		var final_sym: int = s.last_symbols[i]
		var spinning := false
		var roll := 0.0
		if not s.spin.is_empty():
			final_sym = s.spin.symbols[i]
			var stop: float = (Sim.REEL_STOPS[i] * Tune.SPIN_TIME) if i < 2 else s.spin.len
			if s.spin.t < stop:
				spinning = true
				roll = -_reel_left(i, s.spin)
		var base := final_sym
		var frac := 0.0
		if spinning:
			base = posmod(final_sym + floori(roll), Reels.COUNT)
			frac = roll - floorf(roll)
		for k in [-1, 0, 1]:
			var sym := posmod(base - k, Reels.COUNT)
			var ang: float = (k + frac) * 0.95
			if absf(ang) > 1.02:
				continue
			var y := center.y + sin(ang) * radius * 0.88
			var squash := cos(ang)
			var alpha := clampf(squash * 1.4 - 0.15, 0.0, 1.0)
			Sprites.symbol(ci, Vector2(cx, y), sym, squash, alpha if spinning or k == 0 else alpha * 0.55)
	# Chrome frame bezel & glass sheen drawn OVER the rolling symbols.
	var rr := Rect2(center - Tune.REEL_SIZE / 2.0, Tune.REEL_SIZE)
	if not Art.draw(ci, &"reel_frame", center, Vector2(256, 128)):
		Look.rounded(ci, rr.grow(4), 10, Color(0.55, 0.58, 0.68), false, 4)
	var reach := _reach_k()
	if reach > 0.0:
		# The two matched reels pulse and the last one is boxed in pink.
		var beat := 0.5 + 0.5 * sin(_t * (10.0 + 8.0 * reach))
		Look.rounded(ci, rr.grow(7), 12, Color(Look.PINK, (0.45 + 0.45 * beat) * minf(reach * 4.0, 1.0)), false, 3.0)
		var last := Rect2(center.x + w * 0.5, rr.position.y, w, rr.size.y)
		Look.rounded(ci, last.grow(2), 6, Color(Look.GOLD, 0.35 + 0.5 * beat), false, 2.5)
	# Hold lamps: banked spins.
	var lamps := s.max_holds()
	for i in lamps:
		var lp := Vector2(center.x - (lamps - 1) * 9.0 + i * 18, rr.end.y + 20)
		ci.draw_circle(lp, 5.2, Color(0.04, 0.06, 0.08))
		ci.draw_circle(lp, 4.0, Look.GREEN if i < s.holds else Color(Look.GREEN, 0.18))


## Symbols reel `i` has left to pass before it lands. Every reel runs at
## REEL_SPEED and lands exactly on its symbol. On a reach the last reel keeps
## running past the second's stop, then slows into a crawl over the reach's extra
## time, easing out so it creeps past the last few symbols.
func _reel_left(i: int, sp: Dictionary) -> float:
	var t: float = sp.t
	if i < 2 or not sp.reach:
		var stop: float = Sim.REEL_STOPS[i] * Tune.SPIN_TIME if i < 2 else sp.len
		return maxf(stop - t, 0.0) * REEL_SPEED
	var t0: float = Sim.REEL_STOPS[1] * Tune.SPIN_TIME
	var span: float = sp.len - t0
	# The crawl starts at full speed: d/du of crawl * (1 - u)^REACH_EASE at 0.
	var crawl: float = REEL_SPEED * span / REACH_EASE
	if t < t0:
		return crawl + (t0 - t) * REEL_SPEED
	return crawl * pow(1.0 - clampf((t - t0) / span, 0.0, 1.0), REACH_EASE)


## 0 outside a reach, rising 0..1 through the last reel's crawl.
func _reach_k() -> float:
	if sim == null or sim.spin.is_empty() or not sim.spin.reach:
		return 0.0
	var t0: float = Sim.REEL_STOPS[1] * Tune.SPIN_TIME
	if sim.spin.t < t0:
		return 0.0
	return clampf((sim.spin.t - t0) / (sim.spin.len - t0), 0.0, 1.0)


## Ticks each symbol the reach's last reel creeps past, higher as it slows.
func _reach_ticks() -> void:
	if _reach_k() <= 0.0:
		_reach_tick = -1
		return
	var left := ceili(_reel_left(2, sim.spin))
	if left != _reach_tick:
		_reach_tick = left
		if not demo and left > 0:
			Sfx.play(&"reel", 1.5 - 0.05 * minf(left, 8.0), -12.0)


# --- layer 3: balls & bolts (between back pocket chutes and front lips) -------

func _draw_balls() -> void:
	if sim == null:
		return
	var ci := _balls
	var s := sim
	for ball in s.balls:
		Sprites.ball_shadow(ci, ball.pos)
	for ball in s.balls:
		Sprites.ball(ci, ball.pos, ball.gold)
	for sb in _sinking:
		var k: float = sb.t / sb.life
		var fade := clampf(1.0 - maxf(k - 0.60, 0.0) / 0.40, 0.0, 1.0)
		var scl := lerpf(1.0, 0.80, k)
		var pos: Vector2 = Vector2(s.ship_x + sb.rel_x, sb.y) if sb.mode == &"cup" else sb.pos
		Sprites.ball(ci, pos, sb.gold, scl, fade)
	for bolt in s.bolts:
		var tail := bolt.pos - bolt.vel.normalized() * 24.0
		var c := Look.PINK if bolt.pierce else Look.CYAN
		ci.draw_line(tail, bolt.pos, c, 4.5, true)
		ci.draw_line(tail, bolt.pos, Color(1, 1, 1, 0.92), 1.8, true)
	for shot in s.shots:
		var zig := 4.2 if int(_t * 16.0 + shot.x) % 2 == 0 else -4.2
		var pts := PackedVector2Array([shot + Vector2(0, -16), shot + Vector2(zig, -10), shot + Vector2(-zig, -4), shot + Vector2(0, 2)])
		ci.draw_polyline(pts, Look.RED.lightened(0.15), 3.6, true)
		ci.draw_polyline(pts, Color(1, 0.85, 0.85, 0.9), 1.4, true)


# --- layer 4: front field (translucent pocket rims, cup lip, fx, pop-ups) ----

func _draw_field_front() -> void:
	if sim == null:
		return
	var ci := _field_front
	var s := sim
	for i in s.board.pockets.size():
		var pk: Dictionary = s.board.pockets[i]
		var lit: float = _pocket_lit.get(pk.pos, 9.0)
		Sprites.pocket_front(ci, pk, _tulip_open.get(i, 1.0 if pk.open else 0.0), _t, lit)
	var blink := s.invuln > 0.0 and int(s.invuln * 14.0) % 2 == 0
	if s.phase != Sim.Phase.BUST or s.bust_reason != "invaded":
		Sprites.ship_front(ci, s.ship_x, Tune.SHIP_Y, clampf(s.ship_vx / Tune.SHIP_SPEED, -1, 1),
			_cup_half, s.shield, blink, _cup_bounce, s.level(&"deep_cup"), s.insurance_ready())
	for f in _fx:
		var k: float = 1.0 - f.t / f.life
		match f.kind:
			&"spark":
				ci.draw_line(f.pos, f.pos - f.vel * 0.03, Color(f.color, k), 2.5, true)
			&"shard":
				Sprites.shard(ci, f.pos, f.type, f.row, f.gold, f.rot, 0.65 + 0.35 * k, clampf(k * 1.4, 0.0, 1.0))
			&"ring":
				ci.draw_arc(f.pos, f.r * (0.3 + 0.7 * (1.0 - k)), 0, TAU, 32, Color(f.color, k), 3.0, true)
			&"ball":
				Sprites.ball(ci, f.pos, f.get("gold", false), 0.95, clampf(k * 1.5, 0.0, 1.0))
	for p in _pops:
		var a := clampf(1.6 - p.t * 1.6, 0.0, 1.0)
		var at: Vector2 = p.pos + Vector2(0, -40.0 * p.t)
		ci.draw_string_outline(Look.display, at - Vector2(200, 0), p.text, HORIZONTAL_ALIGNMENT_CENTER, 400, p.size, 6, Color(0, 0, 0, 0.75 * a))
		ci.draw_string(Look.display, at - Vector2(200, 0), p.text, HORIZONTAL_ALIGNMENT_CENTER, 400, p.size, Color(p.color, a))


# --- layer 5: additive glow --------------------------------------------------

func _draw_glow() -> void:
	var ci := _glow
	var pulse := 0.5 + 0.5 * sin(_t * 2.0)
	var fever := sim != null and sim.fever_t > 0.0
	var floor_num := sim.floor_number() if sim else 1
	var guard := sim != null and Floors.is_guard(sim.wave)
	var th := Look.floor_theme(floor_num)
	var edge: Color = th.edge
	if fever:
		edge = Color.from_hsv(fmod(_t * 0.6, 1.0), 0.7, 1.0)
	elif guard:
		var alert: Color = Look.RED if floor_num >= Tune.FLOORS else Look.GOLD
		edge = edge.lerp(alert, 0.45 + 0.55 * pulse)
	var a := (0.20 if fever else (0.16 if guard else 0.11)) + (0.08 if guard else 0.05) * pulse
	Look.glow_rect(ci, Rect2(0, 86, 22, Tune.H - 86), Color(edge, a))
	Look.glow_rect(ci, Rect2(Tune.W - 22, 86, 22, Tune.H - 86), Color(edge, a))
	Look.glow_rect(ci, Rect2(20, 88, Tune.W - 40, 22), Color(edge, a))
	if _flash > 0.0:
		Look.glow_rect(ci, Rect2(-200, -200, Tune.W + 400, Tune.H + 400), Color(_flash_color, 0.20 * _flash))
	if sim == null:
		return
	var s := sim
	for bolt in s.bolts:
		Look.glow(ci, bolt.pos, 22.0, Color(Look.PINK if bolt.pierce else Look.CYAN, 0.55))
	for shot in s.shots:
		Look.glow(ci, shot, 18.0, Color(Look.RED, 0.5))
	for inv in s.invaders:
		if inv.alive and inv.gold:
			Look.glow(ci, s.invader_pos(inv), 32.0, Color(Look.GOLD, 0.26 + 0.10 * pulse))
	for ball in s.balls:
		if ball.gold:
			Look.glow(ci, ball.pos, 15.0, Color(Look.GOLD, 0.40))
	for i in s.board.pins.size():
		if s.board.is_gold(i):
			Look.glow(ci, s.board.pins[i], 11.0, Color(Look.GOLD, 0.16 + 0.06 * pulse))
	if s.saucer_on:
		Look.glow(ci, Vector2(s.saucer_x, Tune.SAUCER_Y), 44.0, Color(Look.VIOLET, 0.45))
	for pk in s.board.pockets:
		var c := _pocket_color(pk.kind)
		var lit: float = _pocket_lit.get(pk.pos, 9.0)
		var k := 0.14 + clampf(1.0 - lit / 0.5, 0.0, 1.0) * 0.55
		if pk.kind == Board.Pocket.ATTACKER:
			k = 0.48 + 0.22 * pulse if pk.open else 0.04
		elif pk.kind == Board.Pocket.TULIP and pk.open:
			k += 0.22
		Look.glow(ci, pk.pos + Vector2(0, 8), 28.0 + Board.mouth(pk), Color(c, k))
	if not s.spin.is_empty() and s.spin.reach and s.spin.t > Sim.REEL_STOPS[1] * Tune.SPIN_TIME:
		Look.glow_rect(ci, Rect2(Tune.REEL_CENTER - Tune.REEL_SIZE * 0.75, Tune.REEL_SIZE * 1.5), Color(Look.PINK, 0.25 + 0.2 * sin(_t * 20.0)))
	if s.phase != Sim.Phase.BUST or s.bust_reason != "invaded":
		var thr := Vector2(s.ship_x, Tune.SHIP_Y + 18)
		Look.glow(ci, thr, 24.0 + 4.0 * sin(_t * 30.0), Color(Look.PINK if fever else Look.CYAN, 0.40))
		if s.pierce_primed() or s.pierce_t > 0.0:
			var lean := clampf(s.ship_vx / Tune.SHIP_SPEED, -1, 1) * 3.5
			Look.glow(ci, Vector2(s.ship_x + lean, Tune.SHIP_Y - 31.0), 16.0 + 3.0 * pulse, Color(Look.PINK, 0.52))
	for f in _fx:
		if f.kind == &"spark":
			Look.glow(ci, f.pos, 8.0, Color(f.color, 0.5 * (1.0 - f.t / f.life)))


# --- layer 6: HUD ------------------------------------------------------------

func _draw_hud() -> void:
	if sim == null or demo:
		return
	var ci := _hud
	var s := sim
	if s.boss_alive() and s.phase == Sim.Phase.PLAYING:
		Sprites.boss_bar(ci, s)
	Sprites.ball(ci, Vector2(Tune.LEFT + 16, 52), false, 1.1)
	var low := s.tray < 10 and s.phase == Sim.Phase.PLAYING
	var tc := Look.RED if low and int(_t * 4.0) % 2 == 0 else Look.INK
	# While it rolls by more than a shot or a catch the count glows gold going
	# up and red going down.
	var rolling := absf(float(s.tray) - _tray_shown) >= 2.0
	if rolling:
		tc = Look.GOLD if _tray_dir > 0 else Look.RED.lightened(0.2)
	var shown := roundi(_tray_shown)
	var big := rolling and absf(float(s.tray) - _tray_shown) > 8.0
	ci.draw_string(Look.display, Vector2(Tune.LEFT + 34, 66), str(shown), HORIZONTAL_ALIGNMENT_LEFT, -1, 44 if big else 40, tc)
	ci.draw_string(Look.sans_bold, Vector2(Tune.LEFT + 36, 86), "BALLS", HORIZONTAL_ALIGNMENT_LEFT, -1, 13, Look.MUTED)
	var is_guard := Floors.is_guard(s.wave)
	var after_hours := s.floor_number() > Tune.FLOORS
	var head := "FLOOR %d · %s" % [s.floor_number(), "GUARD" if is_guard else "WAVE %d" % s.wave_in_floor()]
	if after_hours:
		head = "AFTER HOURS · WAVE %d" % s.wave
	var head_col: Color = Look.PINK if is_guard else Look.GOLD
	Look.text(ci, Vector2(Tune.W / 2.0, 58), head, 20 if after_hours else 24, head_col)
	if is_guard:
		ci.draw_line(Vector2(Tune.W * 0.5 - 92, 32), Vector2(Tune.W * 0.5 + 92, 32), Color(Look.GOLD, 0.72), 2.0, true)
	Look.text(ci, Vector2(Tune.W / 2.0, 80), "%s · clear bonus +%d" % [Floors.floor_name(s.floor_number()).to_lower(), s.clear_bonus_at(s.wave)], 14, Look.MUTED, Look.sans)
	Look.rounded(ci, PAUSE_RECT, 10, Color(0.08, 0.08, 0.16, 0.75))
	Look.rounded(ci, PAUSE_RECT, 10, Color(0.55, 0.60, 0.78, 0.45), false, 1.5)
	ci.draw_rect(Rect2(PAUSE_RECT.position + Vector2(16, 14), Vector2(5, 18)), Look.INK)
	ci.draw_rect(Rect2(PAUSE_RECT.position + Vector2(26, 14), Vector2(5, 18)), Look.INK)
	var x := Tune.RIGHT - 130.0
	var powers := []
	if s.fever_t > 0.0:
		powers.append(["FEVER", clampf(s.fever_t / s.fever_len(), 0.0, 1.0), Look.PINK])
	if s.spread_t > 0.0:
		powers.append(["SPREAD", clampf(s.spread_t / s.power_len(), 0.0, 1.0), Look.RED])
	if s.pierce_t > 0.0:
		powers.append(["PIERCE", clampf(s.pierce_t / s.power_len(), 0.0, 1.0), Look.PINK])
	if s.magnet_t > 0.0:
		powers.append(["WIDE", clampf(s.magnet_t / s.power_len(), 0.0, 1.0), Look.CYAN])
	if s.shield:
		powers.append(["SHIELD", 1.0, Look.GOLD])
	if s.insurance_ready():
		powers.append(["INSURED", 1.0, Look.GOLD])
	var compact := powers.size() > 3
	var y := 22.0 if compact else 28.0
	var step := 12.0 if compact else 19.0
	var fsz := 11 if compact else 13
	var bar_h := 6.0 if compact else 8.0
	for p in powers:
		ci.draw_string(Look.display, Vector2(x - 120, y + fsz - 1), p[0], HORIZONTAL_ALIGNMENT_RIGHT, 160, fsz, p[2])
		ci.draw_rect(Rect2(x + 46, y + 2, 26, bar_h), Color(p[2], 0.2))
		ci.draw_rect(Rect2(x + 46, y + 2, 26 * p[1], bar_h), p[2])
		y += step
	_draw_fixture_rack(ci, s)
	if _elev_t > 0.0:
		_draw_elevator(ci)


func _draw_fixture_rack(ci: CanvasItem, s: Sim) -> void:
	if s.fixtures.is_empty():
		return
	var owned: Array[StringName] = []
	for id: StringName in s.pool:
		if s.fixtures.has(id):
			owned.append(id)
	var step := 30.0
	var w := owned.size() * step + 14.0
	var rect := Rect2(Tune.W * 0.5 - w * 0.5, 1215.0, w, 30.0)
	Look.rounded(ci, rect, 9.0, Color(0.03, 0.025, 0.08, 0.88))
	Look.rounded(ci, rect, 9.0, Color(Look.BRASS, 0.55), false, 1.4)
	for i in owned.size():
		var id: StringName = owned[i]
		var pos := Vector2(rect.position.x + 7.0 + step * (i + 0.5), 1230.0)
		var alpha := 0.32 if (id == &"insurance" and not s.insurance_ready()) else 1.0
		Art.draw(ci, StringName("fix_" + String(id)), pos, Vector2(24, 24), 0.0, Vector2.ONE, Color(1, 1, 1, alpha))
		var lv := s.level(id)
		if lv > 1:
			_label_outlined(ci, pos + Vector2(9, 10), str(lv), 10, Look.GOLD)


func _draw_elevator(ci: CanvasItem) -> void:
	var k := clampf(1.0 - _elev_t / ELEV_LEN, 0.0, 1.0)
	var fade := clampf(minf(k * 5.0, (1.0 - k) * 3.0), 0.0, 1.0)
	var sweep := ease(clampf(k / 0.72, 0.0, 1.0), -2.0)
	# Brief parting brass doors along the cabinet inner flanks.
	var door_w := (1.0 - clampf(k / 0.55, 0.0, 1.0)) * 78.0
	if door_w > 1.0:
		ci.draw_rect(Rect2(Tune.LEFT, 118.0, door_w, 1130.0), Color(0.06, 0.045, 0.11, 0.55 * fade))
		ci.draw_rect(Rect2(Tune.RIGHT - door_w, 118.0, door_w, 1130.0), Color(0.06, 0.045, 0.11, 0.55 * fade))
		ci.draw_line(Vector2(Tune.LEFT + door_w, 118.0), Vector2(Tune.LEFT + door_w, 1248.0), Color(Look.BRASS, 0.8 * fade), 2.5)
		ci.draw_line(Vector2(Tune.RIGHT - door_w, 118.0), Vector2(Tune.RIGHT - door_w, 1248.0), Color(Look.BRASS, 0.8 * fade), 2.5)
	# Semicircular brass art-deco elevator floor dial at top center.
	var dc := Vector2(Tune.W * 0.5, 214.0)
	var r := 84.0
	var pts := PackedVector2Array([dc])
	for i in 25:
		var ang := PI + (i / 24.0) * PI
		pts.append(dc + Vector2(cos(ang), sin(ang)) * r)
	ci.draw_colored_polygon(pts, Color(0.04, 0.03, 0.09, 0.92 * fade))
	ci.draw_arc(dc, r, PI, TAU, 28, Color(Look.BRASS, 0.95 * fade), 3.0, true)
	ci.draw_arc(dc, r - 6.0, PI, TAU, 28, Color(Look.floor_theme(_elev_to).edge, 0.65 * fade), 1.5, true)
	for idx in 6:
		var f_num := idx + 1
		var ang := lerpf(PI * 1.12, PI * 1.88, idx / 5.0)
		var tp := dc + Vector2(cos(ang), sin(ang)) * (r - 20.0)
		var lit := f_num == _elev_to
		if f_num <= Tune.FLOORS:
			Look.text(ci, tp + Vector2(0, 5), str(f_num), 14 if lit else 12,
				Color(Look.GOLD if lit else Look.INK, (1.0 if lit else 0.55) * fade), Look.display)
		else:
			var dp := PackedVector2Array([tp + Vector2(0, -6), tp + Vector2(5, 0), tp + Vector2(0, 6), tp + Vector2(-5, 0)])
			ci.draw_colored_polygon(dp, Color(Look.GOLD if lit else Look.PINK, (1.0 if lit else 0.7) * fade))
	var a_from := lerpf(PI * 1.12, PI * 1.88, (_elev_from - 1) / 5.0)
	var a_to := lerpf(PI * 1.12, PI * 1.88, (_elev_to - 1) / 5.0)
	var ang := lerpf(a_from, a_to, sweep)
	ci.draw_line(dc, dc + Vector2(cos(ang), sin(ang)) * (r - 30.0), Color(Look.GOLD, 0.98 * fade), 3.0, true)
	ci.draw_circle(dc, 5.5, Color(Look.BRASS, fade))
