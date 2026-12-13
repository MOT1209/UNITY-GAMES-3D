## Gameplay core validation (Phase 1 gameplay upgrade) — runs headless:
##   godot --headless --path . res://tests/gameplay_core_validation.tscn
## Movement (acceleration curve, braking, reversal, sprint, turning, carrying the ball, balance recovery, tick-rate
## consistency), ball physics (rolling, bounce, Magnus curl, settling, speed ceiling, tick-rate consistency), ball
## control (first touch with ratings and pressure), passing (pace vs distance, error from pressure / motion / weak
## foot, lob carry), shooting (power, direction, elevation, attribute influence) and AI parity of the pressure rules.
extends Node

const BALL_SCENE := "res://scenes/ball/football_ball.tscn"
const PLAYER_SCENE := "res://scenes/player/player.tscn"
const TEAM_H := "club_royal_harbor"
const TEAM_A := "club_northgate_utd"

var _passed := 0
var _failed := 0
var _env: Node3D


func _check(ok: bool, name: String, detail := "") -> void:
	if ok:
		_passed += 1
		print("[PASS] %s%s" % [name, (" — " + detail) if detail != "" else ""])
	else:
		_failed += 1
		print("[FAIL] %s%s" % [name, (" — " + detail) if detail != "" else ""])


func _frames(n: int) -> void:
	for i in n:
		await get_tree().physics_frame


func _ready() -> void:
	await get_tree().process_frame
	print("=== KING FOOTBALL — Gameplay core validation ===")
	await _test_acceleration_curve()
	await _test_deceleration_and_reversal()
	await _test_turning()
	await _test_carrying_the_ball()
	await _test_balance_recovery()
	await _test_attribute_movement_differences()
	await _test_movement_tick_rate_consistency()
	await _test_ball_rolling_and_pass_pace()
	await _test_ball_bounce_and_settle()
	await _test_ball_spin_magnus()
	await _test_ball_settle_tick_rate_consistency()
	await _test_pressure_for_every_player()
	await _test_first_touch()
	await _test_pass_error_model()
	await _test_pass_execution_direction()
	await _test_lob_and_cross_carry()
	await _test_shooting()
	await _test_match_ai_pressure_wiring()
	print("=== Validation summary: %d passed, %d failed ===" % [_passed, _failed])
	get_tree().quit(1 if _failed > 0 else 0)


# --- Stage helpers ----------------------------------------------------------------------------------------------

func _spawn_env() -> void:
	if _env != null:
		_env.free()
	_env = Node3D.new()
	add_child(_env)
	var ground := StaticBody3D.new()
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(200.0, 1.0, 200.0)
	shape.shape = box
	shape.position.y = -0.5
	ground.add_child(shape)
	_env.add_child(ground)


func _player(at: Vector3, data: PlayerData = null) -> PlayerController:
	var p: PlayerController = (load(PLAYER_SCENE) as PackedScene).instantiate()
	p.position = at
	_env.add_child(p)
	var it := AIIntent.new()
	p.intent = it
	var acts := _acts(p)
	acts.intent = it
	if data != null:
		p.attribute_modifiers = AttributeModifiers.new(data)
		acts.attribute_modifiers = p.attribute_modifiers
	await get_tree().physics_frame
	return p


func _acts(p: PlayerController) -> FootballActions:
	return p.get_node("BallActions") as FootballActions


func _ball(at: Vector3) -> BallController:
	var b: BallController = (load(BALL_SCENE) as PackedScene).instantiate()
	b.position = at
	_env.add_child(b)
	return b


func _data(ratings: Dictionary, detail: Dictionary = {}, id := "core_test") -> PlayerData:
	var d := PlayerData.new()
	d.id = id
	for k: String in ratings:
		d.set(k, ratings[k])
	d.detail = detail.duplicate()
	return d


func _planar(v: Vector3) -> float:
	return Vector2(v.x, v.z).length()


## Runs `p` along +X with sprint held for `seconds`; returns [planar speeds per tick].
func _run(p: PlayerController, seconds: float, sprint := true, dir := Vector3.RIGHT) -> Array[float]:
	var it := p.intent as AIIntent
	it.set_move_world(dir)
	if sprint:
		it.press(&"sprint")
	else:
		it.release(&"sprint")
	var out: Array[float] = []
	var n := int(round(seconds * Engine.physics_ticks_per_second))
	for i in n:
		await get_tree().physics_frame
		out.append(p.get_current_speed())
	return out


func _time_to(speeds: Array[float], v: float) -> float:
	for i in speeds.size():
		if speeds[i] >= v:
			return float(i + 1) / Engine.physics_ticks_per_second
	return INF


# --- Movement -----------------------------------------------------------------------------------------------------

func _test_acceleration_curve() -> void:
	_spawn_env()
	var p := await _player(Vector3(0, 0.05, 0))
	var c := p.config
	_check(p.acceleration_curve(0.0, 8.0) > 1.0 and p.acceleration_curve(8.0, 8.0) < 1.0
			and p.acceleration_curve(4.0, 8.0) < p.acceleration_curve(1.0, 8.0),
			"acceleration bursts from a standstill and tapers near top speed",
			"%.2f / %.2f / %.2f" % [p.acceleration_curve(0.0, 8.0), p.acceleration_curve(4.0, 8.0), p.acceleration_curve(8.0, 8.0)])
	var speeds := await _run(p, 1.4, true)
	var t_half := _time_to(speeds, c.sprint_speed * 0.5)
	var t_full := _time_to(speeds, c.sprint_speed * 0.95)
	var linear_half := c.sprint_speed * 0.5 / c.acceleration
	_check(t_half < linear_half, "first half of the sprint is quicker than the old linear ramp",
			"%.3f s vs %.3f s" % [t_half, linear_half])
	_check(t_full < 0.75, "95 %% of sprint speed within 0.75 s (no sluggish ramp)", "%.3f s" % t_full)
	_check(absf(speeds[-1] - c.sprint_speed) < 0.15, "neutral player reaches the configured sprint speed",
			"%.2f m/s" % speeds[-1])
	var jumps := 0.0
	for i in range(1, speeds.size()):
		jumps = maxf(jumps, speeds[i] - speeds[i - 1])
	_check(jumps <= c.acceleration * c.acceleration_burst / Engine.physics_ticks_per_second + 0.01,
			"no velocity jump larger than one tick of the burst acceleration", "max step %.3f m/s" % jumps)
	var walk := await _run(p, 1.0, false)
	_check(absf(walk[-1] - c.normal_speed) < 0.15, "releasing sprint settles to the run speed (smooth transition)",
			"%.2f m/s" % walk[-1])


func _test_deceleration_and_reversal() -> void:
	_spawn_env()
	var p := await _player(Vector3(0, 0.05, 0))
	await _run(p, 1.2, true)
	var it := p.intent as AIIntent
	it.release_all()
	var t := 0
	while p.get_current_speed() > PlayerController.IDLE_SPEED_EPSILON and t < 120:
		await get_tree().physics_frame
		t += 1
	var expect := p.config.sprint_speed / p.config.deceleration
	_check(float(t) / 60.0 < expect + 0.1, "stops from a sprint in about sprint/deceleration",
			"%.3f s (expected ~%.3f s)" % [float(t) / 60.0, expect])
	await _run(p, 1.2, true)
	var start_v := p.velocity.x
	it.set_move_world(Vector3.LEFT)
	t = 0
	while p.velocity.x > 0.0 and t < 120:
		await get_tree().physics_frame
		t += 1
	var old_model := start_v / p.config.acceleration
	_check(float(t) / 60.0 <= start_v / p.config.deceleration + 0.035,
			"reversing a sprint brakes with the deceleration first (sharper cut-back)",
			"%.3f s to zero, old model %.3f s" % [float(t) / 60.0, old_model])
	it.release_all()


func _test_turning() -> void:
	_spawn_env()
	var p := await _player(Vector3(0, 0.05, 0))
	var walk_cap := p.turn_rate_cap()
	await _run(p, 1.2, true)
	var sprint_cap := p.turn_rate_cap()
	_check(sprint_cap < walk_cap and sprint_cap >= walk_cap * p.config.sprint_turn_factor - 1.0,
			"the body turns slower at sprint pace", "%.0f deg/s vs %.0f deg/s" % [sprint_cap, walk_cap])
	p.with_ball = true
	var ball_cap := p.turn_rate_cap()
	_check(ball_cap < sprint_cap, "turning with the ball at the feet is slower again", "%.0f deg/s" % ball_cap)
	p.with_ball = false
	(p.intent as AIIntent).release_all()
	var agile := await _player(Vector3(5, 0.05, 0), _data({}, {"agility": 92}, "agile"))
	var stiff := await _player(Vector3(10, 0.05, 0), _data({}, {"agility": 35}, "stiff"))
	var ra := agile.turn_rate_cap()
	var rs := stiff.turn_rate_cap()
	_check(ra > rs * 1.15 and ra < rs * 1.6, "agility makes turns noticeably (not absurdly) quicker",
			"%.0f vs %.0f deg/s" % [ra, rs])
	# A 180-degree turn: time until the body faces the new way, agile vs stiff.
	var times := []
	for pl: PlayerController in [agile, stiff]:
		pl.rotation.y = 0.0
		var it := pl.intent as AIIntent
		it.set_move_world(Vector3(0, 0, 1))      # facing -Z -> turn to +Z
		var n := 0
		while absf(angle_difference(pl.rotation.y, PI)) > 0.1 and n < 120:
			await get_tree().physics_frame
			n += 1
		times.append(float(n) / 60.0)
		it.release_all()
	_check(times[0] < times[1], "the agile player completes a 180-degree turn first",
			"%.3f s vs %.3f s" % [times[0], times[1]])


func _test_carrying_the_ball() -> void:
	_spawn_env()
	var p := await _player(Vector3(0, 0.05, 0))
	_check(absf(p.carry_speed_factor() - p.config.dribble_speed_factor) < 0.001,
			"neutral carrier keeps config.dribble_speed_factor of his pace", "%.3f" % p.carry_speed_factor())
	p.with_ball = true
	var speeds := await _run(p, 1.5, true)
	var expect := p.config.sprint_speed * p.config.dribble_speed_factor
	_check(absf(speeds[-1] - expect) < 0.15, "sprinting with the ball is slower than without it",
			"%.2f m/s (expected %.2f)" % [speeds[-1], expect])
	p.with_ball = false
	(p.intent as AIIntent).release_all()
	var good := await _player(Vector3(5, 0.05, 0), _data({}, {"ball_control": 90, "dribbling_skill": 92}, "cc_good"))
	var poor := await _player(Vector3(10, 0.05, 0), _data({}, {"ball_control": 30, "dribbling_skill": 28}, "cc_poor"))
	var fg := good.carry_speed_factor()
	var fp := poor.carry_speed_factor()
	_check(fg > fp and fg - fp < 0.06, "close control lessens the carrying penalty (bounded)", "%.3f vs %.3f" % [fg, fp])


func _test_balance_recovery() -> void:
	_spawn_env()
	var steady := await _player(Vector3(0, 0.05, 0), _data({}, {"balance": 92}, "steady"))
	var shaky := await _player(Vector3(4, 0.05, 0), _data({}, {"balance": 30}, "shaky"))
	var neutral := await _player(Vector3(8, 0.05, 0))
	for pl: PlayerController in [steady, shaky, neutral]:
		pl.lose_balance(0.5, 0.7)
	_check(absf(neutral._balance_left - 0.5) < 0.001, "a neutral player keeps the requested balance-loss time")
	_check(steady._balance_left < neutral._balance_left and neutral._balance_left < shaky._balance_left,
			"the balance attribute shortens / lengthens the recovery",
			"%.2f / %.2f / %.2f s" % [steady._balance_left, neutral._balance_left, shaky._balance_left])
	await _frames(int(steady._balance_left * 60.0) + 2)
	_check(not steady.is_off_balance() and shaky.is_off_balance(), "the steady player is back first")
	# Off balance caps the top speed while it lasts, then the full pace returns.
	_spawn_env()
	var p := await _player(Vector3(0, 0.05, 0))
	await _run(p, 1.2, true)
	p.lose_balance(0.6, 0.6)
	var during := await _run(p, 0.5, true)
	_check(during[-1] < p.config.sprint_speed * 0.65, "off balance limits the top speed", "%.2f m/s" % during[-1])
	var after := await _run(p, 0.9, true)
	_check(after[-1] > p.config.sprint_speed - 0.2, "full pace returns after the recovery", "%.2f m/s" % after[-1])
	(p.intent as AIIntent).release_all()


func _test_attribute_movement_differences() -> void:
	_spawn_env()
	var fast := await _player(Vector3(0, 0.05, 0), _data({"pace": 92, "physical": 70}, {}, "fast"))
	var slow := await _player(Vector3(0, 0.05, 6), _data({"pace": 45, "physical": 60}, {}, "slow"))
	var sf: Array[float] = []
	var ss: Array[float] = []
	(fast.intent as AIIntent).set_move_world(Vector3.RIGHT)
	(fast.intent as AIIntent).press(&"sprint")
	(slow.intent as AIIntent).set_move_world(Vector3.RIGHT)
	(slow.intent as AIIntent).press(&"sprint")
	for i in 90:
		await get_tree().physics_frame
		sf.append(fast.get_current_speed())
		ss.append(slow.get_current_speed())
	var ratio := sf[-1] / ss[-1]
	_check(ratio > 1.08 and ratio < 1.3, "pace makes a noticeable but bounded top-speed difference", "x%.3f" % ratio)
	_check(_time_to(sf, 6.0) < _time_to(ss, 6.0), "the quicker player reaches 6 m/s first",
			"%.3f s vs %.3f s" % [_time_to(sf, 6.0), _time_to(ss, 6.0)])


## The same sprint at 60 Hz and at 120 Hz physics: same top speed, same time to 95 %.
func _test_movement_tick_rate_consistency() -> void:
	var results := []
	for hz in [60, 120]:
		Engine.physics_ticks_per_second = hz
		_spawn_env()
		var p := await _player(Vector3(0, 0.05, 0))
		var sp := await _run(p, 1.2, true)
		results.append([_time_to(sp, p.config.sprint_speed * 0.95), sp[-1]])
		(p.intent as AIIntent).release_all()
	Engine.physics_ticks_per_second = 60
	_check(absf(results[0][0] - results[1][0]) < 0.03 and absf(results[0][1] - results[1][1]) < 0.05,
			"movement is the same at 60 Hz and 120 Hz physics",
			"95%% at %.3f / %.3f s, top %.2f / %.2f m/s" % [results[0][0], results[1][0], results[0][1], results[1][1]])


# --- Ball physics -------------------------------------------------------------------------------------------------

## A struck ground pass rolls (no long skid) and `FootballActions.assisted_pass_power(d)` arrives at a receivable pace.
func _test_ball_rolling_and_pass_pace() -> void:
	for d: float in [10.0, 20.0, 30.0]:
		_spawn_env()
		var b := _ball(Vector3(0, 0.12, 0))
		await _frames(10)
		b.strike(Vector3.RIGHT, FootballActions.assisted_pass_power(d), 0.0)
		var arrive := -1.0
		var max_y := 0.0
		for i in 600:
			await get_tree().physics_frame
			max_y = maxf(max_y, b.global_position.y)
			if b.global_position.x >= d:
				arrive = _planar(b.linear_velocity)
				break
		_check(arrive >= 3.0 and arrive <= 9.0, "ground pass over %d m arrives at a receivable pace" % int(d),
				"%.2f m/s (power %.1f)" % [arrive, FootballActions.assisted_pass_power(d)])
		_check(max_y < 0.25, "ground pass over %d m stays on the grass" % int(d), "max height %.2f m" % max_y)


func _test_ball_bounce_and_settle() -> void:
	_spawn_env()
	var b := _ball(Vector3(0, 3.0, 0))
	var apexes: Array[float] = []
	var rising := false
	var last_y := b.global_position.y
	for i in 360:
		await get_tree().physics_frame
		var y := b.global_position.y
		if y > last_y:
			rising = true
		elif rising and y < last_y:
			apexes.append(last_y)
			rising = false
		last_y = y
	_check(apexes.size() >= 2 and apexes[1] < apexes[0] and apexes[0] < 3.0,
			"bounces lose height every impact", str(apexes.slice(0, 3)))
	_check(b.get_ball_speed() < 0.1, "dropped ball comes to rest within 6 s", "%.3f m/s" % b.get_ball_speed())
	_spawn_env()
	var r := _ball(Vector3(0, 0.12, 0))
	await _frames(10)
	r.strike(Vector3.RIGHT, 3.0, 0.0)
	var stop_t := -1.0
	for i in 900:
		await get_tree().physics_frame
		if r.get_ball_speed() < 0.02:
			stop_t = float(i) / 60.0
			break
	# Real grass: a 3 m/s roll covers roughly 6..12 m. The time is long (exponential tail, see the report) but bounded.
	_check(r.global_position.x > 6.0 and r.global_position.x < 12.0, "a 3 m/s roll stops after a realistic distance",
			"%.2f m" % r.global_position.x)
	_check(stop_t > 0.5 and stop_t < 10.0, "a slow roll settles (no endless creep)", "%.2f s" % stop_t)
	_spawn_env()
	var f := _ball(Vector3(0, 0.12, 0))
	await _frames(5)
	f.apply_kick(Vector3.RIGHT, 200.0, 0.0)
	await _frames(1)
	_check(f.get_ball_speed() <= f.config.max_ball_speed + 0.01, "speed ceiling holds against a huge kick",
			"%.2f m/s" % f.get_ball_speed())


func _test_ball_spin_magnus() -> void:
	var lateral := []
	for spin: float in [0.0, 10.0, -10.0]:
		_spawn_env()
		var b := _ball(Vector3(0, 0.12, 0))
		await _frames(10)
		b.strike_with_spin(Vector3(0, 0, -1), 22.0, 4.0, spin)
		for i in 60:
			await get_tree().physics_frame
			if b.global_position.z < -20.0:
				break
		lateral.append(b.global_position.x)
	_check(absf(lateral[0]) < 0.05, "no spin, no curl", "%.3f m" % lateral[0])
	_check(lateral[1] < -0.3 and lateral[2] > 0.3, "sidespin curls the ball to opposite sides (Magnus)",
			"+spin %.2f m, -spin %.2f m" % [lateral[1], lateral[2]])
	_check(absf(absf(lateral[1]) - absf(lateral[2])) < 0.2 and absf(lateral[1]) < 3.0,
			"the curl is symmetric and bounded over 20 m", "%.2f / %.2f m" % [lateral[1], lateral[2]])


## Fix check: the rolling settle ramp is per second now (was per physics step): the same roll stops in the same
## place at 60 Hz and at 120 Hz.
func _test_ball_settle_tick_rate_consistency() -> void:
	var dist := []
	for hz in [60, 120]:
		Engine.physics_ticks_per_second = hz
		_spawn_env()
		var b := _ball(Vector3(0, 0.12, 0))
		await _frames(10)
		b.strike(Vector3.RIGHT, 2.5, 0.0)
		for i in hz * 8:
			await get_tree().physics_frame
			if b.get_ball_speed() < 0.02 and i > 10:
				break
		dist.append(b.global_position.x)
	Engine.physics_ticks_per_second = 60
	_check(absf(dist[0] - dist[1]) < maxf(dist[0] * 0.1, 0.1), "a slow roll stops in the same place at 60 / 120 Hz",
			"%.2f m vs %.2f m" % [dist[0], dist[1]])


# --- Ball control / pressure --------------------------------------------------------------------------------------

## Fix check: pressure used to come only from the human aim assist, so an AI player (no assist) never felt it.
func _test_pressure_for_every_player() -> void:
	_spawn_env()
	var p := await _player(Vector3(0, 0.05, 0), _data({"passing": 70}))
	var acts := _acts(p)
	_check(acts.aim_assist == null, "stage player has no aim assist (like an AI player)")
	_check(is_equal_approx(acts.pressure_quality(), 1.0), "no opponent wired: no pressure")
	var opp := [Vector3(1.0, 0.0, 0.0)]
	acts.nearest_opponent = func(_pos: Vector3) -> Vector3: return opp[0]
	var close := acts.pressure_quality()
	_check(close < 0.9 and close >= HumanAimAssist.PRESSURE_FLOOR, "an opponent 1 m away pressures a player without assist",
			"%.3f" % close)
	opp[0] = Vector3(10.0, 0.0, 0.0)
	_check(is_equal_approx(acts.pressure_quality(), 1.0), "an opponent 10 m away does not")
	opp[0] = Vector3.INF
	_check(is_equal_approx(acts.pressure_quality(), 1.0), "no opponent (INF) means no pressure")


func _test_first_touch() -> void:
	# A firm 12 m/s pass is received by a good and a poor first touch, free and under pressure; the distance the ball
	# runs on after the touch is the measure (lower = cleaner touch).
	var runs := {}
	for case: Array in [["good", 90, false], ["poor", 30, false], ["good_pressed", 90, true]]:
		_spawn_env()
		var p := await _player(Vector3(0, 0.05, 0), _data({"dribbling": case[1]}, {}, "ft_" + case[0]))
		var acts := _acts(p)
		if case[2]:
			acts.nearest_opponent = func(_pos: Vector3) -> Vector3: return Vector3(0.7, 0.0, 0.7)
		var b := _ball(Vector3(-9.0, 0.12, 0.0))
		await _frames(10)
		b.strike(Vector3.RIGHT, 12.0, 0.0)
		var received := [false]
		acts.ball_received.connect(func(_s: float) -> void: received[0] = true)
		var at_feet := -1.0
		for i in 240:
			await get_tree().physics_frame
			if at_feet < 0.0 and b.global_position.x >= -0.7:
				at_feet = _planar(b.linear_velocity)
		runs[case[0]] = [received[0], at_feet]
	_check(runs["good"][0] and runs["poor"][0], "both players bring a firm ground pass under control")
	_check(runs["good"][1] < runs["poor"][1], "the better first touch takes more pace off the ball",
			"%.2f vs %.2f m/s at the feet" % [runs["good"][1], runs["poor"][1]])
	_check(runs["good"][1] < runs["good_pressed"][1], "pressure loosens even a good first touch",
			"%.2f free vs %.2f m/s pressed" % [runs["good"][1], runs["good_pressed"][1]])
	_check(runs["poor"][1] < 12.0 * 0.85, "even a poor touch takes pace off a firm pass (no guaranteed failure)",
			"%.2f m/s" % runs["poor"][1])


# --- Passing ------------------------------------------------------------------------------------------------------

func _test_pass_error_model() -> void:
	_spawn_env()
	var p := await _player(Vector3(0, 0.05, 0), _data({"passing": 75}, {}, "passer"))
	var acts := _acts(p)
	var aim := Vector3(0, 0, -1)
	var base := acts.pass_error_for(aim)
	_check(absf(base - acts.attribute_modifiers.pass_error_degrees()) < 0.001,
			"a free standing pass keeps the rating's error", "%.2f deg" % base)
	acts.nearest_opponent = func(_pos: Vector3) -> Vector3: return Vector3(0.8, 0.0, 0.0)
	var pressed := acts.pass_error_for(aim)
	_check(pressed > base * 1.2 and pressed < base * 1.6, "pressure widens the pass error (bounded)",
			"%.2f deg" % pressed)
	acts.nearest_opponent = Callable()
	p.velocity = Vector3(0, 0, -7.5)
	var along := acts.pass_error_for(aim)
	var across := acts.pass_error_for(Vector3(1, 0, 0))
	var back := acts.pass_error_for(Vector3(0, 0, 1))
	p.velocity = Vector3.ZERO
	_check(along > base and across > along and back > across, "passing on the run, across it and against it gets harder",
			"%.2f / %.2f / %.2f deg" % [along, across, back])
	_check(back < base * 1.7, "the motion penalty stays moderate", "x%.2f" % (back / base))
	var none := await _player(Vector3(5, 0.05, 0))
	_check(_acts(none).pass_error_for(aim) == 0.0, "a player without ratings keeps the error-free legacy pass")
	var good := AttributeModifiers.new(_data({"passing": 92}))
	var poor := AttributeModifiers.new(_data({"passing": 40}))
	_check(good.pass_error_degrees() < poor.pass_error_degrees() * 0.5, "the passing rating separates pass accuracy",
			"%.2f vs %.2f deg" % [good.pass_error_degrees(), poor.pass_error_degrees()])
	# Weak foot: a right-footer with 2-star weak foot playing off the left foot.
	var wf := _data({"passing": 75}, {"ball_control": 60}, "weakfoot_probe")
	var mods := AttributeModifiers.new(wf)
	_check(mods.foot_quality(-1.0) < 1.0 and mods.foot_quality(1.0) == 1.0, "a right-footer's left foot is weaker",
			"%.2f" % mods.foot_quality(-1.0))
	var wp := await _player(Vector3(10, 0.05, 0), wf)
	var b := _ball(Vector3(10.0 - 0.3, 0.12, -0.35))         # on the player's left (he faces -Z)
	await _frames(15)
	var weak_err := _acts(wp).pass_error_for(aim)
	b.global_position = Vector3(10.0 + 0.3, 0.12, -0.35)
	await _frames(3)
	var strong_err := _acts(wp).pass_error_for(aim)
	_check(weak_err > strong_err * 1.05, "a weak-foot pass is less accurate than a strong-foot pass",
			"%.2f vs %.2f deg" % [weak_err, strong_err])


## Fix check: a human pass to an assist target used to be pulled 35 % toward the ball's side (the kick blend), so a pass
## to a mate 45 degrees off the ball line left ~16 degrees wide. The AI pre-compensated; the human now does the same.
func _test_pass_execution_direction() -> void:
	var devs := []
	for mate: Vector3 in [Vector3(14, 0, -14), Vector3(-12, 0, -16), Vector3(0, 0, -20)]:
		_spawn_env()
		var p := await _player(Vector3(0, 0.05, 0))          # no ratings: no random error, only the kick geometry
		var acts := _acts(p)
		var assist := HumanAimAssist.new()
		var mates: Array[Vector3] = [mate]
		var opps: Array[Vector3] = [Vector3(40, 0, 40)]
		assist.context = func() -> Dictionary:
			return {"teammates": mates, "opponents": opps, "goal": Vector3(0, 0, -52.5)}
		acts.aim_assist = assist
		var it := p.intent as AIIntent
		var b := _ball(Vector3(0.0, 0.12, -0.5))            # ball straight ahead of the body
		await _frames(8)
		it.set_move_world(Vector3(mate.x, 0, mate.z).normalized() * 0.01)    # stick toward the mate, body ~still
		it.begin_tick()
		it.press(&"pass")
		await _frames(1)
		it.begin_tick()
		it.release(&"pass")
		await _frames(4)
		var v := Vector3(b.linear_velocity.x, 0.0, b.linear_velocity.z)
		var want := (mate - b.global_position)
		want.y = 0.0
		devs.append(rad_to_deg(v.normalized().angle_to(want.normalized())) if v.length() > 3.0 else 99.0)
		it.release_all()
	_check(devs.max() < 3.0, "an assisted human pass leaves toward the chosen mate (blend compensated like the AI)",
			"deviation %s deg" % str(devs))


func _test_lob_and_cross_carry() -> void:
	var cfg := BallActionConfig.new()
	var carries := []
	for power: float in [cfg.min_lob_power, cfg.default_lob_power, cfg.max_lob_power]:
		_spawn_env()
		var b := _ball(Vector3(0, 0.12, 0))
		await _frames(10)
		b.strike(Vector3.RIGHT, power, cfg.lob_lift)
		var apex := 0.0
		var land := -1.0
		for i in 240:
			await get_tree().physics_frame
			apex = maxf(apex, b.global_position.y)
			if i > 10 and b.global_position.y < 0.2 and land < 0.0:
				land = b.global_position.x
				break
		carries.append([power, land, apex])
	_check(carries[0][1] < carries[1][1] and carries[1][1] < carries[2][1],
			"lob carry grows with power (power-distance relation)", str(carries))
	_check(carries[1][2] > 1.8 and carries[1][2] < 3.5, "lob apex clears a standing player but is not a skyer",
			"%.2f m" % carries[1][2])


# --- Shooting -----------------------------------------------------------------------------------------------------

func _test_shooting() -> void:
	var strong := AttributeModifiers.new(_data({"shooting": 90}))
	var weak := AttributeModifiers.new(_data({"shooting": 45}))
	_check(strong.shot_power_multiplier() > weak.shot_power_multiplier(), "shooting rating adds power",
			"x%.3f vs x%.3f" % [strong.shot_power_multiplier(), weak.shot_power_multiplier()])
	_check(strong.shot_error_degrees() < weak.shot_error_degrees() * 0.6, "shooting rating narrows the spread",
			"%.1f vs %.1f deg" % [strong.shot_error_degrees(), weak.shot_error_degrees()])
	_spawn_env()
	var p := await _player(Vector3(0, 0.05, 0), _data({"shooting": 80}, {}, "shooter"))
	var acts := _acts(p)
	var s0 := acts.shot_spread_degrees(0.0)
	var s1 := acts.shot_spread_degrees(1.0)
	_check(s1 > s0 * 1.5, "a full-power shot is less accurate (power is not accuracy)", "%.1f vs %.1f deg" % [s0, s1])
	acts.nearest_opponent = func(_pos: Vector3) -> Vector3: return Vector3(0.8, 0.0, 0.0)
	_check(acts.shot_spread_degrees(0.0) > s0 * 1.3, "pressure widens the shot spread for a player without assist",
			"%.1f deg" % acts.shot_spread_degrees(0.0))
	acts.nearest_opponent = Callable()
	p.velocity = Vector3(7.5, 0, 0)
	var run_across := acts.motion_error_mult(Vector3(0, 0, -1))
	var run_along := acts.motion_error_mult(Vector3(1, 0, 0))
	p.velocity = Vector3.ZERO
	_check(run_along > 1.0 and run_across > run_along and run_across < 1.5,
			"shooting on the run is harder, across the run harder still", "x%.2f / x%.2f" % [run_along, run_across])
	# Real strikes: elevation grows with charge, the ball heads along the aim within the spread.
	var spread0 := s0
	var lifts := []
	for ratio: float in [0.0, 1.0]:
		_spawn_env()
		var sp := await _player(Vector3(0, 0.05, 0), _data({"shooting": 80}, {}, "lift_%d" % int(ratio)))
		var b := _ball(Vector3(0.0, 0.12, -0.5))
		await _frames(8)
		var sa := _acts(sp)
		(sp.intent as AIIntent).set_aim_world(Vector3(0, 0, -1))
		sa._strike_shot(20.0, ratio, ShotTechnique.NORMAL)
		await _frames(2)
		var v := b.linear_velocity
		lifts.append([v.y, rad_to_deg(Vector3(v.x, 0, v.z).normalized().angle_to(Vector3(0, 0, -1))), _planar(v)])
	_check(lifts[1][0] > lifts[0][0], "a charged shot rises more than a tapped one",
			"vy %.2f vs %.2f m/s" % [lifts[1][0], lifts[0][0]])
	_check(lifts[0][1] < spread0 + 3.0, "the shot leaves along the aim within the spread",
			"%.1f deg" % lifts[0][1])
	_check(lifts[0][2] > 15.0 and lifts[0][2] < 34.5, "shot pace is realistic and under the ceiling",
			"%.1f m/s" % lifts[0][2])


# --- Match wiring -------------------------------------------------------------------------------------------------

## In a real match every outfield player (both sides, AI included) has the opponent query the pressure rule reads.
func _test_match_ai_pressure_wiring() -> void:
	var db := get_node("/root/TeamDB")
	db.reload()
	var setup := MatchSetup.new()
	setup.home_id = TEAM_H
	setup.away_id = TEAM_A
	setup.duration_minutes = 2
	setup.human_side = "home"
	setup.rng_seed = 5
	var m := MatchManager.new()
	m.return_to_menu_on_finish = false
	add_child(m)
	var err := m.begin(setup, db)
	_check(err == "", "match builds", err)
	await _frames(3)
	var wired := 0
	var total := 0
	var with_mods := 0
	for side in ["home", "away"]:
		for e in m.entries[side]:
			var a := e.get("actions") as FootballActions
			if a == null:
				continue
			total += 1
			if a.nearest_opponent.is_valid():
				wired += 1
			if a.attribute_modifiers != null:
				with_mods += 1
	_check(total >= 20 and wired == total, "every player in a match has the opponent query (pressure for AI too)",
			"%d / %d" % [wired, total])
	_check(with_mods == total, "every match player carries attribute modifiers", "%d / %d" % [with_mods, total])
	m.process_mode = Node.PROCESS_MODE_DISABLED
	m.queue_free()
	await get_tree().process_frame
