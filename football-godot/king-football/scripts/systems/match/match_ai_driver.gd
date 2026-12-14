class_name MatchAIDriver
extends RefCounted

## Turns the AI layers' decisions into intents (UX phase 5.4, split out of `MatchManager`): every tick each
## AI-controlled player gets a `PlayerAI.decide` command (on its think interval) built from the team's
## formation targets and pressing, and the command is applied to its `AIIntent` — movement, sprint,
## dribble and charged kicks (aim compensation, distance-based charge). Static: the state lives in the
## manager's entries.


static func update(m: MatchManager, delta: float) -> void:
	var owner := m._owner_entry()
	var owner_side: String = owner.get("side", "")
	_expire_incoming(m, owner)
	_track_transition(m, owner_side)
	_expire_set_piece(m)
	_scout(m, owner_side, delta)
	for side in ["home", "away"]:
		var other := "away" if side == "home" else "home"
		var data: Dictionary = m.sides[side]
		var tactics: TacticsPreset = data["tactics"]
		var mine := m._positions(side)
		var theirs := m._positions(other)
		# Nov 2026 (P0 fix): the SHAPE follows the side that last controlled the ball. `owner` is empty whenever the ball
		# is a few metres from every player — a pass in flight, a long dribble touch — which was ~70 % of the time; the
		# attacking side then dropped into its defensive block (and chased its own pass) at every pass, so its forwards
		# never got further than ~20 m short of the last defender: no runs in behind, no offsides, few chances.
		var has_ball_team: bool = owner_side == side or (owner_side == "" and m._possession_side == side)
		var frame := m.frame_side(side)
		var targets := TeamAI.formation_targets(frame, data["formation"], tactics, m.ball.global_position, has_ball_team)
		var context := TeamAI.match_context(m.state.display_minute(), m.state.goal_difference(side))
		var sp: Dictionary = m.set_piece
		var countering: bool = has_ball_team and m._clock < float(m.ai_counter_until[side])
		var counterpress: bool = not has_ball_team and m._clock < float(m.ai_counterpress_until[side])
		# Phase M4: only a side WITHOUT the ball sends players at it. Before, the closest team-mate of the carrier also
		# "chased" the ball and ran into his own carrier. A loose ball (no owner) is chased by both sides, except by the
		# side whose pass is on its way to a team-mate (the receiver goes for it).
		var pass_to_mate: bool = not m.incoming_pass.is_empty() and _side_of_player(m, str(m.incoming_pass.get("receiver_id", ""))) == side
		var chasers: Array[int] = []
		var cover := -1
		if owner_side != side and not (owner_side == "" and pass_to_mate):
			chasers = TeamAI.pressers(mine, m.ball.global_position, frame, tactics,
					AIDifficulty.press_distance_bonus(m.setup.difficulty), counterpress, _exhausted_slots(m, side))
			# Phase 2: outside a counter-press the second man gives supporting pressure goal-side instead of chasing
			# the same ball as the first (two players on one carrier left the space behind them open).
			if chasers.size() >= 2 and not counterpress:
				cover = chasers[1]
				chasers.resize(1)
		var markers: Dictionary = {}
		if not has_ball_team:
			# Nov 2026: a compact block that slides with the ball, a flat back line, man marking near the own goal
			TeamAI.defensive_shape(targets, data["formation"], frame, m.ball.global_position)
			# Phase 3: lean the block towards the flank the opponent keeps attacking down (observed, see `_scout`)
			var lean := TeamAI.flank_bias(m.ai_scout[side]) if m.setup.difficulty >= AIDifficulty.NORMAL else 0
			if lean != 0:
				for i in range(1, targets.size()):
					var t := targets[i]
					t.x = clampf(t.x + lean * TeamAI.FLANK_SHIFT * PitchSpace.side_sign(frame), -PitchSpace.HALF_WIDTH + 2.0, PitchSpace.HALF_WIDTH - 2.0)
					targets[i] = t
			var busy: Array[int] = chasers.duplicate()
			if cover >= 0:
				busy.append(cover)
			markers = TeamAI.marking_targets(mine, targets, theirs, frame, m.ball.global_position, busy)
			for s in markers:
				targets[s] = markers[s]
			if cover >= 0:
				targets[cover] = TeamAI.cover_spot(m.ball.global_position, PitchSpace.own_goal(frame))
		if not sp.is_empty() and sp["kind"] == "corner":
			_corner_targets(m, side, targets, sp, owner, frame, markers)
		_keeper_one_on_one(m, side, other, owner, frame)
		var goal_here := PitchSpace.opponent_goal(frame)
		if not has_ball_team and m._possession_side != side:
			for e in m.entries[side]:
				e.erase("early_run")             # a run in behind ends when the other side has the ball (not while a pass is in the air)
		if has_ball_team:
			var line := PlayerAI.offside_line(goal_here, m.ball.global_position, theirs)
			# Phase 3: protecting a lead late, the forwards stop gambling on runs in behind; chasing, they go more often
			var early: Array = [] if float(context["caution"]) > 0.5 \
					else _early_runners(m, side, targets, goal_here, line, delta, 1.0 + float(context["urgency"]))
			_hold_the_line(targets, goal_here, line, early)
		var supporters: Dictionary = {}
		if has_ball_team and not (not sp.is_empty() and sp["kind"] == "corner" and sp["side"] == side):
			var short := SHORT_SUPPORT
			if countering or float(context["urgency"]) > 0.5:
				short = 1                                # more men ahead of the ball
			elif float(context["caution"]) > 0.5:
				short = 5                                # every supporter a safe option to keep it
			supporters = _support_spots(m, side, owner, targets, theirs, frame, short)
		var aerial := _aerial_players(m, side)
		for e in m.entries[side]:
			var ai: AIIntent = e["ai"]
			if ai == null:
				continue                         # human controlled
			ai.begin_tick()
			if e.has("hdr_release"):
				ai.release(e["hdr_release"])
				e.erase("hdr_release")
			e["skill_cd"] = float(e.get("skill_cd", 0.0)) - delta
			e["shield_left"] = float(e.get("shield_left", 0.0)) - delta
			e["think"] -= delta
			if e["think"] <= 0.0:
				e["think"] = MatchManager.THINK_INTERVAL[clampi(m.setup.difficulty, 0, 2)]
				var slot: int = e["slot"]
				var pos: Vector3 = (e["node"] as Node3D).global_position
				var is_owner: bool = not owner.is_empty() and owner["player_id"] == e["player_id"]
				var team_mates: Array[Vector3] = []
				for i in mine.size():
					if i != slot:
						team_mates.append(mine[i])
				e["cmd"] = PlayerAI.decide({
					"pos": pos, "ball": m.ball.global_position, "has_ball": is_owner,
					"is_chaser": (slot in chasers) and not is_owner,
					"target": targets[slot], "goal": PitchSpace.opponent_goal(frame),
					"own_goal": PitchSpace.own_goal(frame), "teammates": team_mates,
					"opponents": theirs, "is_keeper": slot == 0,
					"difficulty": m.setup.difficulty, "attributes": e["mods"],
					"profile": AIDifficulty.apply(tactics.pass_profile(), m.setup.difficulty),
					"shoot_range": tactics.shoot_range() + AIDifficulty.shoot_range_bonus(m.setup.difficulty) + URGENCY_RANGE * float(context["urgency"]),
					"opp_keeper": theirs[0] if not theirs.is_empty() else Vector3.INF, "time": m._clock, "slot": slot,
					"offside_mistake": m._rng.randf() < OFFSIDE_MISTAKE, "counter": countering,
					"urgency": context["urgency"], "caution": context["caution"],
					"set_piece": str(sp["kind"]) if is_owner and not sp.is_empty() and sp["side"] == side and not sp.get("decided", false) else "",
					"set_piece_age": m._clock - float(sp.get("t", m._clock))})
				if is_owner and e["cmd"].has("set_piece"):
					m.set_piece["decided"] = true
					_count(m, str(e["cmd"]["set_piece"]))
				e["intent"] = intent_name(slot == 0, is_owner, (slot in chasers) and not is_owner, has_ball_team, e["cmd"])
				if markers.has(slot) and not is_owner and not (slot in chasers):
					e["intent"] = "MARK"
				if slot == cover:
					e["intent"] = "COVER"
				elif counterpress and slot in chasers and not is_owner:
					e["intent"] = "COUNTER_PRESS"
				if countering and is_owner:
					e["intent"] = "COUNTER_" + str(e["intent"])
				if float(e.get("early_run", 0.0)) > 0.0 and not is_owner and e["cmd"]["action"] == &"":
					e["cmd"]["sprint"] = true          # a run in behind is a sprint
				if is_owner and m.advanced != null and m.set_piece.get("side", "") != side:
					_advanced_carrier(m, e, pos, theirs, frame)
				if supporters.has(slot) and e["cmd"]["action"] == &"":
					var spot: Vector3 = supporters[slot]
					var to_spot := Vector3(spot.x - pos.x, 0.0, spot.z - pos.z)
					e["cmd"]["move"] = to_spot.normalized() * clampf(to_spot.length() / 4.0, 0.0, 1.0) if to_spot.length() > 0.8 \
							else PlayerAI.shape_shuffle(pos, m.ball.global_position, spot, m._clock, slot)
					e["cmd"]["sprint"] = to_spot.length() > 10.0
					e["intent"] = "SUPPORT_RUN"
			if not m.incoming_pass.is_empty() and m.incoming_pass["receiver_id"] == e["player_id"] and e["charging"] == &"" \
					and not e["cmd"].is_empty():
				var rc: Dictionary = (e["cmd"] as Dictionary).duplicate()
				rc["move"] = receive_move((e["node"] as Node3D).global_position, m.ball.global_position, m.ball.linear_velocity)
				rc["sprint"] = (rc["move"] as Vector3).length() > 0.95
				rc["action"] = &""
				e["cmd"] = rc
				e["intent"] = "RECEIVE"
			if m.advanced != null and not e["cmd"].is_empty() and not owner.is_empty() and owner["player_id"] != e["player_id"]:
				m.advanced.steer_defender(e, (owner["node"] as Node3D).global_position)
			_apply_cmd(m, e, ai)
			if aerial.has(e["player_id"]):
				_aerial_step(m, e, ai, frame, mine)


static func _side_of_player(m: MatchManager, player_id: String) -> String:
	for side in m.entries:
		for e in m.entries[side]:
			if e["player_id"] == player_id:
				return side
	return ""


## Phase M4: share of pass decisions that do not see an offside team-mate (the odd mistake: offsides still happen).
const OFFSIDE_MISTAKE := 0.12


## Phase M4: with the ball the forwards' targets stay level with the offside line (0.6 m onside) — they used to run
## beyond the last defender and 9-14 offsides were called in every 5-minute match.
## Phase 1: a forward on an early run (`early` slots, see `_early_runners`) goes EARLY_RUN_DEPTH beyond the line
## instead. Holding everyone onside all the time gave 0 offsides in every match (the 12 % pass mistakes never had an
## offside man to find).
static func _hold_the_line(targets: Array[Vector3], goal: Vector3, line: float, early: Array = []) -> void:
	for i in targets.size():
		if i == 0:
			continue
		var t := targets[i]
		if i in early:
			t.z = goal.z - signf(goal.z) * maxf(line - EARLY_RUN_DEPTH, 1.0)
			targets[i] = t
		elif absf(goal.z - t.z) < line + 0.6 and absf(goal.z - t.z) < PitchSpace.HALF_LENGTH:
			t.z = goal.z - signf(goal.z) * (line + 0.6)
			targets[i] = t


## Phase 1: the forwards of the side in possession (targets held at the offside line) now and then start their run
## in behind too early — EARLY_RUN_RATE runs per second per forward, each EARLY_RUN_TIME s long. Drawn from the match
## RNG (deterministic per seed); kept in the entries ("early_run" = seconds left). Returns the running slots.
## Nov 2026 (P0 fix): a run only starts when the player HIMSELF is within EARLY_RUN_START m of the line. The start
## test used to read his target, which `_hold_the_line` always puts at the line, so runs started 8-32 m behind the
## last defender, ended after 1.2 s far short of it, and not one player was ever offside (0 offsides in every match).
## The runner sprints and is not pulled back by a support spot (see `_support_spots`).
const EARLY_RUN_RATE := 0.08
const EARLY_RUN_TIME := 1.6
const EARLY_RUN_DEPTH := 2.5
const EARLY_RUN_START := 5.0


static func _early_runners(m: MatchManager, side: String, targets: Array[Vector3], goal: Vector3, line: float, delta: float, rate_factor := 1.0) -> Array:
	var out := []
	for e in m.entries[side]:
		var slot: int = e["slot"]
		if slot == 0 or e["ai"] == null or slot >= targets.size():
			continue
		var left: float = e.get("early_run", 0.0)
		if left > 0.0:
			e["early_run"] = left - delta
			out.append(slot)
			continue
		var depth := absf(goal.z - (e["node"] as Node3D).global_position.z)
		if depth > line and depth < line + EARLY_RUN_START and depth < PitchSpace.HALF_LENGTH and m._rng.randf() < EARLY_RUN_RATE * rate_factor * delta:
			e["early_run"] = EARLY_RUN_TIME
			out.append(slot)
	return out


## Phase M4: the SUPPORT_PLAYERS outfielders of the side in possession closest to the ball (not the carrier, not the
## keeper) each get an open spot to offer a pass ({slot: Vector3}); the rest keep the shape.
## Phase 2 roles: the SHORT_SUPPORT nearest offer the safe short option, the others make a forward run (between the
## lines / in behind, onside: `TeamAI.support_spot(..., forward = true)`). On a counter only one stays short.
## How many supporters a team finds is a decision-quality matter: `AIDifficulty.support_players`.
const SUPPORT_PLAYERS := 4
const SHORT_SUPPORT := 3            # was 2: two forward runners left the carrier short of options (passes 120+ -> 104)


static func _support_spots(m: MatchManager, side: String, owner: Dictionary, targets: Array[Vector3], theirs: Array[Vector3], frame: String,
		short := SHORT_SUPPORT) -> Dictionary:
	var out := {}
	if owner.is_empty():
		return out
	var carrier := (owner["node"] as Node3D).global_position
	var goal := PitchSpace.opponent_goal(frame)
	var cands: Array = []
	for e in m.entries[side]:
		if e == owner or int(e["slot"]) == 0 or e["ai"] == null or float(e.get("early_run", 0.0)) > 0.0:
			continue
		# Nov 2026 (P0 fix): the strikers stay on the last line and are not called back to support the carrier.
		# Measured before: every forward spent its possession time on support spots 11-22 m from the ball, the most
		# advanced attacker stood ~21 m behind the second-last defender, nobody was ever offside and the carrier
		# had no one to play in behind.
		if FormationData.slot_position(m.sides[side]["formation"], int(e["slot"])) == PlayerData.Position.ST:
			continue
		var p := (e["node"] as Node3D).global_position
		cands.append([Vector2(p.x - carrier.x, p.z - carrier.z).length(), int(e["slot"]), e])
	cands.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])
	var taken: Array = []
	var i := 0
	for c in cands.slice(0, AIDifficulty.support_players(m.setup.difficulty)):
		var slot: int = c[1]
		var e: Dictionary = c[2]
		var forward := i >= short
		i += 1
		# Phase 3: a supporter keeps his spot for SUPPORT_HOLD s while it is still good (no target switching every tick)
		var spot: Vector3 = e.get("sup_spot", Vector3.INF)
		if not (m._clock < float(e.get("sup_until", -1.0)) and support_still_good(spot, carrier, goal, theirs, taken)):
			spot = TeamAI.support_spot(carrier, goal, targets[slot], theirs, taken, forward)
			if spot == Vector3.INF and forward:
				spot = TeamAI.support_spot(carrier, goal, targets[slot], theirs, taken)     # nothing open ahead: a short option
			e["sup_spot"] = spot
			e["sup_until"] = m._clock + SUPPORT_HOLD
		if spot != Vector3.INF:
			out[slot] = spot
			taken.append(spot)
	return out


## Phase 3: a held support spot is dropped once the lane from the carrier closes, it falls offside, another supporter
## stands within 7 m, or it is no longer 6-30 m from the carrier.
const SUPPORT_HOLD := 1.5


static func support_still_good(spot: Vector3, carrier: Vector3, goal: Vector3, theirs: Array, taken: Array) -> bool:
	if spot == Vector3.INF:
		return false
	var d := Vector2(spot.x - carrier.x, spot.z - carrier.z).length()
	if d < 6.0 or d > 30.0 or not PlayerAI.pass_lane_open(carrier, spot, theirs):
		return false
	if theirs.size() >= 2 and PlayerAI.is_offside(spot, goal, PlayerAI.offside_line(goal, carrier, theirs) + 0.5):
		return false
	for t: Vector3 in taken:
		if Vector2(t.x - spot.x, t.z - spot.z).length() < 7.0:
			return false
	return true


## Phase 3 set pieces: the restart stays "on" until the AI taker decided and the ball has travelled SET_PIECE_FLIGHT s
## after leaving the spot (the corner runners stay in the box for the delivery), or SET_PIECE_MAX s at most.
const SET_PIECE_FLIGHT := 2.5
const SET_PIECE_MAX := 12.0
## Metres of extra shooting range when chasing the game (`TeamAI.match_context` urgency 1).
const URGENCY_RANGE := 4.0


static func _expire_set_piece(m: MatchManager) -> void:
	var sp: Dictionary = m.set_piece
	if sp.is_empty():
		return
	if m._clock - float(sp["t"]) > SET_PIECE_MAX:
		m.set_piece = {}
		return
	var spot: Vector3 = sp["spot"]
	if not sp.has("kicked_at"):
		if Vector2(m.ball.global_position.x - spot.x, m.ball.global_position.z - spot.z).length() > 3.0:
			sp["kicked_at"] = m._clock
	elif m._clock - float(sp["kicked_at"]) > SET_PIECE_FLIGHT:
		m.set_piece = {}


## Attacking corner: the best headers (height and jumping) go to near post / far post / penalty spot, the next to the
## edge of the box; the full-backs and the keeper stay. Defending corner: the outfielder nearest the near post guards it
## (markers keep their men).
static func _corner_targets(m: MatchManager, side: String, targets: Array[Vector3], sp: Dictionary, owner: Dictionary,
		frame: String, markers: Dictionary) -> void:
	var spot: Vector3 = sp["spot"]
	var side_x := signf(spot.x)
	if sp["side"] == side:
		var aerial := {}
		var cands := []
		for e in m.entries[side]:
			var slot: int = e["slot"]
			if slot == 0 or e == owner or FormationData.slot_position(m.sides[side]["formation"], slot) in [PlayerData.Position.LB, PlayerData.Position.RB]:
				continue
			var mods: AttributeModifiers = e["mods"]
			aerial[slot] = (mods.height_m() * 2.0 + mods.detail("jumping")) if mods != null else 0.0
			cands.append(slot)
		var plan := TeamAI.assign_corner(TeamAI.corner_attack_spots(PitchSpace.opponent_goal(frame), side_x), aerial, cands)
		for s in plan:
			targets[s] = plan[s]
		return
	var post := TeamAI.corner_near_post(PitchSpace.own_goal(frame), side_x)
	var best := -1
	var best_d := INF
	for i in range(1, targets.size()):
		if markers.has(i):
			continue
		var d := Vector2(targets[i].x - post.x, targets[i].z - post.z).length()
		if d < best_d:
			best_d = d
			best = i
	if best >= 0:
		targets[best] = post


## Phase 3 opponent analysis: once a second, while the OTHER side has the ball in `side`'s half, `side` notes the flank
## (in its own frame, so the count survives the change of ends). Read by `TeamAI.flank_bias`.
static func _scout(m: MatchManager, owner_side: String, delta: float) -> void:
	m._scout_timer += delta
	if m._scout_timer < 1.0 or owner_side == "":
		return
	m._scout_timer = 0.0
	var defending := "away" if owner_side == "home" else "home"
	var frame := m.frame_side(defending)
	if PitchSpace.progress_of(m.ball.global_position, frame) > 0.5:
		return                                       # the ball is in their half
	var f := TeamAI.flank_of(m.ball.global_position.x * PitchSpace.side_sign(frame))
	var counts: Dictionary = m.ai_scout[defending]
	counts[f] = int(counts.get(f, 0)) + 1


## AI decision counters for the quality probe (`MatchManager.ai_events`).
static func _count(m: MatchManager, key: String) -> void:
	m.ai_events[key] = int(m.ai_events.get(key, 0)) + 1


## Phase 2 transitions. When the ball changes team (a loose ball keeps the last owner), the winners counter-attack
## for COUNTER_TIME s if `TeamAI.counter_on` sees space, and the losers counter-press for COUNTERPRESS_TIME s.
## Easy teams do neither (less advanced tactical reading).
const COUNTER_TIME := 6.0
const COUNTERPRESS_TIME := 3.0


static func _track_transition(m: MatchManager, owner_side: String) -> void:
	if owner_side == "" or owner_side == m.ai_last_owner_side:
		return
	var lost := m.ai_last_owner_side
	m.ai_last_owner_side = owner_side
	m.ai_counter_until[owner_side] = -1.0
	if lost == "" or m.setup.difficulty <= AIDifficulty.EASY or m.state.phase != MatchState.Phase.PLAYING:
		return                                       # kick-off / restart, or an easy team
	m.ai_counterpress_until[lost] = m._clock + COUNTERPRESS_TIME
	m.ai_counterpress_until[owner_side] = -1.0
	var goal := PitchSpace.opponent_goal(m.frame_side(owner_side))
	if TeamAI.counter_on(m.ball.global_position, goal, m._positions(lost)):
		m.ai_counter_until[owner_side] = m._clock + COUNTER_TIME
		_count(m, "counter")


## Slots of `side` whose stamina is below EXHAUSTED: they are not sent as the second presser.
const EXHAUSTED := 30.0


static func _exhausted_slots(m: MatchManager, side: String) -> Array:
	var out := []
	for e in m.entries[side]:
		if float(m.state.stamina.get(e["player_id"], 100.0)) < EXHAUSTED:
			out.append(int(e["slot"]))
	return out


## Phase 2: tells the defending keeper (`TeamGoalkeeper.one_on_one`) when an opponent carries the ball at his goal
## (inside ONE_ON_ONE_RANGE m) with no outfield defender goal-side of the ball within 2.5 m of the line ball-goal.
const ONE_ON_ONE_RANGE := 18.0


static func _keeper_one_on_one(m: MatchManager, side: String, other: String, owner: Dictionary, frame: String) -> void:
	var keeper: TeamGoalkeeper = null
	for e in m.entries[side]:
		if int(e["slot"]) == 0 and e["node"] is TeamGoalkeeper:
			keeper = e["node"]
	if keeper == null:
		return
	keeper.one_on_one = false
	if owner.is_empty() or owner["side"] != other:
		return
	var own := PitchSpace.own_goal(frame)
	var ball := m.ball.global_position
	var dist := Vector2(own.x - ball.x, own.z - ball.z).length()
	if dist > ONE_ON_ONE_RANGE:
		return
	var dir := Vector3(own.x - ball.x, 0.0, own.z - ball.z).normalized()
	for e in m.entries[side]:
		if int(e["slot"]) == 0:
			continue
		var rel := (e["node"] as Node3D).global_position - ball
		rel.y = 0.0
		var along := rel.dot(dir)
		if along > 0.0 and along < dist and absf(rel.x * dir.z - rel.z * dir.x) < 2.5:
			return                                   # a defender is in the way
	keeper.one_on_one = true


## Readable name of what an AI player is doing (debug view F9, bug reports F8).
static func intent_name(keeper: bool, owner: bool, chaser: bool, team_has_ball: bool, cmd: Dictionary) -> String:
	if keeper:
		return "KEEPER"
	if owner:
		match cmd.get("action", &""):
			&"shoot": return "SHOOT"
			&"pass": return "PASS"
			&"lob_pass": return "CROSS"
		return "CARRY"
	if chaser:
		return "CLOSE_DOWN"
	if team_has_ball:
		return "SUPPORT"
	return "HOLD_SHAPE" if (cmd.get("move", Vector3.ZERO) as Vector3).length() < 0.05 else "MARK_SHAPE"


static func _apply_cmd(m: MatchManager, e: Dictionary, ai: AIIntent) -> void:
	var cmd: Dictionary = e["cmd"]
	if cmd.is_empty():
		return
	var charging: bool = e["charging"] != &""
	if charging:
		# Phase M1: while the kick charges the player keeps the ball at his foot (he follows it at its own pace instead of
		# planting while a dribbled ball rolls out of reach and cancels the kick) and the aim tracks the receiver.
		ai.set_move_world(_follow_ball(m, e))
		ai.release(&"sprint")
		ai.set_aim_world(_kick_aim(e, e["charging"], _aim_direction(m, e)))
	else:
		ai.set_aim_world(Vector3.ZERO)
		ai.kick_power = 0.0
		ai.set_move_world(cmd["move"])
		# Phase 2: shielding (held while the command says so) and a skill move (asked for once)
		if cmd.get("shield", false):
			ai.press(&"shield")
		else:
			ai.release(&"shield")
		if cmd.has("skill"):
			var sk: Dictionary = cmd["skill"]
			ai.skill_request = sk["id"]
			ai.skill_side = float(sk["side"])
			cmd.erase("skill")
		if cmd["sprint"]:
			ai.press(&"sprint")
		else:
			ai.release(&"sprint")
	var action: StringName = cmd["action"]
	if charging:
		if m._clock >= e["release_at"]:
			var rec: Dictionary = e.get("kick_receiver", {})
			if e["charging"] != &"shoot" and not rec.is_empty():
				m.incoming_pass = {"receiver_id": rec["player_id"], "passer_id": e["player_id"], "t": m._clock}
			ai.release(e["charging"])
			e["charging"] = &""
			e["cmd"] = {}
	elif action != &"" and _can_start_kick(e, action):
		ai.release(&"dribble")
		e["kick_target"] = cmd.get("target_pos", Vector3.INF)
		e["kick_point"] = cmd.get("target_pos", (e["node"] as Node3D).global_position + (cmd["move"] as Vector3) * maxf(float(cmd.get("kick_dist", 10.0)), 1.0))
		e["kick_receiver"] = _receiver_at(m, e, e["kick_point"]) if action != &"shoot" else {}
		e["charging"] = action
		ai.release(&"shield")
		ai.shot_technique = cmd.get("technique", ShotTechnique.NORMAL) if action == &"shoot" else &""
		ai.set_aim_world(_kick_aim(e, action, _aim_direction(m, e)))       # the aim is read from this aim on the release frame
		ai.press(action)
		ai.kick_power = _power_for(e, action, float(cmd.get("kick_dist", -1.0)))
		e["release_at"] = m._clock + (0.03 if ai.kick_power > 0.0 else _charge_for(e, action, float(cmd.get("kick_dist", -1.0))))
	else:
		var carrying: bool = cmd["move"] != Vector3.ZERO and m._owner_entry().get("player_id", "") == e["player_id"]
		if carrying:
			ai.press(&"dribble")
		else:
			ai.release(&"dribble")


## The pass in flight is over once somebody other than the passer has the ball, play stopped, or after 3.5 s.
static func _expire_incoming(m: MatchManager, owner: Dictionary) -> void:
	var inc: Dictionary = m.incoming_pass
	if inc.is_empty():
		return
	if m.state.phase != MatchState.Phase.PLAYING or m._clock - float(inc["t"]) > 3.5 \
			or (not owner.is_empty() and owner["player_id"] != inc["passer_id"] and m._clock - float(inc["t"]) > 0.1):
		m.incoming_pass = {}


## Phase M1 reception: the intended receiver attacks the ball's path — he runs to the point of the ball's line closest
## to him (the interception point), slows down as he gets there and then steps towards the ball to meet it. A slow or
## passed ball is simply collected.
static func receive_move(pos: Vector3, ball: Vector3, ball_vel: Vector3) -> Vector3:
	var v := Vector3(ball_vel.x, 0.0, ball_vel.z)
	var to_ball := Vector3(ball.x - pos.x, 0.0, ball.z - pos.z)
	if v.length() < 2.0:
		return to_ball.normalized() if to_ball.length() > 0.3 else Vector3.ZERO
	var dir := v.normalized()
	var along := (pos - ball).dot(dir)
	if along <= 0.5:
		return to_ball.normalized()                # the ball is level or past: chase it
	var spot := ball + dir * along
	var to_spot := Vector3(spot.x - pos.x, 0.0, spot.z - pos.z)
	if to_spot.length() > 0.4:
		return to_spot.normalized() * clampf(to_spot.length() / 2.5, 0.35, 1.0)
	return to_ball.normalized() * 0.3                # on the line: meet the ball


## Move vector that keeps the charging player on the ball: towards it, at most as fast as needed to stay with it.
static func _follow_ball(m: MatchManager, e: Dictionary) -> Vector3:
	var pos := (e["node"] as Node3D).global_position
	var rel := Vector3(m.ball.global_position.x - pos.x, 0.0, m.ball.global_position.z - pos.z)
	if rel.length() < 0.45:
		return Vector3.ZERO
	var node := e["node"] as PlayerController
	var top := node.config.normal_speed if node != null else 5.0
	var ball_speed := Vector2(m.ball.linear_velocity.x, m.ball.linear_velocity.z).length()
	return rel.normalized() * clampf((ball_speed + rel.length()) / maxf(top, 0.1), 0.25, 1.0)


## The team-mate the kick is meant for (closest to the point it was aimed at, within 6 m: a through ball is played up
## to 4.5 m into the receiver's run), or {}.
static func _receiver_at(m: MatchManager, e: Dictionary, point: Vector3) -> Dictionary:
	var best: Dictionary = {}
	var best_d := 6.0
	for o in m.entries[e["side"]]:
		if o == e:
			continue
		var p := (o["node"] as Node3D).global_position
		var d := Vector2(p.x - point.x, p.z - point.z).length()
		if d < best_d:
			best_d = d
			best = o
	return best


## Ground direction from the ball to where the kick must go now: the receiver's current position plus his run during
## the ball's flight (lead), else the point chosen when the kick started.
static func _aim_direction(m: MatchManager, e: Dictionary) -> Vector3:
	var point: Vector3 = e.get("kick_point", Vector3.INF)
	var rec: Dictionary = e.get("kick_receiver", {})
	if not rec.is_empty() and is_instance_valid(rec["node"]):
		var rn := rec["node"] as CharacterBody3D
		var offset: Vector3 = point - rn.global_position if point != Vector3.INF else Vector3.ZERO
		offset.y = 0.0
		point = rn.global_position + offset.limit_length(4.5)
		var dist := Vector2(point.x - m.ball.global_position.x, point.z - m.ball.global_position.z).length()
		var flight := dist / maxf(pass_power_for(dist) * 0.85, 1.0)
		var run := Vector3(rn.velocity.x, 0.0, rn.velocity.z) * flight
		point += run.limit_length(6.0)
	if point == Vector3.INF:
		return Vector3.ZERO
	var d := Vector3(point.x - m.ball.global_position.x, 0.0, point.z - m.ball.global_position.z)
	return d.normalized() if d.length() > 0.05 else Vector3.ZERO


## Ground-pass speed (m/s off the foot) for a pass of `dist` metres. A rolling ball loses about 0.22 m/s per metre
## (measured, `tools/exp/roll.tscn`), so this arrives at about 5.5 m/s whatever the length.
static func pass_power_for(dist: float) -> float:
	return clampf(5.5 + dist * 0.22, 6.0, 16.0)


## The AI only starts a kick when the ball is really within reach (`FootballActions` ignores the press otherwise, and the
## charge would be wasted while the player runs on).
static func _can_start_kick(e: Dictionary, action: StringName) -> bool:
	var acts := e["actions"] as FootballActions
	var key: StringName = &"lob" if action == &"lob_pass" else action      # the availability map names the lob "lob"
	return acts == null or bool(acts.get_action_availability().get(key, false))


## Aim that cancels the kick systems' bend towards the ball's side (see `PlayerAI.compensated_aim`), so the ball goes where the AI wants.
static func _kick_aim(e: Dictionary, action: StringName, wanted: Vector3) -> Vector3:
	if wanted == Vector3.ZERO:
		return Vector3.ZERO
	var acts := e["actions"] as FootballActions
	if acts == null or acts.config == null or acts.ball_detector == null:
		return wanted
	var a: float = acts.config.shoot_direction_adjustment
	if action == &"pass":
		a = acts.config.pass_direction_adjustment
	elif action == &"lob_pass":
		a = acts.config.lob_direction_adjustment
	var aim := PlayerAI.compensated_aim(wanted, acts.ball_detector.get_direction_to_ball(), a)
	return aim if aim != Vector3.ZERO else wanted


## The power the AI kicks a pass / lob with (m/s, 0 = charge it): fitted to the distance so the ball arrives at a
## controllable pace. Shots keep their charge (power from the charge curve).
static func _power_for(e: Dictionary, action: StringName, dist: float) -> float:
	var acts := e["actions"] as FootballActions
	if acts == null or acts.config == null or dist < 0.0:
		return 0.0
	var cfg := acts.config
	match action:
		&"pass":
			return clampf(pass_power_for(dist), cfg.min_pass_power, cfg.max_pass_power)
		&"lob_pass":
			return clampf(3.0 + dist * 0.32, cfg.min_lob_power, cfg.max_lob_power)
	return 0.0


## How long the AI holds a kick button: passes (up to 60 % charge) and lobs are charged for the distance to the target (a
## long ball needs more power); shots use the short fixed charge. Without a distance the fixed CHARGE_TIME is used.
static func _charge_for(e: Dictionary, action: StringName, dist: float) -> float:
	var acts := e["actions"] as FootballActions
	if acts == null or acts.config == null or dist < 0.0:
		return float(MatchManager.CHARGE_TIME.get(action, 0.2))
	var cfg := acts.config
	var want := 0.0
	var lo := cfg.default_pass_power
	var hi := cfg.max_pass_power
	match action:
		&"pass":
			want = pass_power_for(dist)
		&"lob_pass":
			want = 3.0 + dist * 0.32
			lo = cfg.default_lob_power
			hi = cfg.max_lob_power
		_:                                # shots keep the short fixed charge: a long wind-up gets blocked (measured)
			return float(MatchManager.CHARGE_TIME.get(action, 0.2))
	# `KickPowerController` gives the default power for a tap and ramps from the default to the maximum while held.
	if want <= lo:
		return 0.03
	var ratio := clampf(inverse_lerp(lo, hi, want), 0.0, 1.0)
	return cfg.quick_tap_threshold + 0.02 + ratio * cfg.charge_time


# --- Phase 2 advanced mechanics ----------------------------------------------------------------------------------

## The carrier's advanced options on top of `PlayerAI.decide`: the technique of a shot, shielding when closely pressed
## with nothing on, or a skill move at a defender in front (see `AdvancedAI`). Rolls from the advanced RNG.
static func _advanced_carrier(m: MatchManager, e: Dictionary, pos: Vector3, theirs: Array[Vector3], frame: String) -> void:
	var cmd: Dictionary = e["cmd"]
	var acts := e["actions"] as FootballActions
	if acts == null or cmd.is_empty():
		return
	var r := m.advanced.rng
	var goal := PitchSpace.opponent_goal(frame)
	var near := INF
	for i in theirs.size():
		near = minf(near, Vector2(theirs[i].x - pos.x, theirs[i].z - pos.z).length())
	var to_goal := Vector2(goal.x - pos.x, goal.z - pos.z).length()
	var final_third := to_goal <= PlayerAI.FINAL_THIRD
	var mods: AttributeModifiers = e["mods"]
	var funnel: Dictionary = m.advanced.stats["carrier"]
	funnel[cmd["action"]] = int(funnel.get(cmd["action"], 0)) + 1
	# A pressed carrier the base AI would make pass may take his man on instead (a skilled one more often, never
	# in his own half) - before this the carrier passed in nearly every situation where a skill move applies.
	if cmd["action"] == &"pass" and float(e.get("skill_cd", 0.0)) <= 0.0 \
			and AdvancedAI.take_on(near, mods, m.setup.difficulty, PitchSpace.progress_of(pos, frame), r.randf()):
		cmd["action"] = &""
		cmd["move"] = Vector3(goal.x - pos.x, 0.0, goal.z - pos.z).normalized()
		cmd["sprint"] = false
		cmd.erase("target_pos")
		e["take_on"] = true
		m.advanced.stats["take_on"] += 1
	match cmd["action"]:
		&"shoot":
			cmd["technique"] = AdvancedAI.technique_for(pos, goal, theirs[0] if not theirs.is_empty() else Vector3.INF, mods,
					near < 2.0, m.setup.difficulty, r.randf())
		&"":
			if float(e.get("shield_left", 0.0)) > 0.0 and near <= 1.8:
				cmd["shield"] = true
				e["intent"] = "SHIELD"
				return
			var near_line := absf(pos.x) > PitchSpace.HALF_WIDTH - 4.0
			var strength := mods.detail("strength") if mods != null else 0.5
			if AdvancedAI.should_shield(near, false, strength, near_line, final_third, r.randf()):
				cmd["shield"] = true
				e["shield_left"] = 1.2
				e["intent"] = "SHIELD"
				return
			if float(e.get("skill_cd", 0.0)) > 0.0:
				return
			var node := e["node"] as PlayerController
			var facing := Vector3(node.velocity.x, 0.0, node.velocity.z)
			if facing.length() <= 0.5:
				facing = -node.global_transform.basis.z
			facing.y = 0.0
			var choice := AdvancedAI.skill_choice({"pos": pos, "facing": facing.normalized(), "goal": goal,
					"opponents": theirs, "mods": mods, "difficulty": m.setup.difficulty, "speed": node.get_current_speed(),
					"rolls": [r.randf(), r.randf(), r.randf()], "dt": MatchManager.THINK_INTERVAL[clampi(m.setup.difficulty, 0, 2)],
					"in_box": to_goal < 18.0 and absf(pos.x - goal.x) < 20.0, "force": e.get("take_on", false)})
			e.erase("take_on")
			if not choice.is_empty():
				m.advanced.stats["skill_choice"] += 1
				cmd["skill"] = choice
				e["skill_cd"] = AdvancedAI.SKILL_COOLDOWN
				e["intent"] = "SKILL_MOVE"


## The (at most 2) AI outfield players of `side` nearest to where an airborne ball comes down to head height, within
## 12 m: {player_id: spot}. Empty when the ball is not in the air.
static func _aerial_players(m: MatchManager, side: String) -> Dictionary:
	var out := {}
	if m.advanced == null:
		return out
	var spot := AdvancedAI.aerial_spot(m.ball.global_position, m.ball.linear_velocity)
	if spot == Vector3.INF:
		return out
	var cands: Array = []
	for e in m.entries[side]:
		if int(e["slot"]) == 0 or e["ai"] == null:
			continue
		var p := (e["node"] as Node3D).global_position
		var d := Vector2(p.x - spot.x, p.z - spot.z).length()
		if d <= 12.0:
			cands.append([d, e["player_id"]])
	cands.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])
	for c in cands.slice(0, 2):
		out[c[1]] = spot
	return out


## An AI player going for an aerial ball: runs to the spot, and heads it (shot / pass / clearance) when the header
## window opens, pressing the same buttons a human would.
static func _aerial_step(m: MatchManager, e: Dictionary, ai: AIIntent, frame: String, mine: Array[Vector3]) -> void:
	var acts := e["actions"] as FootballActions
	if acts == null:
		return
	var node := e["node"] as Node3D
	var pos := node.global_position
	m.advanced.stats["aerial_ticks"] += 1
	var spot := AdvancedAI.aerial_spot(m.ball.global_position, m.ball.linear_velocity)
	if spot != Vector3.INF and not acts.header.has_request():
		var to := Vector3(spot.x - pos.x, 0.0, spot.z - pos.z)
		ai.set_move_world(to.normalized() * clampf(to.length() / 2.0, 0.0, 1.0) if to.length() > 0.25 else Vector3.ZERO)
		if to.length() > 4.0:
			ai.press(&"sprint")
		e["intent"] = "AERIAL"
	if not acts.header.window_open() or acts.header.has_request():
		return
	m.advanced.stats["aerial_windows"] += 1
	var goal := PitchSpace.opponent_goal(frame)
	var own := PitchSpace.own_goal(frame)
	var kind := AdvancedAI.header_kind(pos, goal, own)
	var target := Vector3.INF
	match kind:
		HeaderSystem.SHOT:
			var keeper := Vector3.INF
			var other := "away" if e["side"] == "home" else "home"
			if not m.entries[other].is_empty():
				keeper = (m.entries[other][0]["node"] as Node3D).global_position
			target = PlayerAI.shot_target(goal, keeper)
		HeaderSystem.PASS:
			var best_d := INF
			for t: Vector3 in mine:
				var d := Vector2(t.x - pos.x, t.z - pos.z).length()
				var gain := Vector2(goal.x - pos.x, goal.z - pos.z).length() - Vector2(goal.x - t.x, goal.z - t.z).length()
				if d > 4.0 and d < 22.0 and gain > -4.0 and d < best_d:
					best_d = d
					target = t
	acts.header.target = target
	var button: StringName = {HeaderSystem.SHOT: &"shoot", HeaderSystem.PASS: &"pass"}.get(kind, &"lob_pass")
	if target != Vector3.INF:
		ai.set_aim_world(Vector3(target.x - pos.x, 0.0, target.z - pos.z).normalized())
	ai.press(button)
	e["hdr_release"] = button
	m.advanced.stats["aerial_presses"] += 1
