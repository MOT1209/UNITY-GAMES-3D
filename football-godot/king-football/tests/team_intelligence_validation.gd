## Phase 2 — team intelligence & tactical AI: pure checks of the decision layers (no 3D match, fast).
##   godot --headless --path . res://tests/team_intelligence_validation.tscn
## Player reading by mental ratings (vision / composure / decisions), counter-attack release, support roles, cover
## defender, counter-press, counter detection, keeper angle positioning, manager cooldown / reversal / tactical subs,
## difficulty = reading only. Full matches are measured by `match_quality_validation`.
extends Node

const H := "club_royal_harbor"
const A := "club_obsidian"
const GOAL := Vector3(0, 0, -52.5)          # home attacks -Z
const OWN := Vector3(0, 0, 52.5)

var _passed := 0
var _failed := 0


func _check(ok: bool, name: String, detail := "") -> void:
	if ok:
		_passed += 1
		print("[PASS] %s" % name)
	else:
		_failed += 1
		print("[FAIL] %s%s" % [name, (" — " + detail) if detail != "" else ""])


func _ready() -> void:
	await get_tree().process_frame
	print("=== KING FOOTBALL — Phase 2 team intelligence validation ===")
	_test_reading()
	_test_composure_decision()
	_test_counter_release()
	_test_support_roles()
	_test_defending()
	_test_keeper_positioning()
	_test_manager()
	_test_difficulty()
	print("=== Validation summary: %d passed, %d failed ===" % [_passed, _failed])
	get_tree().quit(1 if _failed > 0 else 0)


func _mods(vision: int, composure: int, decisions: int) -> AttributeModifiers:
	var p := PlayerData.new()
	p.detail = {"vision": vision, "composure": composure, "decisions": decisions}
	return AttributeModifiers.new(p)


func _ctx(extra: Dictionary) -> Dictionary:
	var c := {"pos": Vector3.ZERO, "ball": Vector3.ZERO, "has_ball": true, "goal": GOAL, "own_goal": OWN,
			"teammates": [], "opponents": [], "profile": TacticsPreset.new().pass_profile(), "shoot_range": 24.0}
	c.merge(extra, true)
	c["ball"] = c["pos"]
	return c


func _test_reading() -> void:
	var neutral := PlayerAI.reading(_ctx({}))
	_check(is_equal_approx(neutral["max_dist"], 35.0) and is_equal_approx(neutral["pressure_radius"], 4.0)
			and is_equal_approx(neutral["shot_select"], 1.0) and is_equal_approx(neutral["advance_gain"], PlayerAI.ADVANCE_PASS_GAIN),
			"no ratings: the reading is the tactic's profile unchanged", str(neutral))
	var avg := PlayerAI.reading(_ctx({"attributes": _mods(50, 50, 50)}))
	_check(absf(avg["max_dist"] - 35.0) < 0.5 and absf(avg["pressure_radius"] - 4.0) < 0.1, "rating 50: neutral", str(avg))
	var star := PlayerAI.reading(_ctx({"attributes": _mods(90, 90, 90)}))
	var poor := PlayerAI.reading(_ctx({"attributes": _mods(25, 25, 25)}))
	_check(star["max_dist"] > avg["max_dist"] and avg["max_dist"] > poor["max_dist"], "vision: the better player sees longer passes",
			"%.1f / %.1f / %.1f" % [star["max_dist"], avg["max_dist"], poor["max_dist"]])
	_check(star["pressure_radius"] < poor["pressure_radius"], "composure: the calm player feels pressed later")
	_check(star["shot_select"] > poor["shot_select"] and star["advance_gain"] < poor["advance_gain"],
			"decisions: waits for a better chance, releases a forward pass sooner")
	_check(star["max_dist"] <= 35.0 * 1.2 + 0.01 and poor["max_dist"] >= 35.0 * 0.8 - 0.01, "vision effect bounded (+-20 %)")
	_check(PlayerAI.reading(_ctx({"attributes": _mods(90, 90, 90)})) == star, "reading is deterministic")


## An opponent 3.4 m to the side, the only team-mate 10 m behind: the calm carrier keeps going forward, the nervous
## one feels pressed and plays it back.
func _test_composure_decision() -> void:
	var base := {"pos": Vector3(0, 0, 10), "teammates": [Vector3(0, 0, 18)], "opponents": [Vector3(3.4, 0, 10)]}
	var calm := _ctx(base.merged({"attributes": _mods(50, 90, 50)}))
	var nervous := _ctx(base.merged({"attributes": _mods(50, 20, 50)}))
	var c := PlayerAI.decide(calm)
	var n := PlayerAI.decide(nervous)
	_check(c["action"] == &"" and (c["move"] as Vector3).z < -0.5, "calm carrier is not rushed into a back pass", str(c))
	_check(n["action"] == &"pass" and (n["move"] as Vector3).z > 0.5, "nervous carrier plays it back under the same pressure", str(n))


## A free team-mate 7.8 m nearer goal: normally the carrier runs on (release gain 9 m), on a counter he plays it.
func _test_counter_release() -> void:
	var base := {"pos": Vector3(0, 0, 0), "teammates": [Vector3(4, 0, -8)]}
	var normal := PlayerAI.decide(_ctx(base))
	var counter := PlayerAI.decide(_ctx(base.merged({"counter": true})))
	_check(normal["action"] == &"", "no counter: carrier keeps the ball", str(normal))
	_check(counter["action"] == &"pass", "counter: the forward pass is released early", str(counter))


func _test_support_roles() -> void:
	var carrier := Vector3(0, 0, 0)
	var opponents := [Vector3(-10, 0, -20), Vector3(10, 0, -20), Vector3(0, 0, -30), Vector3(0, 0, -45)]
	var fwd := TeamAI.support_spot(carrier, GOAL, Vector3(0, 0, -10), opponents, [], true)
	_check(fwd != Vector3.INF, "a forward supporter finds a run")
	var gain := absf(GOAL.z - carrier.z) - Vector2(GOAL.x - fwd.x, GOAL.z - fwd.z).length()
	var angle := rad_to_deg(Vector3(0, 0, -1).angle_to(Vector3(fwd.x, 0, fwd.z).normalized()))
	_check(gain >= TeamAI.FORWARD_MIN_GAIN and angle <= TeamAI.FORWARD_ANGLE + 1.0, "forward run is ahead and inside 45 degrees",
			"gain %.1f angle %.0f" % [gain, angle])
	var line := PlayerAI.offside_line(GOAL, carrier, opponents)
	_check(not PlayerAI.is_offside(fwd, GOAL, line), "forward run stays onside")
	var short := TeamAI.support_spot(carrier, GOAL, Vector3(8, 0, 0), opponents, [fwd])
	_check(short != Vector3.INF and Vector2(short.x - fwd.x, short.z - fwd.z).length() >= 7.0, "short option does not take the runner's space")
	_check(Vector2(short.x, short.z).length() <= 22.5, "short option stays within 22 m")


func _test_defending() -> void:
	var ball := Vector3(5, 0, 20)
	var cov := TeamAI.cover_spot(ball, OWN)
	_check(absf(cov.distance_to(ball) - TeamAI.COVER_DEPTH) < 0.01 and cov.distance_to(OWN) < ball.distance_to(OWN),
			"cover defender stands 4 m goal-side of the ball")
	var low := TacticsPreset.new()
	low.pressing = 30
	var pos: Array[Vector3] = [Vector3(0, 0, 50), Vector3(0, 0, -5), Vector3(3, 0, -5), Vector3(-6, 0, -2)]
	var far_ball := Vector3(0, 0, -6)                       # far from the own goal: no danger-zone second man
	_check(TeamAI.pressers(pos, far_ball, "home", low).size() == 1, "low pressing: one presser")
	_check(TeamAI.pressers(pos, far_ball, "home", low, 0.0, true).size() == 2, "counter-press: a second man goes in")
	var ex := TeamAI.pressers(pos, far_ball, "home", low, 0.0, true, [2])
	_check(ex == [1, 3], "an exhausted player is not sent as the second presser (the next man is)", str(ex))
	# counter detection: we won the ball at z=20 (own half), attacking -Z
	var committed := [Vector3(0, 0, -50), Vector3(0, 0, -30), Vector3(5, 0, -10), Vector3(0, 0, 25), Vector3(10, 0, 30),
			Vector3(-10, 0, 28), Vector3(3, 0, 32), Vector3(-5, 0, 35), Vector3(8, 0, 40), Vector3(-8, 0, 22), Vector3(0, 0, 30)]
	_check(TeamAI.counter_on(Vector3(0, 0, 20), GOAL, committed), "opponents committed forward: counter")
	var settled := [Vector3(0, 0, -50)]
	for i in 10:
		settled.append(Vector3(i - 5, 0, -10 - i))
	_check(not TeamAI.counter_on(Vector3(0, 0, 20), GOAL, settled), "opponents set behind the ball: build up")
	_check(not TeamAI.counter_on(Vector3(0, 0, -30), GOAL, committed), "already near their goal: no counter mode")


func _test_keeper_positioning() -> void:
	var gz := 52.5
	var c := TeamGoalkeeper.guard_target(Vector3(0, 0, 20), gz, 1.0, 3.66, 4.0)
	_check(absf(c.x) < 0.01 and is_equal_approx(c.z, gz - 4.0), "central ball: keeper central, 4 m off the line", str(c))
	var wide := TeamGoalkeeper.guard_target(Vector3(15, 0, gz - 8.0), gz, 1.0, 3.66, 4.0)
	var old_x := clampf(15.0 * 0.22, -3.16, 3.16)
	_check(wide.x > old_x and wide.x <= 3.36 + 0.001, "wide close ball: keeper covers the near post (inside it)", "%.2f (old %.2f)" % [wide.x, old_x])
	var right := TeamGoalkeeper.guard_target(Vector3(-12, 0, gz - 20.0), gz, 1.0, 3.66, 4.0)
	_check(right.x < 0.0 and right.x > -3.37, "ball on the other side: keeper mirrors it")
	var north := TeamGoalkeeper.guard_target(Vector3(10, 0, -gz + 15.0), -gz, -1.0, 3.66, 4.0)
	_check(north.x > 0.0 and is_equal_approx(north.z, -gz + 4.0), "works for the other goal")
	var behind := TeamGoalkeeper.guard_target(Vector3(2, 0, gz - 1.0), gz, 1.0, 3.66, 4.0)
	_check(is_equal_approx(behind.x, 2.0), "ball between keeper and line: he mirrors it")


func _state_at(minute: float, home_goals: int, away_goals: int) -> MatchState:
	var st := MatchState.create(H, A, 10)
	st.kick_off()
	for i in home_goals:
		st.goal("home", "p")
		st.kick_off()
	for i in away_goals:
		st.goal("away", "p")
		st.kick_off()
	if minute > 45.0:
		st.tick(300.0)
		st.start_second_half()
		st.kick_off()
		st.tick((minute - 45.0) / 90.0 * 600.0)
	else:
		st.tick(minute / 90.0 * 600.0)
	return st


func _types(orders: Array) -> Array:
	return orders.map(func(o: Dictionary) -> String: return o["type"])


func _test_manager() -> void:
	var db: TeamDatabase = load("res://scripts/core/team_database.gd").new()
	db.reload()
	var sq := Squad.new(H)
	sq.auto_pick(db)
	var t := sq.get_tactics()
	var base_mentality := int(t.mentality)
	var base_pressing := t.pressing
	var mem := {}
	var losing := _state_at(72.0, 0, 1)
	losing.init_stamina(sq.starting + sq.bench)
	var o1 := ManagerAI.decide(losing, "home", sq, t, db, 1, mem)
	_check("mentality" in _types(o1), "losing late: the manager attacks")
	ManagerAI.apply(o1, "home", losing, sq, t, db)
	_check(mem.get("mode", "") == "chasing", "the manager remembers he is chasing")
	var heavy := _state_at(76.0, 0, 2)
	heavy.init_stamina(sq.starting + sq.bench)
	_check(not ("mentality" in _types(ManagerAI.decide(heavy, "home", sq, t, db, 1, mem))), "cooldown: no new tactic 4 minutes later")
	var level := _state_at(84.0, 1, 1)
	level.init_stamina(sq.starting + sq.bench)
	var o3 := ManagerAI.decide(level, "home", sq, t, db, 1, mem)
	ManagerAI.apply(o3, "home", level, sq, t, db)
	_check(int(t.mentality) == base_mentality and t.pressing == base_pressing and mem.get("mode", "") == "",
			"level again: back to the original plan", "%d/%d" % [t.mentality, t.pressing])
	# tactical substitution: chasing at 70 with a tiring forward
	var sq2 := Squad.new(H)
	sq2.auto_pick(db)
	var chase := _state_at(70.0, 0, 1)
	chase.init_stamina(sq2.starting + sq2.bench)
	var fwd_slot := -1
	for s in range(1, 11):
		if FormationData.slot_position(sq2.formation_id, s) in [PlayerData.Position.ST, PlayerData.Position.LW, PlayerData.Position.RW]:
			fwd_slot = s
	chase.stamina[sq2.starting[fwd_slot]] = 60.0
	var mem2 := {}
	var o4 := ManagerAI.decide(chase, "home", sq2, sq2.get_tactics(), db, 1, mem2)
	var tac := o4.filter(func(o: Dictionary) -> bool: return o["type"] == "substitute" and o.get("reason", "") == "tactical")
	_check(tac.size() == 1 and tac[0]["slot"] == fwd_slot, "chasing late: a tiring forward is replaced", str(o4))
	_check(ManagerAI.decide(chase, "home", sq2, sq2.get_tactics(), db, 1, mem2).filter(func(o: Dictionary) -> bool: return o.get("reason", "") == "tactical").is_empty(),
			"no second tactical substitution straight away")
	var no_mem := ManagerAI.decide(chase, "home", sq2, sq2.get_tactics(), db, 1)
	_check(no_mem.filter(func(o: Dictionary) -> bool: return o.get("reason", "") == "tactical").is_empty(), "without memory the old behaviour is kept")
	var easy := ManagerAI.decide(chase, "home", sq2, sq2.get_tactics(), db, 0, {})
	_check(easy.filter(func(o: Dictionary) -> bool: return o.get("reason", "") == "tactical").is_empty(), "easy manager makes no tactical substitutions")
	db.free()


func _test_difficulty() -> void:
	_check(AIDifficulty.support_players(0) < AIDifficulty.support_players(1) and AIDifficulty.support_players(1) < AIDifficulty.support_players(2),
			"harder AI finds more support options")
	_check(AIDifficulty.support_players(1) == MatchAIDriver.SUPPORT_PLAYERS, "normal keeps the measured 4 supporters")
