class_name ManagerAI
extends RefCounted

## Manager-level AI (Phase T11): reacts to the match situation.
## `decide()` is pure and returns a list of orders:
##   {type:"mentality", value:int}, {type:"pressing", value:int},
##   {type:"substitute", slot:int, in_id:String, out_id:String}
## The match manager applies them (`apply()` helper below).

const MAX_SUBS := 3
const TIRED_STAMINA := 45.0
const LATE_MINUTE := 70.0


## `difficulty` 0..2 scales how well the AI manager reacts: easy (0) does not adapt tactics, normal (1) reacts from
## minute 70, hard (2) from minute 60 and also answers what the opponent has shown (`TeamAI.analyse_opponent`).
##
## Phase 2: `memory` (one Dictionary per side, kept by the match) makes the manager stable and reversible. Without it
## (tests, old callers) he behaves exactly as before.
##   - cooldown: no new tactical order within TACTIC_COOLDOWN match minutes of his last one (no flip-flopping);
##   - he remembers the plan he started with and goes back to it when the reason is gone (chasing and level again,
##     protecting and the lead is lost);
##   - chasing late with substitutions left, he brings fresh legs up front (a tired attacker for the best fitting
##     bench player), at most one such change every SUB_COOLDOWN minutes.
const TACTIC_COOLDOWN := 8.0
const SUB_COOLDOWN := 6.0
const TACTICAL_SUB_MINUTE := 62.0
const TACTICAL_SUB_STAMINA := 70.0


static func decide(state: MatchState, side: String, squad: Squad, tactics: TacticsPreset,
		db: Node, difficulty: int = 1, memory = null) -> Array:
	var orders: Array = []
	var minute := state.display_minute()
	var diff := state.goal_difference(side)
	var late := LATE_MINUTE - (10.0 if difficulty >= 2 else 0.0)
	var M := TacticsPreset.Mentality
	var mem: Dictionary = memory if memory is Dictionary else {}
	var remembering := memory is Dictionary
	if remembering and not mem.has("base"):
		mem["base"] = {"mentality": int(tactics.mentality), "pressing": tactics.pressing, "defensive_line": tactics.defensive_line}
	var cooling := remembering and minute - float(mem.get("last_change", -INF)) < TACTIC_COOLDOWN
	# --- game-state tactics ---
	if cooling:
		pass
	elif remembering and mem.get("mode", "") == "chasing" and diff >= 0 \
			or remembering and mem.get("mode", "") == "protecting" and diff <= 0:
		var base: Dictionary = mem["base"]                # the reason is gone: back to the plan he started with
		orders.append({"type": "mentality", "value": base["mentality"]})
		orders.append({"type": "pressing", "value": base["pressing"]})
		orders.append({"type": "defensive_line", "value": base["defensive_line"]})
		mem["mode"] = "reverted"
	elif difficulty <= 0:
		pass                                      # easy: no tactical reaction at all (substitutions still happen)
	elif minute >= late and diff < 0 and tactics.mentality != M.ULTRA_ATTACKING:
		var target: int = M.ULTRA_ATTACKING if (diff <= -2 or minute >= 82.0) else M.ATTACKING
		if int(tactics.mentality) < target:
			orders.append({"type": "mentality", "value": target})
			orders.append({"type": "pressing", "value": maxi(tactics.pressing, 75)})
	elif minute >= late + 5.0 and diff > 0 and int(tactics.mentality) > int(M.DEFENSIVE):
		orders.append({"type": "mentality", "value": int(M.DEFENSIVE)})
		orders.append({"type": "pressing", "value": mini(tactics.pressing, 40)})
	elif difficulty >= 2 and minute >= 15.0 and diff >= 0:
		var seen := TeamAI.analyse_opponent(state, side)
		if seen["dangerous"] and tactics.defensive_line > 35:
			orders.append({"type": "defensive_line", "value": 35})          # drop deeper against a dangerous attack
		elif seen["dominant"] and tactics.pressing < 70:
			orders.append({"type": "pressing", "value": 70})                # press a team that keeps the ball
	if remembering and not orders.is_empty():
		mem["last_change"] = minute
		if mem.get("mode", "") == "reverted":
			mem["mode"] = ""
		elif mem.get("mode", "") != "" or diff == 0:
			pass
		elif diff < 0:
			mem["mode"] = "chasing"
		elif diff > 0 and orders.any(func(o: Dictionary) -> bool: return o["type"] == "mentality"):
			mem["mode"] = "protecting"
	# --- tactical substitution: fresh legs up front when chasing late (match only, normal and hard) ---
	if remembering and difficulty >= 1 and diff < 0 and minute >= TACTICAL_SUB_MINUTE \
			and int(state.subs_used[side]) < MAX_SUBS and minute - float(mem.get("last_sub", -INF)) >= SUB_COOLDOWN:
		var sub := _attacking_sub(state, squad, db)
		if not sub.is_empty():
			mem["last_sub"] = minute
			return orders + [sub]
	# --- substitutions: tired starters, same-role bench replacement ---
	if int(state.subs_used[side]) < MAX_SUBS and minute >= 55.0:
		var worst_slot := -1
		var worst := TIRED_STAMINA
		for slot in 11:
			var pid := squad.starting[slot]
			if pid == "":
				continue
			var st: float = float(state.stamina.get(pid, 100.0))
			if st < worst:
				worst = st
				worst_slot = slot
		if worst_slot >= 0:
			var in_id := _pick_replacement(squad, worst_slot, db)
			if in_id != "":
				orders.append({"type": "substitute", "slot": worst_slot, "in_id": in_id,
						"out_id": squad.starting[worst_slot]})
	return orders


## The most tired attacker (ST / LW / RW / CAM slot, stamina below TACTICAL_SUB_STAMINA) and the best bench player
## for his slot, as a substitute order with reason "tactical"; {} when there is none.
static func _attacking_sub(state: MatchState, squad: Squad, db: Node) -> Dictionary:
	var attack := [PlayerData.Position.ST, PlayerData.Position.LW, PlayerData.Position.RW, PlayerData.Position.CAM]
	var worst_slot := -1
	var worst := TACTICAL_SUB_STAMINA
	for slot in range(1, 11):
		var pid := squad.starting[slot]
		if pid == "" or not (FormationData.slot_position(squad.formation_id, slot) in attack):
			continue
		var st := float(state.stamina.get(pid, 100.0))
		if st < worst:
			worst = st
			worst_slot = slot
	if worst_slot < 0:
		return {}
	var in_id := _pick_replacement(squad, worst_slot, db)
	if in_id == "":
		return {}
	return {"type": "substitute", "slot": worst_slot, "in_id": in_id, "out_id": squad.starting[worst_slot], "reason": "tactical"}


## Best bench player for a slot: must match goalkeeper/outfield; highest
## (fit × overall × freshness).
static func _pick_replacement(squad: Squad, slot: int, db: Node) -> String:
	var slot_pos := FormationData.slot_position(squad.formation_id, slot)
	var best := ""
	var best_score := 0.0
	for pid in squad.bench:
		var p: PlayerData = db.get_player(pid)
		if p == null or p.status != PlayerData.Status.ACTIVE:
			continue
		var fit := FormationData.position_fit(p.position, slot_pos)
		if fit <= 0.0:
			continue
		var score := fit * p.get_overall() * (p.fitness / 100.0)
		if score > best_score:
			best_score = score
			best = pid
	return best


## Applies orders to a squad/tactics/state. Returns the list of applied substitutions.
static func apply(orders: Array, side: String, state: MatchState, squad: Squad,
		tactics: TacticsPreset, db: Node) -> Array:
	var subs: Array = []
	for o in orders:
		match o["type"]:
			"mentality":
				tactics.mentality = int(o["value"]) as TacticsPreset.Mentality
			"pressing":
				tactics.pressing = clampi(int(o["value"]), 0, 100)
			"defensive_line":
				tactics.defensive_line = clampi(int(o["value"]), 0, 100)
			"substitute":
				var out_id: String = squad.starting[int(o["slot"])]
				if int(state.subs_used[side]) < MAX_SUBS \
						and squad.substitute(db, int(o["slot"]), str(o["in_id"])) == "":
					state.stamina[o["in_id"]] = 100.0
					state.record_substitution(side, out_id, str(o["in_id"]))    # counter + event + stats, once
					subs.append(o)
	return subs
