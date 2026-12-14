class_name TeamAI
extends RefCounted

## Team-level AI (Phase T11): shape, pressing, support. Pure functions: feed
## positions in, get target positions / roles out.


## World target for each of the 11 slots, from formation + tactics + ball.
static func formation_targets(side: String, formation_id: String, tactics: TacticsPreset,
		ball_world: Vector3, team_has_ball: bool) -> Array[Vector3]:
	var out: Array[Vector3] = []
	var progress := PitchSpace.progress_of(ball_world, side)
	for slot in 11:
		var rel := tactics.target_position(formation_id, slot, progress)
		# Compact shape without the ball: pull outfielders slightly toward own half.
		if not team_has_ball and slot != 0:
			rel.y = clampf(rel.y - 0.04, 0.02, 0.98)
		elif team_has_ball and slot != 0:
			# the team pushes up and the forwards make runs ahead of the ball (`support_offset`, in metres, scaled by mentality)
			var slot_pos := FormationData.slot_position(formation_id, slot)
			rel.y = clampf(rel.y + 0.03 + support_offset(slot_pos, tactics) / (2.0 * PitchSpace.HALF_LENGTH), 0.02, 0.98)
		if slot != 0 and tactics.player_instructions.has(slot):
			var base: Array = FormationData.slots(formation_id)[slot]
			rel = tactics.apply_instruction(slot, rel, float(base[1]), float(base[2]), team_has_ball)
		var w := PitchSpace.to_world(rel, side)
		# Phase M4: every target lies on the pitch (1 m inside the lines): instructions and push-ups could send a
		# full-back or a forward beyond the touchline / goal line.
		w.x = clampf(w.x, -PitchSpace.HALF_WIDTH + 1.0, PitchSpace.HALF_WIDTH - 1.0)
		w.z = clampf(w.z, -PitchSpace.HALF_LENGTH + 1.0, PitchSpace.HALF_LENGTH - 1.0)
		out.append(w)
	return out


const DANGER_ZONE := 28.0


## Index of the player who should chase the ball: the closest outfielder
## (the goalkeeper only when the ball is very close to goal). -1 if none.
static func chaser_index(positions: Array[Vector3], ball_world: Vector3, side: String) -> int:
	var best := -1
	var best_d := INF
	for i in positions.size():
		var d := Vector2(positions[i].x - ball_world.x, positions[i].z - ball_world.z).length()
		if i == 0:
			var from_goal := Vector2(ball_world.x - PitchSpace.own_goal(side).x,
					ball_world.z - PitchSpace.own_goal(side).z).length()
			if from_goal > 12.0:
				continue
		if d < best_d:
			best_d = d
			best = i
	return best


## Players that should apply pressing: chaser plus the next closest when
## pressing is high (≥ 70) and the ball is within `press_distance`.
## Phase 2: `force_second` (counter-press right after losing the ball) sends the second man whatever the tactic;
## `exclude` (exhausted players) are never picked as the second man.
static func pressers(positions: Array[Vector3], ball_world: Vector3, side: String,
		tactics: TacticsPreset, press_distance_bonus: float = 0.0, force_second := false, exclude: Array = []) -> Array[int]:
	var out: Array[int] = []
	var first := chaser_index(positions, ball_world, side)
	if first < 0:
		return out
	out.append(first)
	# Phase M5: near the own goal (DANGER_ZONE m) a second man always goes too — attackers walked into the box and shot
	# from 5-12 m with nobody but the first presser on them.
	var near_goal := Vector2(ball_world.x - PitchSpace.own_goal(side).x, ball_world.z - PitchSpace.own_goal(side).z).length() <= DANGER_ZONE
	if tactics.pressing >= 70 or near_goal or force_second:
		var second := -1
		var best := INF
		for i in positions.size():
			if i == first or i == 0 or i in exclude:
				continue
			var d := Vector2(positions[i].x - ball_world.x, positions[i].z - ball_world.z).length()
			if d < best and (d <= tactics.press_distance() + press_distance_bonus or near_goal):
				best = d
				second = i
		if second >= 0:
			out.append(second)
	return out


## Phase M4 support: the best open spot for a team-mate of the carrier to offer a pass. Candidates lie 10-22 m from
## the carrier between straight ahead (towards `goal`) and a wide diagonal (+-75 degrees); each is scored by its distance to
## the nearest opponent (capped at 8 m), an open lane from the carrier, the gain towards goal, and how far the mate
## would have to leave `home` (his place in the shape). Spots within 7 m of `taken` (other supporters) are skipped.
## Every spot is on the pitch. Returns Vector3.INF when nothing is open.
const SUPPORT_RINGS: Array[float] = [11.0, 16.0, 22.0]
const SUPPORT_ANGLES: Array[float] = [0.0, 20.0, -20.0, 40.0, -40.0, 60.0, -60.0, 75.0, -75.0]


## Phase 2 roles: a `forward` supporter (the run ahead: between the lines or in behind, still onside) looks only at
## FORWARD_RINGS within +-FORWARD_ANGLE of straight ahead and only at spots at least FORWARD_MIN_GAIN m nearer the goal;
## a short supporter uses the full ring set (the safe option, square or diagonal).
const FORWARD_RINGS: Array[float] = [16.0, 22.0, 28.0]
const FORWARD_ANGLE := 45.0
const FORWARD_MIN_GAIN := 6.0


static func support_spot(carrier: Vector3, goal: Vector3, home: Vector3, opponents: Array, taken: Array, forward := false) -> Vector3:
	var line := PlayerAI.offside_line(goal, carrier, opponents) if opponents.size() >= 2 else 0.0
	var fwd := Vector3(goal.x - carrier.x, 0.0, goal.z - carrier.z)
	if fwd.length() < 0.1:
		return Vector3.INF
	fwd = fwd.normalized()
	var best := Vector3.INF
	var best_score := -INF
	for r in (FORWARD_RINGS if forward else SUPPORT_RINGS):
		for a in SUPPORT_ANGLES:
			if forward and absf(a) > FORWARD_ANGLE:
				continue
			var spot := carrier + fwd.rotated(Vector3.UP, deg_to_rad(a)) * r
			spot.x = clampf(spot.x, -PitchSpace.HALF_WIDTH + 2.0, PitchSpace.HALF_WIDTH - 2.0)
			spot.z = clampf(spot.z, -PitchSpace.HALF_LENGTH + 3.0, PitchSpace.HALF_LENGTH - 3.0)
			spot.y = 0.0
			if PlayerAI.is_offside(spot, goal, line + 0.5):
				continue                                   # never run into an offside position
			var clash := false
			for t: Vector3 in taken:
				if Vector2(t.x - spot.x, t.z - spot.z).length() < 7.0:
					clash = true
					break
			if clash:
				continue
			var space := 8.0
			for o: Vector3 in opponents:
				space = minf(space, Vector2(o.x - spot.x, o.z - spot.z).length())
			var gain := Vector2(goal.x - carrier.x, goal.z - carrier.z).length() - Vector2(goal.x - spot.x, goal.z - spot.z).length()
			if forward and gain < FORWARD_MIN_GAIN:
				continue
			var leave := Vector2(home.x - spot.x, home.z - spot.z).length()
			var score := space * 1.0 + gain * 0.7 - leave * 0.2 + (3.0 if PlayerAI.pass_lane_open(carrier, spot, opponents) else -6.0)
			if score > best_score:
				best_score = score
				best = spot
	return best


## Phase 2 second defender: instead of a second man chasing the same ball he takes the supporting-pressure spot,
## COVER_DEPTH m goal-side of the ball — he blocks the way to goal and is ready if the first presser is beaten.
const COVER_DEPTH := 4.0


static func cover_spot(ball: Vector3, own_goal: Vector3) -> Vector3:
	var to_goal := Vector3(own_goal.x - ball.x, 0.0, own_goal.z - ball.z)
	var spot := ball + to_goal.normalized() * minf(COVER_DEPTH, to_goal.length() * 0.5)
	spot.y = 0.0
	return spot


## Phase 2 transition: is there space to counter after winning the ball at `ball`? True when at most
## COUNTER_MAX_BEHIND opponent outfielders are goal-side of the ball (between it and the goal we attack): the
## opponents were committed forward. `opponents[0]` is their keeper and is skipped.
const COUNTER_MAX_BEHIND := 5


static func counter_on(ball: Vector3, goal: Vector3, opponents: Array) -> bool:
	var ball_d := Vector2(goal.x - ball.x, goal.z - ball.z).length()
	if ball_d < 30.0:
		return false                                     # already near their goal: normal final-third play
	var behind := 0
	for i in range(1, opponents.size()):
		var o: Vector3 = opponents[i]
		if Vector2(goal.x - o.x, goal.z - o.z).length() < ball_d:
			behind += 1
	return behind <= COUNTER_MAX_BEHIND


## Phase 3 match context: how the score and the clock (both on the scoreboard) should colour a team's play.
##   urgency 0..1 - losing (from minute 55, rising to 1 by 85; a two-goal deficit counts 30 % more) or level late
##                  (from 75, at most 0.4): more forward runners, shots from further out, faster forward release;
##   caution 0..1 - winning (from minute 60, rising to 1 by 85): keep the ball, fewer runs in behind.
## The back line is never pushed by it (no "everybody forward"): only supporters, runners and decisions change.
static func match_context(minute: float, goal_diff: int) -> Dictionary:
	var urgency := 0.0
	var caution := 0.0
	if goal_diff < 0:
		urgency = clampf((minute - 55.0) / 30.0, 0.0, 1.0) * (1.3 if goal_diff <= -2 else 1.0)
	elif goal_diff == 0:
		urgency = clampf((minute - 75.0) / 15.0, 0.0, 1.0) * 0.4
	else:
		caution = clampf((minute - 60.0) / 25.0, 0.0, 1.0)
	return {"urgency": clampf(urgency, 0.0, 1.0), "caution": caution}


## Phase 3 opponent analysis (observable only: where the ball is while THEY have it in OUR half). `counts` holds
## samples per flank of the attack seen from our goal: {"left", "centre", "right"} with x in the defending team's
## frame (`flank_of`). Returns -1 (they attack down our left), +1 (our right) or 0. A flank counts only after
## FLANK_MIN_SAMPLES samples (one per second) and with at least FLANK_SHARE of them — one attack is not a pattern.
const FLANK_MIN_SAMPLES := 20
const FLANK_SHARE := 0.5
const FLANK_SHIFT := 3.0          # metres the whole defensive block leans towards their favourite flank


static func flank_of(ball_x_rel: float) -> String:
	if ball_x_rel < -10.0:
		return "left"
	if ball_x_rel > 10.0:
		return "right"
	return "centre"


static func flank_bias(counts: Dictionary) -> int:
	var l := int(counts.get("left", 0))
	var c := int(counts.get("centre", 0))
	var r := int(counts.get("right", 0))
	var n := l + c + r
	if n < FLANK_MIN_SAMPLES:
		return 0
	if float(l) / n >= FLANK_SHARE:
		return -1
	if float(r) / n >= FLANK_SHARE:
		return 1
	return 0


## Phase 3 corners. Attacking spots (world) for a corner from the flag on side `side_x` (sign of x) at `goal`:
## near post, far post, penalty spot (the three aerial targets) and the edge of the box (the rebound).
## Defending: one man on the near post (1.5 m off the line), the rest are marked by `marking_targets`.
static func corner_attack_spots(goal: Vector3, side_x: float) -> Array[Vector3]:
	var into := -signf(goal.z)                       # from the goal line into the pitch
	return [Vector3(goal.x + side_x * 2.5, 0.0, goal.z + into * 5.0),      # near post
			Vector3(goal.x - side_x * 2.5, 0.0, goal.z + into * 6.5),      # far post
			Vector3(goal.x, 0.0, goal.z + into * 11.0),                    # penalty spot
			Vector3(goal.x, 0.0, goal.z + into * 19.0)]                    # edge of the box: rebounds


static func corner_near_post(own_goal: Vector3, side_x: float) -> Vector3:
	return Vector3(own_goal.x + side_x * 3.0, 0.0, own_goal.z - signf(own_goal.z) * 1.5)


## Who goes where at an attacking corner: the best headers (height + jumping, from `aerial`: {slot: score}) take the
## three aerial spots in order, the next one the edge of the box. Returns {slot: spot}. `candidates` excludes the taker.
static func assign_corner(spots: Array[Vector3], aerial: Dictionary, candidates: Array) -> Dictionary:
	var order := candidates.duplicate()
	order.sort_custom(func(a: int, b: int) -> bool: return float(aerial.get(a, 0.0)) > float(aerial.get(b, 0.0)) or \
			(float(aerial.get(a, 0.0)) == float(aerial.get(b, 0.0)) and a < b))
	var out := {}
	for i in mini(spots.size(), order.size()):
		out[order[i]] = spots[i]
	return out


## Support run: attackers push toward the ball-carrier's attacking lane.
static func support_offset(slot_position: int, tactics: TacticsPreset) -> float:
	var forward := slot_position in [PlayerData.Position.ST, PlayerData.Position.LW,
			PlayerData.Position.RW, PlayerData.Position.CAM]
	var base := 6.0 if forward else 2.0
	return base * (0.5 + float(tactics.mentality) * 0.25)


## Opponent analysis from the MEASURED match statistics (no guessing): what `side` has seen of the other team so far.
## Returns {possession, shots, on_target, direct, dominant, dangerous}.
##   dominant  - the opponent had >= 60 % of the ball after the first 10 minutes;
##   dangerous - the opponent has at least 2 more shots on target than `side`;
##   direct    - the opponent plays few passes per shot (<= 6) after at least 3 shots.
static func analyse_opponent(state: MatchState, side: String) -> Dictionary:
	var other := "away" if side == "home" else "home"
	var t: Dictionary = state.stats.teams[other]
	var mine: Dictionary = state.stats.teams[side]
	var poss := state.stats.possession_pct(other)
	var shots: int = int(t["shots"])
	return {"possession": poss, "shots": shots, "on_target": int(t["on_target"]),
			"dominant": state.display_minute() >= 10.0 and poss >= 60.0,
			"dangerous": int(t["on_target"]) - int(mine["on_target"]) >= 2,
			"direct": shots >= 3 and float(t["passes"]) / float(shots) <= 6.0}


# --- defending without the ball (Nov 2026) -------------------------------------------------------------------------

## Back-line positions (they form one flat line).
const BACK_LINE: Array[int] = [PlayerData.Position.CB, PlayerData.Position.LB, PlayerData.Position.RB]
## Share of the distance to the ball's x the whole shape slides across (ball-side shift).
const SLIDE := 0.25
## Share by which the width of the shape closes around the ball's x.
const SQUEEZE := 0.15
## Longest distance (m) between the back line and the most advanced outfielder without the ball.
const COMPACT_DEPTH := 38.0
## Opponents nearer than this to the own goal (m) are marked man to man.
const MARK_ZONE := 30.0
const MAX_MARKERS := 3


## Without the ball: the shape slides towards the ball, narrows around it, the back line stays one flat line
## (never deeper than 6 m from the goal, never ahead of the ball) and the team stays within COMPACT_DEPTH metres.
## Changes `targets` in place (slot 0, the keeper, is left alone).
static func defensive_shape(targets: Array[Vector3], formation_id: String, side: String, ball: Vector3) -> void:
	var own := PitchSpace.own_goal(side)
	var dir := signf(-own.z)                       # +1: the team attacks towards +z
	var back: Array[int] = []
	var line := 0.0
	for i in range(1, targets.size()):
		var t := targets[i]
		t.x = lerpf(t.x + ball.x * SLIDE, ball.x, SQUEEZE)
		t.x = clampf(t.x, -PitchSpace.HALF_WIDTH + 2.0, PitchSpace.HALF_WIDTH - 2.0)
		targets[i] = t
		if FormationData.slot_position(formation_id, i) in BACK_LINE:
			back.append(i)
			line += absf(t.z - own.z)
	if back.is_empty():
		return
	line /= back.size()
	var ball_depth := absf(ball.z - own.z)
	line = clampf(line, 6.0, maxf(ball_depth - 4.0, 6.0))
	for i in back:
		var t := targets[i]
		t.z = own.z + dir * line
		targets[i] = t
	for i in range(1, targets.size()):
		if i in back:
			continue
		var t := targets[i]
		var depth := absf(t.z - own.z)
		depth = clampf(depth, line + 3.0, line + COMPACT_DEPTH)
		t.z = own.z + dir * depth
		targets[i] = t


## Man marking near the own goal: the most dangerous opponents (closest to the own goal, inside MARK_ZONE, not the
## carrier) each get the nearest free outfielder, who stands goal-side of him (1.5 m). Returns {slot: Vector3}.
## `busy` are slots already pressing the ball.
static func marking_targets(mine: Array[Vector3], targets: Array[Vector3], theirs: Array[Vector3], side: String,
		ball: Vector3, busy: Array[int]) -> Dictionary:
	var own := PitchSpace.own_goal(side)
	var threats: Array = []
	for i in theirs.size():
		if i == 0:
			continue                                  # their keeper
		var o := theirs[i]
		var d := Vector2(o.x - own.x, o.z - own.z).length()
		if d > MARK_ZONE or Vector2(o.x - ball.x, o.z - ball.z).length() < 2.0:
			continue
		threats.append([d, o])
	threats.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])
	var out := {}
	for th in threats.slice(0, MAX_MARKERS):
		var o: Vector3 = th[1]
		var best := -1
		var best_d := 14.0                           # a marker leaves his position by at most this much
		for s in range(1, mine.size()):
			if s in busy or out.has(s):
				continue
			var d := Vector2(targets[s].x - o.x, targets[s].z - o.z).length()
			if d < best_d:
				best_d = d
				best = s
		if best < 0:
			continue
		var to_goal := Vector3(own.x - o.x, 0.0, own.z - o.z).normalized()
		out[best] = o + to_goal * 1.5
	return out
