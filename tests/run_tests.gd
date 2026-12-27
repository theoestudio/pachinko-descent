extends SceneTree
## Headless checks for the sim, the board, the reels, the daily seed, the
## telemetry row and the length of every packed sound. Exit code 1 on any failure.
##   godot --headless --script tests/run_tests.gd

var _failed := 0
var _passed := 0


func _init() -> void:
	_determinism()
	_board()
	_no_cradles()
	_balls_settle()
	_reel_odds()
	_economy()
	_phases()
	_floors()
	_formations()
	_pieces()
	_bosses()
	_cashier()
	_challenges()
	_club()
	_profile()
	_daily()
	_telemetry()
	_more_games()
	_packed_audio()
	print("\n%d passed, %d failed" % [_passed, _failed])
	quit(1 if _failed > 0 else 0)


func check(ok: bool, what: String) -> void:
	if ok:
		_passed += 1
	else:
		_failed += 1
		printerr("FAIL: ", what)


func _play(s: Sim, bot: Autopilot, frames: int) -> void:
	for i in frames:
		if s.is_over():
			return
		var d := bot.decide(s)
		s.step(d.move, d.target, d.fire)
		if s.phase == Sim.Phase.SETTLED:
			s.next_wave()


func _determinism() -> void:
	var a := Sim.create(42)
	var b := Sim.create(42)
	_play(a, Autopilot.new(0.8, 9), 3600)
	_play(b, Autopilot.new(0.8, 9), 3600)
	check(a.tray == b.tray and a.stats.kills == b.stats.kills and a.stats.spins == b.stats.spins, "same seed and inputs give the same run")
	for f in range(1, Tune.FLOORS + 2):
		check(Sim.board_for(42, f).pins == Sim.board_for(42, f).pins, "same seed gives the same board on floor %d" % f)
		check(Sim.board_for(42, f).pins != Sim.board_for(43, f).pins, "different seeds give different boards on floor %d" % f)
	check(Sim.create(42).board.pins == Sim.board_for(42, 1).pins, "a run starts on the Lobby's board")
	# The boards and formations do not depend on how you play.
	var c := Sim.create(42)
	_play(c, Autopilot.new(0.3, 1), 600)
	check(c.board.pins == Sim.board_for(42, c.board_floor).pins and a.board.pins == Sim.board_for(42, a.board_floor).pins,
		"play does not change the board")
	# A floor brings its own board; a wave on the same floor keeps it.
	var d := Sim.create(42)
	var lobby := d.board
	d.start_wave(2)
	check(d.board == lobby, "the next wave on a floor keeps its board")
	d.fever_t = 3.0
	d.start_wave(Tune.WAVES_PER_FLOOR + 1)
	check(d.board != lobby and d.board.family == 1 and d.board.pins == Sim.board_for(42, 2).pins, "the Card Room brings its own board")
	check(d.board.attacker().open, "a fever running down the elevator keeps the new attacker open")


## Every floor's layout, over many seeds: Board.FAMILIES for floors 1 to 5 and
## After Hours (floor 6), which borrows a lower floor's.
func _board_each(fn: Callable) -> void:
	for f in range(1, Tune.FLOORS + 2):
		for seed_value in 20:
			fn.call(Sim.board_for(seed_value, f), f, seed_value)


func _board() -> void:
	var golds := {}
	_board_each(func(b: Board, f: int, _seed: int) -> void:
		var n := 0
		for i in b.pins.size():
			n += 1 if b.is_gold(i) else 0
		golds[f] = maxi(golds.get(f, 0), n)
		check((n >= 5) == (Board.FAMILIES[b.family].gold_y > 0.0), "floor %d: gold pins only in the Vault's row (%d)" % [f, n])
		check(f > Tune.FLOORS or b.family == f - 1, "floor %d uses its own layout family" % f))
	check(golds[Tune.FLOORS] >= 8, "the Vault has a gold row")
	_board_each(func(b: Board, f: int, _seed: int) -> void:
		# The Dice Pit's loose field has the fewest pins, the Vault's dense one the most.
		check(b.pins.size() > 95 and b.pins.size() < 300, "floor %d: pin count in range (%d)" % [f, b.pins.size()])
		var reel := Rect2(Tune.REEL_CENTER - Tune.REEL_SIZE / 2.0, Tune.REEL_SIZE)
		var clear := true
		for p in b.pins:
			if reel.grow(4).has_point(p) or p.x < Tune.LEFT or p.x > Tune.RIGHT:
				clear = false
		check(clear, "pins stay out of the reel window and inside the walls")
		for pk in b.pockets:
			var blocked := false
			for p in b.pins:
				if absf(p.x - pk.pos.x) < Board.mouth(pk) and p.y > pk.pos.y - 30.0 and p.y < pk.pos.y + 2.0:
					blocked = true
			check(not blocked, "nothing sits in the mouth of pocket kind %d" % pk.kind)
		check(b.pockets.size() == 6 and b.attacker().open == false, "six pockets, attacker shut"))


## No two obstacles side by side leave a gap a ball can sit in but not fall
## through (a ball once wedged between a guide rail and the chucker's lip).
func _no_cradles() -> void:
	_board_each(func(b: Board, f: int, seed_value: int) -> void:
		var points := PackedVector2Array(b.pins)
		for pk in b.pockets:
			if pk.kind == Board.Pocket.TULIP:
				points.append_array(Board.wings(pk))
				pk.open = true
				points.append_array(Board.wings(pk))
				pk.open = false
		var bad := []
		for i in points.size():
			var p := points[i]
			var near := [Vector2(Tune.LEFT, p.y), Vector2(Tune.RIGHT, p.y)]
			var reach := [Tune.PIN_R, Tune.PIN_R]
			for w in b.walls + [b.lid]:
				near.append(Board.closest_on_segment(p, w[0], w[1]))
				reach.append(Tune.PIN_R + w[2])
			# Wings are never checked against each other: a tulip is open or shut.
			for j in range(i + 1, points.size() if i < b.pins.size() else 0):
				near.append(points[j])
				reach.append(Tune.PIN_R * 2.0)
			for k in near.size():
				var d: Vector2 = near[k] - p
				var gap: float = d.length() - float(reach[k])
				if gap > 0.5 and gap <= Tune.BALL_R * 2.0 and absf(d.y) <= absf(d.x):
					bad.append("%s gap %.1f" % [p, gap])
		check(bad.is_empty(), "floor %d seed %d: no ball-sized cradles %s" % [f, seed_value, bad.slice(0, 4)]))


## Balls dropped across the top of every floor's board all finish (pocketed,
## caught or drained) without the age cap, few need the stall fix (Sim._stalled)
## to come loose and fewer still wedge for good, and pockets catch a believable
## share.
func _balls_settle() -> void:
	var s: Sim
	for f in range(1, Tune.FLOORS + 2):
		for seed_value in [7, 8, 9]:
			s = Sim.create(seed_value)
			s._enter_floor(f)
			s.invaders.clear()
			s.phase = Sim.Phase.CLEARED
			s.ship_x = -1000.0
			var dropped := 0
			for i in 60:
				s._drop(Vector2(lerpf(Tune.LEFT + 20, Tune.RIGHT - 20, i / 59.0), 380.0), false)
				dropped += 1
			var frames := 0
			var oldest := 0.0
			var kicked := {}
			while not s.balls.is_empty() and frames < 60 * 20:
				for ball in s.balls:
					oldest = maxf(oldest, ball.age)
					if ball.kicks > 0:
						kicked[ball] = ball.kicks
				s.step(0.0, NAN, false)
				frames += 1
			var wedged := kicked.values().count(Tune.STALL_KICKS)
			var at := "floor %d seed %d" % [f, seed_value]
			check(s.balls.is_empty(), "%s: every ball finishes within 20 s (%d left)" % [at, s.balls.size()])
			check(oldest < 12.0, "%s: no ball needs the 14 s age cap (oldest %.1f s)" % [at, oldest])
			check(kicked.size() <= 6 and wedged <= 2, "%s: few balls stall (%d kicked, %d drained wedged)" % [at, kicked.size(), wedged])
			var share := float(s.stats.pocketed) / dropped
			check(share > 0.08 and share < 0.6, "%s: pockets take a believable share (%.2f)" % [at, share])
	# A ball that makes no progress is kicked STALL_KICKS times, then drained.
	var ball := Sim.Ball.new()
	ball.pos = Vector2(200, 600)
	ball.anchor = ball.pos
	var kicked := 0
	var drained_at := -1
	for i in 60 * 10:
		if s._stalled(ball, Tune.STEP):
			drained_at = i
			break
		if ball.vel != Vector2.ZERO:
			kicked += 1
			check(ball.vel.y < 0.0, "a stall kick hops the ball upward")
			ball.vel = Vector2.ZERO
	check(kicked == Tune.STALL_KICKS, "a stuck ball is kicked %d times (%d)" % [Tune.STALL_KICKS, kicked])
	check(drained_at > 0 and drained_at <= int((Tune.STALL_KICKS + 1) * Tune.STALL_TIME / Tune.STEP) + 1, "then drained, not left for the age cap")


func _reel_odds() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	var n := 40000
	var fever := 0
	var triple := 0
	var reach := 0
	var bad := false
	for i in n:
		var r := Reels.roll(rng)
		var sy: PackedInt32Array = r.symbols
		var is_triple := sy[0] == sy[1] and sy[1] == sy[2]
		if is_triple != r.triple or (sy[0] == sy[1]) != r.reach:
			bad = true
		if r.triple:
			triple += 1
			if sy[0] == Reels.Sym.SEVEN:
				fever += 1
		if r.reach:
			reach += 1
	check(not bad, "roll flags match the symbols shown")
	check(absf(float(fever) / n - Reels.FEVER_ODDS / 1000.0) < 0.01, "fever odds (%.3f)" % (float(fever) / n))
	check(absf(float(triple) / n - (Reels.FEVER_ODDS + Reels.PRIZE_ODDS) / 1000.0) < 0.012, "triple odds (%.3f)" % (float(triple) / n))


func _economy() -> void:
	var s := Sim.create(3)
	var start := s.tray
	s.step(0.0, NAN, true)
	check(s.tray == start - Tune.SHOT_COST and s.bolts.size() == 1, "a shot costs one ball")
	s.step(0.0, NAN, true)
	check(s.bolts.size() == 1, "the cooldown holds the second shot")
	# Fever shots are free.
	s.fever_t = 5.0
	s.cool = 0.0
	var before := s.tray
	s.step(0.0, NAN, true)
	check(s.tray == before, "fever shots are free")
	# A hit spills balls but never below zero.
	s = Sim.create(3)
	s.tray = 5
	s.shots.append(Vector2(s.ship_x, Tune.SHIP_Y - 2.0))
	s.step(0.0, NAN, false)
	check(s.tray == 0 and s.stats.hits == 1, "a hit spills at most the tray")
	s.shots.append(Vector2(s.ship_x, Tune.SHIP_Y - 2.0))
	s.step(0.0, NAN, false)
	check(s.stats.hits == 1, "no second hit while blinking")
	# A shield absorbs one hit.
	s = Sim.create(3)
	s.shield = true
	var t := s.tray
	s.shots.append(Vector2(s.ship_x, Tune.SHIP_Y - 2.0))
	s.step(0.0, NAN, false)
	check(s.tray == t and not s.shield, "the shield takes the hit")
	# Gold balls pay triple in a pocket.
	s = Sim.create(3)
	var pk: Dictionary = s.board.pockets[1]
	var ball := Sim.Ball.new()
	ball.pos = pk.pos + Vector2(0, 2)
	ball.vel = Vector2(0, 200)
	ball.gold = true
	t = s.tray
	check(s._pocketed(ball, pk.pos + Vector2(0, -6)), "a ball crossing the mouth is pocketed")
	check(s.tray == t + pk.pay * Tune.GOLD_MULT, "gold pays triple")
	_chain()


## Quick bolt kills chain: every CHAIN_STEP-th link pays a little, a slow kill or
## a new wave starts over.
func _chain() -> void:
	var s := Sim.create(3)
	var t := s.tray
	var paid := 0
	for i in Tune.CHAIN_STEP * 2:
		s._chain_kill(Vector2.ZERO)
		s._chain_t = Tune.CHAIN_WINDOW * 0.5
		for e in s.events:
			if e.kind == &"chain":
				paid += e.pay
		s.events.clear()
	check(s.chain == Tune.CHAIN_STEP * 2, "quick kills link into one chain")
	check(paid == 2 * Tune.CHAIN_PAY and s.tray == t + paid, "links %d and %d pay (paid %d)" % [Tune.CHAIN_STEP, Tune.CHAIN_STEP * 2, paid])
	s._chain_t = Tune.CHAIN_WINDOW + 0.01
	s._chain_kill(Vector2.ZERO)
	check(s.chain == 1, "a slow kill starts a new chain")
	s.chain = Tune.CHAIN_STEP * 40 - 1
	s._chain_t = 0.0
	t = s.tray
	s._chain_kill(Vector2.ZERO)
	check(s.tray == t + Tune.CHAIN_PAY, "a long chain still pays CHAIN_PAY a step")
	s.start_wave(2)
	check(s.chain == 0, "a new wave starts without a chain")
	_gold_pins()


## A ball that strikes one of the Vault's gold pins pays once, however often it
## bounces on it.
func _gold_pins() -> void:
	var s := Sim.create(3)
	s._enter_floor(Tune.FLOORS)
	s.invaders.clear()
	s.phase = Sim.Phase.CLEARED
	s.ship_x = -1000.0
	var gi := -1
	for i in s.board.pins.size():
		if s.board.is_gold(i):
			gi = i
			break
	var ball := Sim.Ball.new()
	ball.pos = s.board.pins[gi] + Vector2(0.5, -(Tune.PIN_R + Tune.BALL_R) - 2.0)
	ball.anchor = ball.pos
	ball.vel = Vector2(0, 120)
	s.balls.append(ball)
	var paid := 0
	var strikes := 0
	for k in 40:
		s.step(0.0, NAN, false)
		for e in s.events:
			if e.kind == &"gold_pin":
				paid += e.pay
				strikes += 1
	check(ball.struck and strikes == 1 and paid == Tune.GOLD_PIN_PAY, "a gold pin pays once per ball (%d strikes, %d paid)" % [strikes, paid])


func _phases() -> void:
	var s := Sim.create(11)
	s.cash_out()
	check(s.phase == Sim.Phase.PLAYING, "cannot cash out mid-wave")
	for inv in s.invaders:
		inv.alive = false
	s.boss = null
	s.step(0.0, NAN, false)
	check(s.phase == Sim.Phase.CLEARED, "an empty formation clears the wave")
	var bonus := Tune.CLEAR_BONUS
	check(s.clear_bonus == bonus, "wave 1 clear bonus")
	var guard := 0
	while s.phase != Sim.Phase.SETTLED and guard < 2000:
		s.step(0.0, NAN, false)
		guard += 1
	check(s.phase == Sim.Phase.SETTLED and s.stats.waves.size() == 1, "the wave settles once the balls are down")
	var tray := s.tray
	s.cash_out()
	check(s.is_over() and s.payout() == tray, "cashing out pays the tray")
	# Bust by invasion pays nothing.
	s = Sim.create(11)
	s.origin.y = Tune.INVADED_Y
	s.step(0.0, NAN, false)
	check(s.phase == Sim.Phase.BUST and s.bust_reason == "invaded" and s.payout() == 0, "the House reaching the line busts the run")
	check(s.stats.waves.size() == 1, "the bust wave is recorded")
	# Bust by running dry.
	s = Sim.create(11)
	s.tray = 0
	s.step(0.0, NAN, true)
	check(s.phase == Sim.Phase.BUST and s.bust_reason == "empty", "an empty tray with nothing in play busts the run")
	# Waves get harder.
	var w1 := Sim.create(11)
	var w5 := Sim.create(11)
	w5.start_wave(5)
	check(w5.origin.y > w1.origin.y and w5.march_speed() > w1.march_speed(), "later waves start lower and march faster")


func _floors() -> void:
	check([1, 4, 5, 8, 17, 20, 21, 30].map(Floors.floor_of) == [1, 1, 2, 2, 5, 5, 6, 6], "four waves a floor, five floors, then After Hours")
	check(Floors.is_guard(4) and Floors.is_guard(20) and not Floors.is_guard(3) and not Floors.is_guard(24), "each floor's fourth wave is its guard, until After Hours")
	check(Sim.clear_bonus_for(4) == 2 * (Tune.CLEAR_BONUS + 3 * Tune.CLEAR_BONUS_PER_WAVE), "a guard pays double")
	for w in range(1, Tune.MAX_WAVE + 1):
		check(Floors.plan(w, RandomNumberGenerator.new()).size() == Tune.ROWS, "wave %d has a full plan" % w)
	# A new floor starts the formation back near the top.
	var w4 := Sim.create(11)
	w4.start_wave(4)
	var w5 := Sim.create(11)
	w5.start_wave(5)
	check(w5.origin.y < w4.origin.y and w5.origin.y > Sim.create(11).origin.y, "a new floor starts higher than the last guard, lower than floor 1")
	check(w5.march_speed() > w4.march_speed(), "but marches faster")
	# The lowest start still leaves room to play.
	var deep := Sim.create(11)
	deep.start_wave(Tune.MAX_WAVE)
	check(deep.origin.y + (Tune.ROWS - 1) * Tune.CELL.y + Tune.INVADER_HALF.y < Tune.INVADED_Y - 4 * Tune.MARCH_DROP, "the deepest wave starts at least four drops above the line")
	# Breaking the House: the Vault's guard doubles the tray; the daily ends there.
	for daily in [true, false]:
		var s := Daily.create(9) if daily else Sim.create(9)
		s.start_wave(Tune.VAULT_WAVE)
		s.tray = 100
		for inv in s.invaders:
			inv.alive = false
		s.boss = null
		s.step(0.0, NAN, false)
		check(s.tray == 2 * (100 + Sim.clear_bonus_for(Tune.VAULT_WAVE)) and s.broke_house(), "breaking the House doubles the tray (%d)" % s.tray)
		var guard := 0
		while s.phase != Sim.Phase.SETTLED and guard < 2000:
			s.step(0.0, NAN, false)
			guard += 1
		check(s.can_ride() != daily, "the daily ends at the Vault; arcade rides on into After Hours")
		s.next_wave()
		check(s.wave == (Tune.VAULT_WAVE if daily else Tune.VAULT_WAVE + 1), "riding past the Vault only in arcade")
	var last := Sim.create(9)
	last.start_wave(Tune.MAX_WAVE)
	for inv in last.invaders:
		inv.alive = false
	last.boss = null
	for i in 2000:
		last.step(0.0, NAN, false)
	check(last.phase == Sim.Phase.SETTLED and not last.can_ride(), "the House closes at wave %d" % Tune.MAX_WAVE)


## A settled run at wave `n` with `tray` balls, its cashier open.
## Every shape fits the board, holds no more than the leaderboard allows, can be
## cleared by the autopilot and can reach the line; the ring turns and only its
## lower arc fires.
func _formations() -> void:
	var plan := [Sim.Kind.CARD, Sim.Kind.DIE, Sim.Kind.CHIP, Sim.Kind.CHIP, Sim.Kind.CHIP]
	for w in range(1, Tune.MAX_WAVE + 1):
		check(Floors.shape(w, RandomNumberGenerator.new()) in Formations.ALL, "wave %d has a shape" % w)
	for shape in Formations.ALL:
		var s := Sim.create(31)
		s.form(shape, plan)
		var n := s.invaders.size()
		check(n >= 25 and n <= Tune.COLS * Tune.ROWS, "%s holds %d pieces" % [shape, n])
		var fits := true
		var bottom := -INF
		for inv in s.invaders:
			var p := s.invader_pos(inv)
			fits = fits and p.x > Tune.LEFT and p.x < Tune.RIGHT
			bottom = maxf(bottom, p.y)
		check(fits and bottom <= s.origin.y + (Tune.ROWS - 1) * Tune.CELL.y + 0.5, "%s fits the board and is no taller than the grid" % shape)
		s.tray = 2000
		var guard := 0
		var bot := Autopilot.new(1.0, 5)
		while s.phase == Sim.Phase.PLAYING and guard < 60 * 240:
			var d := bot.decide(s)
			s.step(d.move, d.target, d.fire)
			guard += 1
		check(s.phase != Sim.Phase.PLAYING and s.phase != Sim.Phase.BUST, "the autopilot clears a %s (%s after %ds)" % [shape, Sim.Phase.keys()[s.phase], guard / 60])
		var t := Sim.create(31)
		t.form(shape, plan)
		t.origin.y = Tune.INVADED_Y - (Tune.ROWS - 1) * Tune.CELL.y - Tune.INVADER_HALF.y + 1.0
		t.step(0.0, NAN, false)
		check(t.phase == Sim.Phase.BUST and t.bust_reason == "invaded", "a %s reaching the line busts the run" % shape)
	var r := Sim.create(31)
	r.form(Formations.RING, plan)
	var before := r.invader_pos(r.invaders[1]) - r.origin
	for i in 60:
		r.step(0.0, NAN, false)
	check((r.invader_pos(r.invaders[1]) - r.origin).distance_to(before) > 10.0, "the ring turns")
	var front := r._front()
	var mid := r.origin.y + (Tune.ROWS - 1) * Tune.CELL.y / 2.0
	check(not front.is_empty() and front.all(func(inv: Sim.Invader) -> bool: return r.invader_pos(inv).y >= mid - 1.0), "only the ring's lower arc fires")


## Clears the wave the Sim is on, feeding every step to the tracker; returns what it met.
func _clear_with(s: Sim, t: Challenges.Tracker) -> Array[StringName]:
	t.feed(s)
	for inv in s.invaders:
		inv.alive = false
	s.boss = null
	var got: Array[StringName] = []
	for i in 5:
		s.step(0.0, NAN, false)
		got.append_array(t.feed(s))
	return got


## The challenge tracker meets each goal from what a run does, once a run, and the
## profile's daily history lines up the last 14 days.
func _challenges() -> void:
	for id in Challenges.ORDER:
		check(Challenges.ALL.has(id) and Challenges.comps_of(id) > 0, "%s has a name and pays comps" % id)
	check(Challenges.ORDER.size() == Challenges.ALL.size(), "every challenge is in the order")
	var s := Sim.create(9)
	var t := Challenges.Tracker.new()
	t.feed(s)
	s.events = [{kind = &"prize", prize = "fever"}]
	check(t.feed(s).is_empty(), "one fever is not a streak")
	check(t.feed(s) == [&"hot_streak"] and t.feed(s).is_empty(), "two fevers in one wave are, once")
	s = Sim.create(9)
	s.start_wave(8)
	t = Challenges.Tracker.new()
	var got := _clear_with(s, t)
	check(&"card_shark" in got and &"untouchable" in got, "clearing the Card Room's guard unhit meets both (%s)" % str(got))
	s = Sim.create(9)
	s.start_wave(8)
	t = Challenges.Tracker.new()
	t.feed(s)
	s.stats.hits += 1
	got = _clear_with(s, t)
	check(&"card_shark" in got and &"untouchable" not in got, "a hit on the guard wave spoils untouchable")
	s = Sim.create(9)
	s.form(Formations.RING, Floors.PLANS[3][0])
	t = Challenges.Tracker.new()
	t.feed(s)
	s.stats.shots += 30
	s.stats.kills += 25
	got = _clear_with(s, t)
	check(&"round_round" in got and &"sharpshooter" in got, "breaking a ring at 83%% meets both (%s)" % str(got))
	s = Sim.create(9)
	s.start_wave(Tune.VAULT_WAVE)
	t = Challenges.Tracker.new()
	check(&"broke_house" in _clear_with(s, t), "breaking the Vault's guard")
	s = Sim.create(9)
	s.start_wave(Tune.VAULT_WAVE + 1)
	t = Challenges.Tracker.new()
	check(&"night_shift" in _clear_with(s, t), "a wave After Hours")
	s = Sim.create(9)
	s.tray = 600
	s.phase = Sim.Phase.SETTLED
	s.cash_out()
	t = Challenges.Tracker.new()
	got = t.finish(s)
	check(&"lobby_roller" in got and &"window_shopper" not in got, "500 from the Lobby, not yet 1,000")
	s = Sim.create(9)
	s.start_wave(6)
	s.tray = 1200
	s.phase = Sim.Phase.SETTLED
	s.cash_out()
	check(Challenges.Tracker.new().finish(s) == [&"window_shopper"], "1,000 without buying")
	s.stats.bought = 1
	check(Challenges.Tracker.new().finish(s).is_empty(), "a buy spoils window shopping")
	s = Sim.create(9)
	for id in Fixtures.ORDER.slice(0, Fixtures.SLOTS):
		s.fixtures[id] = 1
	check(Challenges.Tracker.new().shopped(s) == [&"full_house"], "six fixtures at once")
	var profile: Node = preload("res://scripts/autoload/profile.gd").new()
	profile.daily = {20: {payout = 300, waves = 9, outcome = "cashed", floor = 3}, 21: {payout = 0, waves = 2, outcome = "invaded"}}
	var h: Array[Dictionary] = profile.daily_history(21)
	check(h.size() == 14 and h[0].number == 8 and h[13].number == 21, "14 days, oldest first")
	check(h[12].played and h[12].floor == 3 and h[12].payout == 300 and not h[11].played, "a played day keeps its floor")
	check(h[13].floor == 0 and h[13].outcome == "invaded", "older records have no floor")
	check(profile.daily_history(3).size() == 3, "no days before daily #1")
	profile.free()


## The players' club: tiers by comp points, what each tier unlocks, comps per run,
## and the launchers and club fixtures doing what they say.
func _club() -> void:
	check([0, 99, 100, 299, 300, 700, 5000].map(Club.tier_of) == [0, 0, 1, 1, 2, 3, 4], "tiers by comp points")
	check(Club.next_tier(150) == 2 and Club.next_tier(9999) == -1, "the next tier, none past Black")
	check(Club.unlocked(&"classic", 0) and not Club.unlocked(&"twin", 99) and Club.unlocked(&"twin", 100) and not Club.unlocked(&"lancer", 300), "launchers unlock by tier")
	check(Club.pool(0) == Fixtures.ORDER and Club.pool(300).size() == Fixtures.ORDER.size() + 2 and &"croupier_tip" in Club.pool(300), "club fixtures join the arcade pool by tier")
	check(Daily.create(4).launcher == &"classic" and Daily.create(4).pool == Fixtures.ORDER, "the daily plays Classic and the base pool")
	var r := Sim.create(9)
	r.start_wave(Tune.VAULT_WAVE)
	r.tray = 500
	r.phase = Sim.Phase.SETTLED
	r.cash_out()
	check(Club.run_comps(r) == 4 * Club.COMPS_PER_FLOOR + 500 / Club.COMPS_PER_BALLS + Club.COMPS_BROKE, "comps for floors, payout and the broken Vault (%d)" % Club.run_comps(r))
	# Twin: two bolts a shot for two balls, a narrower cup.
	var t := Sim.create(9)
	t.launcher = &"twin"
	var tray := t.tray
	t.step(0.0, NAN, true)
	check(t.bolts.size() == 2 and t.tray == tray - 2 and t.tray_half() < Tune.TRAY_HALF, "twin fires a pair for two balls")
	# Lancer: every third bolt pierces, a narrow cup.
	var l := Sim.create(9)
	l.launcher = &"lancer"
	var pierced := 0
	for i in Club.LANCER_EVERY:
		l.bolts.clear()
		l.cool = 0.0
		l.step(0.0, NAN, true)
		pierced += 1 if l.bolts.size() == 1 and l.bolts[0].pierce else 0
	l.cool = 0.0
	l.step(0.0, NAN, true)
	check(pierced == 1 and l.tray_half() < Tune.TRAY_HALF, "lancer: every fourth bolt pierces, a narrow cup")
	# Magnet: the wide cup, a slower reload.
	var m := Sim.create(9)
	m.launcher = &"magnet"
	m.step(0.0, NAN, true)
	check(m.tray_half() >= Tune.TRAY_HALF_MAGNET and m.cool > Tune.BOLT_COOLDOWN, "magnet: wide cup, slower reload")
	# Club fixtures.
	var g := Sim.create(9)
	g.fixtures[&"golden_touch"] = 1
	check(g.gold_mult() == Tune.GOLD_MULT + 1, "golden touch pays gold x4")
	var c := Sim.create(9)
	c.fixtures[&"croupier_tip"] = 1
	c.holds = 1
	var before := c.tray
	c.step(0.0, NAN, false)
	check(c.stats.spins == 1 and c.tray >= before + Fixtures.CROUPIER_TIP, "the croupier tips on a spin")
	var b := Sim.create(9)
	b.fixtures[&"saucer_bait"] = 1
	var gaps := 0.0
	for i in 50:
		gaps += b._saucer_gap(b._rng)
	check(gaps / 50.0 < (Tune.SAUCER_GAP.x + Tune.SAUCER_GAP.y) / 2.0 * 0.6, "saucer bait halves the gap")
	# Twin busts empty at 1 ball when nothing is in play.
	var tw := Sim.create(9)
	tw.launcher = &"twin"
	tw.tray = 1
	tw.balls.clear()
	tw.bolts.clear()
	tw.holds = 0
	tw.spin = {}
	tw.fever_t = 0.0
	tw.shots.clear()
	tw._check_phase()
	check(tw.phase == Sim.Phase.BUST and tw.bust_reason == "empty", "twin busts empty at 1 ball with nothing in play")
	# After Hours cash-out still awards COMPS_BROKE.
	var ah := Sim.create(9)
	ah.start_wave(Tune.VAULT_WAVE + 1)
	ah.tray = 500
	ah.phase = Sim.Phase.SETTLED
	ah.cash_out()
	check(Club.run_comps(ah) == 5 * Club.COMPS_PER_FLOOR + 500 / Club.COMPS_PER_BALLS + Club.COMPS_BROKE, "After Hours cash-out still awards COMPS_BROKE")
	# Wide cup stacks on top of Magnet cup.
	var mw := Sim.create(9)
	mw.launcher = &"magnet"
	mw.fixtures[&"wide_cup"] = 1
	check(mw.tray_half() == Tune.TRAY_HALF_MAGNET + Fixtures.WIDE_CUP, "wide cup adds width on Magnet launcher")
	# Lancer exposes pierce_primed() before its fourth volley.
	var lp := Sim.create(9)
	lp.launcher = &"lancer"
	lp._volleys = 0
	var not_primed := not lp.pierce_primed()
	lp._volleys = Club.LANCER_EVERY - 1
	check(not_primed and lp.pierce_primed(), "lancer exposes pierce_primed() before every fourth volley")
	# Hot rail banks a spin on gold balls in non-START pockets, without double-banking START.
	var hr := Sim.create(9)
	hr.fixtures[&"hot_rail"] = 1
	var side_pk: Dictionary = hr.board.pockets[1]
	var gball := Sim.Ball.new()
	gball.gold = true
	gball.pos = Vector2(side_pk.pos.x, side_pk.pos.y + 1.0)
	gball.vel = Vector2(0, 120.0)
	check(hr._pocketed(gball, Vector2(side_pk.pos.x, side_pk.pos.y - 2.0)) and hr.holds == 1, "hot rail banks a spin on gold ball in non-START pocket")
	var start_pk: Dictionary = hr.board.pockets[0]
	var gball2 := Sim.Ball.new()
	gball2.gold = true
	gball2.pos = Vector2(start_pk.pos.x, start_pk.pos.y + 1.0)
	gball2.vel = Vector2(0, 120.0)
	hr.holds = 0
	check(hr._pocketed(gball2, Vector2(start_pk.pos.x, start_pk.pos.y - 2.0)) and hr.holds == 1, "hot rail does not double-bank START pocket")


## A Sim whose House is one live piece of `kind`, in the grid's bottom row middle.
func _lone(kind: int) -> Sim:
	var s := Sim.create(17)
	s.form(Formations.GRID, [kind, kind, kind, kind, kind])
	for inv in s.invaders:
		inv.alive = false
	s.boss = null
	var inv: Sim.Invader = s.invaders[s.invaders.size() - 5]
	inv.alive = true
	s.shots.clear()
	return s


## Fires one bolt straight up at the lone piece from below and steps until it lands.
func _bolt_at(s: Sim, inv: Sim.Invader) -> Sim.Bolt:
	var b := Sim.Bolt.new()
	var p := s.invader_pos(inv)
	b.pos = p + Vector2(0, 60)
	b.vel = Vector2(0, -Tune.BOLT_SPEED)
	s.bolts.append(b)
	s.march_dir = 0.0
	for i in 10:
		s.step(0.0, NAN, false)
	return b


## The descent's new pieces do what docs/descent.md says.
func _pieces() -> void:
	check(Sim.KIND_NAMES.size() == Sim.Kind.size() and Sim.KIND_HP.size() == Sim.Kind.size() and Sim.KIND_BALLS.size() == Sim.Kind.size() \
		and Sim.KIND_FIRE.size() == Sim.Kind.size() and Sim.BASE_KIND.size() == Sim.Kind.size(), "every kind has a name, hp, balls, fire weight and base look")
	# Chip stack: a layer and a ball per hit, broken on the third.
	var s := _lone(Sim.Kind.STACK)
	var inv: Sim.Invader = s.invaders[s.invaders.size() - 5]
	var balls := s.balls.size()
	_bolt_at(s, inv)
	check(inv.alive and inv.hp == 2 and s.balls.size() == balls + 1, "a chip stack sheds a layer and a ball")
	_bolt_at(s, inv)
	_bolt_at(s, inv)
	check(not inv.alive, "and breaks on its last layer")
	# Roulette disc: hit through the gap, glance off the rim.
	s = _lone(Sim.Kind.DISC)
	inv = s.invaders[s.invaders.size() - 5]
	inv.spin = PI / 2.0
	s.fixtures.clear()
	var hit_through := false
	var b := Sim.Bolt.new()
	check(s.disc_open(inv, Vector2(0, -1)), "a disc's gap facing down lets a bolt from below in")
	inv.spin = -PI / 2.0
	check(not s.disc_open(inv, Vector2(0, -1)), "facing up it does not")
	b = _bolt_at(s, inv)
	check(inv.alive and absf(b.vel.x) > 100.0, "a bolt off the rim glances sideways (vx %.0f)" % b.vel.x)
	# Loaded die: rerolls its pips.
	s = _lone(Sim.Kind.LOADED)
	inv = s.invaders[s.invaders.size() - 5]
	var seen := {}
	for i in roundi(Tune.LOADED_REROLL * 1.3 * 60.0 * 6.0):
		s.step(0.0, NAN, false)
		for e in s.events:
			if e.kind == &"reroll_die":
				seen[e.hp] = true
		s.origin.y = Tune.FORMATION_TOP
	check(seen.size() >= 3 and seen.keys().all(func(h: int) -> bool: return h >= 1 and h <= 6), "a loaded die rerolls its pips 1 to 6 (%s)" % str(seen.keys()))
	s = _lone(Sim.Kind.LOADED)
	inv = s.invaders[s.invaders.size() - 5]
	inv.clock = 99.0
	_bolt_at(s, inv)
	_bolt_at(s, inv)
	check(inv.dmg == 2, "hits on a loaded die stick")
	var broke := false
	for i in 200:
		inv.clock = 0.0
		s.step(0.0, NAN, false)
		s.origin.y = Tune.FORMATION_TOP
		if not inv.alive:
			broke = true
			break
	check(broke, "a loaded die that rolls no more pips than its hits breaks")
	# Bandit: pulls, and three of a kind fires a volley.
	s = _lone(Sim.Kind.BANDIT)
	inv = s.invaders[s.invaders.size() - 5]
	var pulls := 0
	var wins := 0
	for i in 400:
		inv.clock = 0.0
		s.shots.clear()
		s.step(0.0, NAN, false)
		s.origin.y = Tune.FORMATION_TOP
		for e in s.events:
			if e.kind == &"bandit":
				pulls += 1
				if e.won:
					wins += 1
					check(s.shots.size() >= 3, "a bandit's jackpot is a three-shot volley") if wins == 1 else null
	check(pulls == 400 and wins > 5 and wins < 60, "about one pull in 16 hits (%d of %d)" % [wins, pulls])
	# Dealt card: dives through the launcher's row, can hit it, and comes back.
	s = _lone(Sim.Kind.DEALT)
	inv = s.invaders[s.invaders.size() - 5]
	var lowest := 0.0
	var hits := 0
	var dived := false
	s.tray = 1000
	for i in roundi((Tune.DIVE_GAP * 1.3 + Tune.DIVE_TIME) * 60.0):
		s.ship_x = s.invader_pos(inv).x
		s.shots.clear()
		s.step(0.0, s.ship_x, false)
		s.origin.y = Tune.FORMATION_TOP
		lowest = maxf(lowest, s.invader_pos(inv).y)
		hits = s.stats.hits
		dived = dived or inv.dive >= 0.0
		if dived and inv.dive < 0.0:
			break
	check(lowest > Tune.SHIP_Y - 20.0, "a dealt card dives to the launcher (lowest %.0f)" % lowest)
	check(hits >= 1, "and hits it on the way")
	check(inv.dive < 0.0 and s.phase == Sim.Phase.PLAYING, "then returns to its place without counting as an invasion (dive %.2f, %s)" % [inv.dive, Sim.Phase.keys()[s.phase]])


## A boss wave: the floor's guard is its boss over an escort; the boss's weak point
## works as docs/descent.md says, it sinks once its escort is gone, breaking it
## clears the wave with a shower, and the mid-skill autopilot beats each one.
func _bosses() -> void:
	for f in Tune.FLOORS:
		var w := (f + 1) * Tune.WAVES_PER_FLOOR
		check(Bosses.for_wave(w) == f and Bosses.for_wave(w - 1) == -1, "floor %d's guard wave is %s" % [f + 1, Bosses.name_of(f)])
		var s := Sim.create(23)
		s.start_wave(w)
		check(s.boss_alive() and s.shape == Formations.ESCORT and s.invaders.size() == 16, "%s comes with an escort" % Bosses.name_of(f))
	check(Bosses.for_wave(Tune.VAULT_WAVE + 4) == -1, "no bosses After Hours")
	# Breaking a boss breaks its escort and showers balls; the wave clears.
	var s := Sim.create(23)
	s.start_wave(4)
	s.boss.hp = 1
	var b := Sim.Bolt.new()
	b.pos = s.boss_pos() + Vector2(0, 40)
	b.vel = Vector2(0, -Tune.BOLT_SPEED)
	s.bolts.append(b)
	var balls := s.balls.size()
	for i in 6:
		s.step(0.0, NAN, false)
	check(not s.boss_alive() and s.alive_count() == 0 and s.balls.size() >= balls + Bosses.SHOWER[0], "breaking the Doorman breaks its escort and showers balls")
	check(s.phase != Sim.Phase.PLAYING, "and clears the wave")
	# With the escort gone the boss sinks, and can still invade.
	s = Sim.create(23)
	s.start_wave(8)
	for inv in s.invaders:
		inv.alive = false
	s.boss.cycle_t = 99.0
	var y := s.boss_pos().y
	s.step(0.0, NAN, false)
	check(s.phase == Sim.Phase.PLAYING and s.boss_pos().y > y, "a boss without its escort sinks")
	s.origin.y = Tune.INVADED_Y
	s.step(0.0, NAN, false)
	check(s.phase == Sim.Phase.BUST and s.bust_reason == "invaded", "and invades if it reaches the line")
	# Weak points.
	s = Sim.create(23)
	s.start_wave(12)
	s.boss.faces = PackedInt32Array([6, 2, 0])
	s.boss.cycle_t = 99.0
	var parts := s.boss_parts()
	for i in 2:
		b = Sim.Bolt.new()
		b.pos = parts[i] + Vector2(0, 30)
		b.vel = Vector2(0, -Tune.BOLT_SPEED)
		s.bolts.append(b)
	s.step(0.0, NAN, false)
	check(s.boss.hp == Bosses.HP[Bosses.Id.PIT_BOSS] - 1, "the Pit Boss is hurt only through a die showing three or less")
	s = Sim.create(23)
	s.start_wave(20)
	s.boss.lit = false
	s.boss.cycle_t = 99.0
	b = Sim.Bolt.new()
	b.pos = s.boss_pos() + Vector2(0, 45)
	b.vel = Vector2(0, -Tune.BOLT_SPEED)
	s.bolts.append(b)
	s.step(0.0, NAN, false)
	var armored := s.boss.hp == Bosses.HP[Bosses.Id.HOUSE]
	s.boss.lit = true
	b = Sim.Bolt.new()
	b.pos = s.boss_pos() + Vector2(0, 45)
	b.vel = Vector2(0, -Tune.BOLT_SPEED)
	s.bolts.append(b)
	s.step(0.0, NAN, false)
	check(armored and s.boss.hp == Bosses.HP[Bosses.Id.HOUSE] - 1, "the House is hurt only while its reels are lit")
	s = Sim.create(23)
	s.start_wave(16)
	s.boss.spin = -PI / 2.0
	b = Sim.Bolt.new()
	b.pos = s.boss_pos() + Vector2(0, 50)
	b.vel = Vector2(0, -Tune.BOLT_SPEED)
	s.bolts.append(b)
	s.step(0.0, NAN, false)
	check(s.boss.hp == Bosses.HP[Bosses.Id.WHEEL] and absf(b.vel.x) > 100.0, "the Wheel glances a bolt that misses its zero")
	s = Sim.create(23)
	s.start_wave(8)
	s.invaders[0].alive = false
	s.boss.cycle_t = 0.0
	s.step(0.0, NAN, false)
	check(s.invaders[0].alive and s.invaders[0].kind == Sim.Kind.DEALT, "the Dealer deals a card into an empty place")
	# The mid-skill autopilot beats each boss most of the time, and the House
	# about half the time (Nate's ruling, Waybill "Make the House beatable by the
	# mid autopilot"): 33 of these 60 seeds and 52% of 180 when it was tuned. The
	# band is about two and a half standard deviations of 60 coin flips each way.
	for f in Tune.FLOORS:
		var won := 0
		var runs := 60 if f == Bosses.Id.HOUSE else 3
		for seed_value in runs:
			var m := Sim.create(400 + seed_value)
			m.start_wave((f + 1) * Tune.WAVES_PER_FLOOR)
			m.tray = 500
			var bot := Autopilot.new(0.7, 9 + seed_value)
			var guard := 0
			while m.phase == Sim.Phase.PLAYING and guard < 60 * 180:
				var d := bot.decide(m)
				m.step(d.move, d.target, d.fire)
				guard += 1
			won += 1 if m.phase != Sim.Phase.BUST and not m.boss_alive() else 0
		if f == Bosses.Id.HOUSE:
			check(won >= 21 and won <= 39, "the mid autopilot beats the House about half the time (%d of %d)" % [won, runs])
		else:
			check(won >= 2, "the mid autopilot beats %s (%d of %d)" % [Bosses.name_of(f), won, runs])


func _settled(seed_value: int, n: int, tray: int) -> Sim:
	var s := Sim.create(seed_value)
	s.start_wave(n)
	for inv in s.invaders:
		inv.alive = false
	s.boss = null
	var guard := 0
	while s.phase != Sim.Phase.SETTLED and guard < 2000:
		s.step(0.0, NAN, false)
		guard += 1
	s.tray = tray
	return s


func _cashier() -> void:
	check(Fixtures.ORDER.size() + Club.FIXTURE_TIERS.size() == Fixtures.ALL.size() and (Fixtures.ORDER + Club.FIXTURE_TIERS.keys()).all(func(id: StringName) -> bool: return Fixtures.ALL.has(id)), "every fixture is in the base pool or the club's, once")
	var a := _settled(5, 2, 500)
	var b := _settled(5, 2, 500)
	check(a.offers.size() == Fixtures.OFFERS and a.offers == b.offers, "the same run and wave offer the same fixtures (%s)" % str(a.offers))
	check(_settled(5, 3, 500).offers != a.offers or _settled(6, 2, 500).offers != a.offers, "offers change with the wave or the seed")
	var seen := {}
	for o in a.offers:
		seen[o] = true
	check(seen.size() == Fixtures.OFFERS, "offers do not repeat in one visit")
	# Buying costs the price, raises prices, and takes the offer off the counter.
	var id := a.offers[0]
	var cost := a.price(id)
	check(a.buy(0) and a.tray == 500 - cost and a.level(id) == 1 and a.offers[0] == &"", "a buy costs its price")
	check(not a.buy(0), "a bought offer is gone")
	check(a.price(a.offers[1]) == roundi(Fixtures.ALL[a.offers[1]].price * Fixtures.PRICE_GROWTH), "each buy raises prices")
	# Rerolls double and draw new offers.
	var before := a.offers.duplicate()
	var t := a.tray
	check(a.reroll() and a.tray == t - Fixtures.REROLL_PRICE and a.reroll_price() == Fixtures.REROLL_PRICE * 2, "a reroll costs 10, then 20")
	check(a.offers != before, "a reroll draws new offers")
	# Selling returns half what was paid.
	t = a.tray
	check(a.sell(id) and a.tray == t + cost / 2 and a.level(id) == 0, "a sale returns half")
	# No buying mid-wave, nothing unaffordable, six slots.
	var c := Sim.create(5)
	c.offers = [&"comps"]
	check(not c.can_buy(0), "the cashier only opens between waves")
	var d := _settled(5, 2, 3)
	check(not d.can_buy(0) and not d.can_buy(1) and not d.reroll(), "nothing the tray cannot pay for")
	var e := _settled(5, 2, 9999)
	for i in Fixtures.SLOTS:
		e.fixtures[Fixtures.ORDER[i]] = 1
	e.offers = [Fixtures.ORDER[Fixtures.SLOTS], Fixtures.ORDER[0]]
	check(not e.can_buy(0), "six slots at most")
	check(e.can_buy(1) == (Fixtures.ALL[Fixtures.ORDER[0]].stacks > 1), "an owned fixture still stacks")
	# The daily's last wave and a closed House open no cashier and ignore shop inputs.
	var f := _settled(5, Tune.MAX_WAVE, 500)
	f.offers = [Fixtures.ORDER[0]]
	f.fixtures[Fixtures.ORDER[1]] = 1
	f.paid[Fixtures.ORDER[1]] = 40
	check(not f.can_ride() and not f.buy(0) and not f.reroll() and not f.sell(Fixtures.ORDER[1]) and f.tray == 500, "no cashier actions on Arcade wave 30")
	var dv := Daily.create(5)
	dv.start_wave(Tune.VAULT_WAVE)
	for inv in dv.invaders:
		inv.alive = false
	dv.boss = null
	var dv_guard := 0
	while dv.phase != Sim.Phase.SETTLED and dv_guard < 2000:
		dv.step(0.0, NAN, false)
		dv_guard += 1
	dv.tray = 500
	dv.offers = [Fixtures.ORDER[0]]
	dv.fixtures[Fixtures.ORDER[1]] = 1
	dv.paid[Fixtures.ORDER[1]] = 40
	check(not dv.can_ride() and not dv.buy(0) and not dv.reroll() and not dv.sell(Fixtures.ORDER[1]) and dv.tray == 500, "no cashier actions on Daily wave 20")
	# Buying and rerolling always leave at least one shot in the tray.
	var zb := _settled(5, 2, 10)
	zb.offers = [&"bent_nail"]
	zb.tray = zb.price(&"bent_nail")
	check(not zb.can_buy(0) and not zb.buy(0), "cannot buy down to zero balls")
	zb.tray = zb.reroll_price()
	check(not zb.can_reroll() and not zb.reroll(), "cannot reroll down to zero balls")
	# Effects.
	var g := Sim.create(5)
	g.fixtures = {&"twin_barrel": 1, &"quick_reload": 1}
	for i in 30:
		g.step(0.0, NAN, true)
	check(g.bolts.size() <= Tune.MAX_BOLTS + 1 and g.cool <= Tune.BOLT_COOLDOWN * Fixtures.QUICK_RELOAD, "twin barrel and quick reload")
	var h := Sim.create(5)
	h.fixtures = {&"insurance": 1, &"padded_rail": 1}
	h.tray = 100
	h.shots.append(Vector2(h.ship_x, Tune.SHIP_Y - 2.0))
	h.step(0.0, NAN, false)
	check(h.tray == 100 and h.stats.hits == 1, "insurance takes the first hit of the wave")
	h.invuln = 0.0
	h.shots.append(Vector2(h.ship_x, Tune.SHIP_Y - 2.0))
	h.step(0.0, NAN, false)
	check(h.tray == 100 - roundi(Tune.HIT_SPILL * Fixtures.PADDED_SHARE), "the padded rail halves the spill")
	var big := Sim.create(5)
	big.tray = 2000
	big.shots.append(Vector2(big.ship_x, Tune.SHIP_Y - 2.0))
	big.step(0.0, NAN, false)
	check(big.tray == 2000 - roundi(2000 * Tune.HIT_SPILL_SHARE), "a hit on a big tray spills a share of it")
	var k := Sim.create(5)
	k.fixtures = {&"comps": 1, &"interest": 1}
	k.tray = 200
	for inv in k.invaders:
		inv.alive = false
	k.boss = null
	k.step(0.0, NAN, false)
	var bonus := roundi(Tune.CLEAR_BONUS * Fixtures.COMPS_MULT)
	var interest := mini(roundi((200 + bonus) * Fixtures.INTEREST_RATE), Fixtures.INTEREST_CAP)
	check(k.tray == 200 + bonus + interest, "comps and interest on a clear (%d)" % k.tray)
	var m := Sim.create(5)
	m.fixtures = {&"bent_nail": 2, &"deep_cup": 1, &"wide_cup": 1, &"deep_holds": 1, &"long_fever": 1}
	check(m._pocket_pay(m.board.pockets[0]) == Tune.POCKET_START_PAY + 2 * Fixtures.BENT_NAIL, "two bent nails pay 2 x BENT_NAIL in the chucker")
	check(m.tray_half() == Tune.TRAY_HALF + Fixtures.WIDE_CUP and m.max_holds() == Tune.MAX_HOLDS + 2 and m.fever_len() == Tune.FEVER_TIME + 4.0, "wide cup, deep holds, long fever")
	var rng := RandomNumberGenerator.new()
	rng.seed = 3
	var fevers := 0
	for i in 20000:
		var r := Reels.roll(rng, 140)
		if r.triple and r.symbols[0] == Reels.Sym.SEVEN:
			fevers += 1
	check(absf(fevers / 20000.0 - 0.14) < 0.01, "loaded reels raise the fever odds (%.3f)" % (fevers / 20000.0))


func _profile() -> void:
	var script := preload("res://scripts/autoload/profile.gd")
	var tmp := "/tmp/pachinko-profile-test-%d.cfg" % OS.get_process_id()
	if FileAccess.file_exists(tmp):
		DirAccess.remove_absolute(tmp)
	var p: Node = script.new()
	p.path = tmp
	p.sound = false
	p.music = false
	p.seen_rules = true
	check(p.record_arcade(180, 4, true), "first arcade payout sets a new best")
	check(not p.record_arcade(0, 6, false), "lower arcade bust does not set a new best")
	check(p.arcade.runs == 2 and p.arcade.cashed == 1 and p.arcade.best == 180 and p.arcade.best_wave == 6, "arcade stats track runs, cash-outs and peaks")
	check(p.record_daily(10, {payout = 120, waves = 3, outcome = "cashed", floor = 1}), "first daily attempt counts")
	check(not p.record_daily(10, {payout = 999, waves = 20, outcome = "cashed", floor = 5}), "second daily attempt is ignored")
	check(p.record_daily(11, {payout = 0, waves = 1, outcome = "invaded", floor = 1}), "bust daily records")
	check(p.record_daily(12, {payout = 250, waves = 5, outcome = "cashed", floor = 2}), "later cash-out daily records")
	check(p.daily_streak(12) == 1 and p.daily_streak(13) == 1, "daily streak counts consecutive cash-outs and falls back to yesterday")
	check(p.record_daily(13, {payout = 300, waves = 6, outcome = "cashed", floor = 2}), "streak extends across days")
	check(p.daily_streak(13) == 2 and p.daily_totals() == {played = 4, cashed = 3, best = 300}, "daily totals and streak match")
	var ch_ids: Array[StringName] = [&"card_shark", &"card_shark", &"not_real"]
	check(p.record_challenges(ch_ids, 13) == [&"card_shark"], "challenges deduplicate and ignore unknown ids")
	check(p.comps == Challenges.comps_of(&"card_shark"), "challenge awards comps once")
	p.add_comps(75)
	check(p.arcade_launcher() == &"classic", "locked launcher falls back to classic")
	p.launcher = &"lancer"
	check(p.arcade_launcher() == &"classic", "unearned lancer falls back to classic")
	p.next_launcher()
	check(p.arcade_launcher() == &"twin", "next_launcher cycles unlocked launchers")
	p.save()
	p.free()
	var reloaded: Node = script.new()
	reloaded.path = tmp
	reloaded.load_file()
	check(not reloaded.sound and not reloaded.music and reloaded.seen_rules, "settings survive save/load round-trip")
	check(reloaded.arcade.runs == 2 and reloaded.arcade.best == 180 and reloaded.arcade.best_wave == 6, "arcade record survives round-trip")
	check(reloaded.daily.has(10) and int(reloaded.daily[10].payout) == 120 and reloaded.daily[10].outcome == "cashed", "daily int keys survive round-trip")
	check(reloaded.challenges.has(&"card_shark") and int(reloaded.challenges[&"card_shark"]) == 13, "challenge StringName keys survive round-trip")
	check(reloaded.comps == Challenges.comps_of(&"card_shark") + 75 and reloaded.arcade_launcher() == &"twin", "comps and launcher survive round-trip")
	reloaded.free()
	if FileAccess.file_exists(tmp):
		DirAccess.remove_absolute(tmp)


func _daily() -> void:
	check(Daily.number_for(Daily.EPOCH) == 1, "launch day is run #1")
	check(Daily.number_for("2026-11-07") == 2, "the next day is #2")
	check(Daily.create(5).board.pins == Daily.create(5).board.pins, "a daily run is the same for everyone")
	check(Daily.seed_for(5) != Daily.seed_for(6), "neighbouring days differ")


## Must match web/src/run_row.ts.
const ROW_KEYS := ["mode", "daily", "outcome", "waves", "payout", "peak", "shots", "kills", "hits", "spins", "fevers", "pocketed", "caught", "official", "rules", "bought"]


func _telemetry() -> void:
	var s := Sim.create(21)
	_play(s, Autopilot.new(0.6, 2), 60 * 60 * 5)
	if not s.is_over():
		s.phase = Sim.Phase.BUST
		s.bust_reason = "invaded"
	var tel := preload("res://scripts/autoload/telemetry.gd")
	check(tel.row("daily", s, true, 4).daily == 4 and tel.row("arcade", s, true, 4).daily == 0, "only a daily row names its daily")
	var row: Dictionary = tel.row("arcade", s, true)
	var keys := row.keys().map(func(k: Variant) -> String: return str(k))
	keys.sort()
	var want := ROW_KEYS.duplicate()
	want.sort()
	check(keys == want, "telemetry row has exactly the expected keys")
	check(row.outcome in ["cashed", "invaded", "empty"], "outcome is one of three")
	check(row.payout == 0 or row.outcome == "cashed", "only a cash-out pays")
	check(row.kills <= row.shots * 3 + 20, "kills are bounded by shots")
	check(row.rules == Tune.RULES, "the row names its rules version")
	var worker := FileAccess.get_file_as_string("res://web/src/run_row.ts")
	check(worker.contains("export const RULES = %d;" % Tune.RULES), "web/src/run_row.ts accepts Tune.RULES")
	check(row.waves > 0 or row.bought == 0, "nothing is bought before a clear")
	for k in ROW_KEYS:
		if k not in ["mode", "outcome", "official"]:
			check(row[k] is int and row[k] >= 0, "%s is a non-negative integer" % k)
	# Selling above peak and cashing out before the next step keeps payout <= peak and >= 1.
	var sp := _settled(5, 2, 100)
	sp.fixtures[&"comps"] = 1
	sp.paid[&"comps"] = 100
	sp.stats.peak = sp.tray
	check(sp.sell(&"comps"), "sell succeeds before cash-out")
	sp.cash_out()
	var sp_row: Dictionary = tel.row("arcade", sp, true)
	check(sp_row.payout >= 1 and sp_row.payout <= sp_row.peak, "sell then cash-out keeps 1 <= payout <= peak (%d / %d)" % [sp_row.payout, sp_row.peak])
	_board_rows()


## The leaderboard lines under the result (Telemetry.board_rows): ties share a place, this
## run is marked once, and a run below the top gets its own line.
func _board_rows() -> void:
	var tel := preload("res://scripts/autoload/telemetry.gd")
	var top := [{payout = 300.0, waves = 6.0}, {payout = 120.0, waves = 4.0}, {payout = 120.0, waves = 3.0}, {payout = 50.0, waves = 2.0}]
	var rows := tel.board_rows({top = top, total = 4, rank = 2.0}, 120, 3)
	check(rows.map(func(r: Dictionary) -> int: return r.place) == [1, 2, 2, 4], "ties share a place (%s)" % str(rows))
	check(rows.filter(func(r: Dictionary) -> bool: return r.you).size() == 1 and rows[1].you, "the run is marked once, at its rank")
	rows = tel.board_rows({top = top, total = 40, rank = 37.0}, 12, 1)
	check(rows.size() == 5 and rows[4].you and rows[4].gap and rows[4].place == 37 and rows[4].payout == 12, "a run below the top gets its own line")
	rows = tel.board_rows({top = top, total = 4, rank = null}, 0, 2)
	check(rows.size() == 4 and rows.all(func(r: Dictionary) -> bool: return not r.you), "a bust or practice run is not marked")
	check(tel.board_rows({top = [], total = 0, rank = null}, 0, 0).is_empty(), "an empty board has no lines")


## Must match web/src/promo.ts.
const PROMO_KEYS := ["to", "where"]


## "More from Twinspear" (MoreGames): the bundled list parses, this game is never listed,
## the best fit comes first, every link is tagged, and the click row carries nothing else.
func _more_games() -> void:
	var games := MoreGames.bundled()
	check(games.size() >= 3, "the bundled games list parses (%d games)" % games.size())
	var ranked := MoreGames.ranked(games)
	check(ranked.all(func(g: Dictionary) -> bool: return g.id != MoreGames.SELF), "Pachinko never lists itself")
	check(ranked.size() == games.size() - 1, "every other game is listed")
	check(ranked[0].id == "det33", "an arcade shooter's players see DET-33 first (got %s)" % ranked[0].id)
	var steam: Dictionary = ranked[0]
	var url := MoreGames.link(steam, "end")
	check(url.begins_with(steam.url) and "utm_source=pachinko" in url and "utm_medium=app" in url and "utm_campaign=end" in url, "Steam links carry UTM tags (%s)" % url)
	check("utm_medium=itch&" in MoreGames.link(steam, "menu", MoreGames.SELF, "itch"), "the UTM medium says where the game was played")
	for pair: Array in [["pachinko.twinspear.com", "site"], ["html-classic.itch.zone", "itch"], ["v6p9d9t4.ssl.hwcdn.net", "itch"],
			["nathanielinman.itch.io", "itch"], ["localhost", "dev"], ["", "dev"], ["Games.Example.com", "games.example.com"],
			["notitch.zone.evil.com", "notitch.zone.evil.com"], ["eviltwinspear.com", "eviltwinspear.com"], ["a&b=c", "abc"]]:
		check(MoreGames.host_label(pair[0]) == pair[1], "host %s is labelled %s (got %s)" % [pair[0], pair[1], MoreGames.host_label(pair[0])])
	var web: Dictionary = ranked[1]
	var web_url := MoreGames.link(web, "menu", MoreGames.SELF, "site")
	check(web.platform == "web" and web_url == "%s%sutm_source=pachinko&utm_medium=site&utm_campaign=menu" % [web.url, "&" if "?" in web.url else "?"],
		"links to the other web games carry the same UTM tags (%s)" % web_url)
	check(MoreGames.parse("not json").is_empty() and MoreGames.parse('{"version": 2, "games": []}').is_empty(), "a broken or newer feed is ignored")
	check(MoreGames.parse('{"version": 1, "games": [{"id": "x"}, {"id": "ok", "title": "Ok", "pitch": "p", "url": "http://insecure", "platform": "web", "free": true, "audience": []}]}').is_empty(), "malformed or non-https entries are dropped")
	var tel := preload("res://scripts/autoload/telemetry.gd")
	var keys: Array = tel.promo_row("det33", "end").keys().map(func(k: Variant) -> String: return str(k))
	keys.sort()
	check(keys == PROMO_KEYS, "the click row has exactly the expected keys")


## Packed audio over this many seconds fails the check below unless it is a listed one-shot.
const PACKED_MAX_SECONDS := 6.0
## One-shots longer than PACKED_MAX_SECONDS that stay packed on purpose, because they must
## sound the moment they land (none today: the longest effect, fever.wav, is 2.2 s).
## Anything that loops, runs as a bed or waits for no input belongs on the site instead.
const PACKED_STINGERS: Array[String] = []


## Nate's rule for his web games (2026-11-29): long audio (music, ambience beds, room tone,
## loop layers) is served by the site and fetched when it is about to play, never packed
## into the .pck every player downloads before the game starts. Reads only file headers.
func _packed_audio() -> void:
	var skip := ["res://.godot", "res://web"]  # the site's own files, never packed
	var presets := ConfigFile.new()
	if presets.load("res://export_presets.cfg") == OK:
		for section in presets.get_sections():
			for f in str(presets.get_value(section, "exclude_filter", "")).split(",", false):
				f = f.strip_edges()
				if f.ends_with("/*"):
					skip.append("res://" + f.trim_suffix("/*"))
	check("res://tests" in skip and "res://tools" in skip, "the export presets' excluded folders are skipped")
	var files: Array[String] = []
	_audio_files("res://", skip, files)
	check(not files.is_empty(), "packed audio found")
	check(files.all(func(f: String) -> bool: return not f.begins_with("res://web/")), "the site's audio is not scanned as packed")
	# The header readers, against Godot's own decoders: every packed file and a served track.
	var music: Variant = JSON.parse_string(FileAccess.get_file_as_string("res://data/music.json"))
	var track := "res://web/music/" + str(music.run[0]) if music is Dictionary and music.has("run") else ""
	check(track != "" and _audio_seconds(track) > 60.0, "reads a served Ogg's length (%s)" % track)
	for path in files + ([track] as Array[String]):
		var secs := _audio_seconds(path)
		check(secs >= 0.0, "can read the length of %s (WAV or Ogg Vorbis only)" % path)
		var stream: AudioStream = null
		match path.get_extension().to_lower():
			"wav": stream = AudioStreamWAV.load_from_file(path)
			"ogg": stream = AudioStreamOggVorbis.load_from_file(path)
		if stream:
			check(absf(secs - stream.get_length()) < 0.02,
				"%s: the header says %.3f s, Godot decodes %.3f s" % [path, secs, stream.get_length()])
		if secs > PACKED_MAX_SECONDS and not path.begins_with("res://web/"):
			check(path in PACKED_STINGERS, ("%s is %.1f s and packed into the .pck: serve it from the site " +
				"instead (web/ambient/<name>.<hash>.ogg, listed in data/ambient.json, played with " +
				"Sfx.ambient()), or if it is a one-shot that must sound the moment it lands, add it to " +
				"PACKED_STINGERS in tests/run_tests.gd") % [path, secs])


func _audio_files(dir: String, skip: Array, out: Array[String]) -> void:
	if dir.trim_suffix("/") in skip or FileAccess.file_exists(dir.path_join(".gdignore")):
		return
	var d := DirAccess.open(dir)
	if d == null:
		return
	for f in d.get_files():
		if f.get_extension().to_lower() in ["wav", "ogg", "mp3", "oga", "opus", "flac"]:
			out.append(dir.path_join(f))
	for sub in d.get_directories():
		_audio_files(dir.path_join(sub), skip, out)


## Seconds of audio in a WAV (data size over byte rate) or an Ogg Vorbis file (the last
## page's granule position over the sample rate), from headers alone; -1 if unreadable.
func _audio_seconds(path: String) -> float:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null or f.get_length() < 64:
		return -1.0
	var magic := f.get_buffer(4).get_string_from_ascii()
	if magic == "RIFF":
		f.seek(12)
		var byte_rate := 0
		while f.get_position() + 8 <= f.get_length():
			var id := f.get_buffer(4).get_string_from_ascii()
			var size := f.get_32()
			var at := f.get_position()
			if id == "fmt ":
				f.seek(at + 8)
				byte_rate = f.get_32()
			elif id == "data":
				return float(size) / byte_rate if byte_rate > 0 else -1.0
			f.seek(at + size + (size & 1))
		return -1.0
	if magic == "OggS":
		f.seek(26)
		var head := f.get_buffer(f.get_8() + 12)  # segment table, then 0x01 "vorbis" version(4) channels(1)
		if head.size() < 11 or head.slice(head.size() - 11, head.size() - 5).get_string_from_ascii() != "vorbis":
			return -1.0
		var rate := f.get_32()
		var tail_len := mini(f.get_length(), 65536)
		f.seek(f.get_length() - tail_len)
		var tail := f.get_buffer(tail_len)
		for i in range(tail_len - 14, -1, -1):
			if tail[i] == 0x4f and tail[i + 1] == 0x67 and tail[i + 2] == 0x67 and tail[i + 3] == 0x53:
				return float(tail.decode_s64(i + 6)) / rate if rate > 0 else -1.0
		return -1.0
	return -1.0
