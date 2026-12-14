## Phase 3 — match context, opponent analysis, coordination, set pieces: pure checks (no 3D match, fast).
##   godot --headless --path . res://tests/match_intelligence_validation.tscn
## Full matches (set-piece counters, tactic changes) are reported by `match_quality_validation` (ai_events).
extends Node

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
	print("=== KING FOOTBALL — Phase 3 match intelligence validation ===")
	_test_context()
	_test_opponent_analysis()
	_test_coordination()
	_test_corners()
	_test_goal_kicks()
	_test_free_kicks()
	print("=== Validation summary: %d passed, %d failed ===" % [_passed, _failed])
	get_tree().quit(1 if _failed > 0 else 0)


func _ctx(extra: Dictionary) -> Dictionary:
	var c := {"pos": Vector3.ZERO, "has_ball": true, "goal": GOAL, "own_goal": OWN, "teammates": [], "opponents": [],
			"profile": TacticsPreset.new().pass_profile(), "shoot_range": 24.0}
	c.merge(extra, true)
	c["ball"] = c["pos"]
	return c


# --- A. match context -------------------------------------------------------------------------------------------
func _test_context() -> void:
	var early_loss := TeamAI.match_context(30.0, -1)
	_check(early_loss["urgency"] == 0.0 and early_loss["caution"] == 0.0, "losing early: no panic")
	var late_loss := TeamAI.match_context(85.0, -1)
	_check(is_equal_approx(late_loss["urgency"], 1.0), "losing at 85: full urgency", str(late_loss))
	_check(TeamAI.match_context(70.0, -2)["urgency"] > TeamAI.match_context(70.0, -1)["urgency"], "two goals down: more urgent than one")
	var late_win := TeamAI.match_context(85.0, 1)
	_check(late_win["caution"] > 0.5 and late_win["urgency"] == 0.0, "winning late: caution, no urgency")
	var late_draw := TeamAI.match_context(88.0, 0)
	_check(late_draw["urgency"] > 0.0 and late_draw["urgency"] <= 0.4 and late_draw["caution"] == 0.0, "level late: a little urgency only")
	_check(TeamAI.match_context(50.0, 0) == {"urgency": 0.0, "caution": 0.0}, "level at 50: neutral")
	var base: float = PlayerAI.reading(_ctx({}))["advance_gain"]
	_check(PlayerAI.reading(_ctx({"urgency": 1.0}))["advance_gain"] < base, "urgency: forward pass released sooner")
	_check(PlayerAI.reading(_ctx({"caution": 1.0}))["advance_gain"] > base, "caution: the ball is kept longer")


# --- B. opponent analysis ---------------------------------------------------------------------------------------
func _test_opponent_analysis() -> void:
	_check(TeamAI.flank_of(-15.0) == "left" and TeamAI.flank_of(0.0) == "centre" and TeamAI.flank_of(12.0) == "right", "flank classification")
	_check(TeamAI.flank_bias({"left": 19}) == 0, "19 samples: no conclusion yet (one attack is not a pattern)")
	_check(TeamAI.flank_bias({"left": 12, "centre": 5, "right": 3}) == -1, "60 % of attacks down the left: lean left")
	_check(TeamAI.flank_bias({"left": 3, "centre": 5, "right": 12}) == 1, "60 % down the right: lean right")
	_check(TeamAI.flank_bias({"left": 8, "centre": 6, "right": 6}) == 0, "40 % on one flank: balanced, no reaction")
	_check(TeamAI.flank_bias({"left": 12, "centre": 5, "right": 3, "noise": 99}) == -1, "unknown keys are ignored")


# --- C. coordination --------------------------------------------------------------------------------------------
func _test_coordination() -> void:
	var carrier := Vector3(0, 0, 0)
	var theirs := [Vector3(0, 0, -50), Vector3(-15, 0, -30), Vector3(15, 0, -30)]
	var spot := Vector3(8, 0, -10)
	_check(MatchAIDriver.support_still_good(spot, carrier, GOAL, theirs, []), "a held support spot stays while it is good")
	_check(not MatchAIDriver.support_still_good(spot, carrier, GOAL, theirs, [Vector3(10, 0, -12)]), "dropped when another supporter is within 7 m")
	_check(not MatchAIDriver.support_still_good(spot, carrier, GOAL, theirs + [Vector3(4, 0, -5)], []), "dropped when the lane closes")
	_check(not MatchAIDriver.support_still_good(Vector3(2, 0, -2), carrier, GOAL, theirs, []), "dropped when too close to the carrier")
	_check(not MatchAIDriver.support_still_good(Vector3(0, 0, -29), carrier, GOAL, [Vector3(0, 0, -50), Vector3(-5, 0, -20), Vector3(5, 0, -20)], []),
			"dropped when it is offside")
	var spots := TeamAI.corner_attack_spots(GOAL, 1.0)
	var plan := TeamAI.assign_corner(spots, {3: 2.1, 4: 3.6, 5: 3.0, 7: 3.3, 9: 2.5}, [3, 4, 5, 7, 9])
	_check(plan.size() == 4 and plan[4] == spots[0] and plan[7] == spots[1] and plan[5] == spots[2] and plan[9] == spots[3],
			"corner: the best headers take near post, far post, spot; the next the edge", str(plan))
	var used := {}
	for s in plan:
		used[plan[s]] = true
	_check(used.size() == plan.size(), "no two players get the same corner spot")
	_check(TeamAI.assign_corner(spots, {}, [8, 2]) == {2: spots[0], 8: spots[1]}, "ties are broken by slot (deterministic)")
	_check(spots[0].x > 0.0 and absf(spots[0].z - GOAL.z) < absf(spots[1].z - GOAL.z), "near post is on the corner's side, nearer the line")
	var post := TeamAI.corner_near_post(OWN, -1.0)
	_check(post.x < 0.0 and absf(post.z - OWN.z) < 2.0, "defending near-post man stands on the corner's post")


# --- D. set pieces ----------------------------------------------------------------------------------------------
func _test_corners() -> void:
	var flag := Vector3(33.5, 0, -52.0)
	var free_box := _ctx({"pos": flag, "set_piece": "corner", "set_piece_age": 0.5, "teammates": [Vector3(2, 0, -46)], "opponents": [Vector3(-3, 0, -47)]})
	var d := PlayerAI.decide(free_box)
	_check(d["action"] == &"lob_pass" and d.get("set_piece", "") == "corner_cross", "corner: free man in the box gets the cross", str(d))
	var empty := _ctx({"pos": flag, "set_piece": "corner", "set_piece_age": 0.5, "teammates": [Vector3(25, 0, -45)], "opponents": [Vector3(0, 0, -47)]})
	var w := PlayerAI.decide(empty)
	_check(w["action"] == &"" and w["move"] == Vector3.ZERO, "corner: waits for the runners", str(w))
	empty["set_piece_age"] = 3.0
	var s := PlayerAI.decide(empty)
	_check(s["action"] == &"pass" and s.get("set_piece", "") == "short_corner", "corner: nobody free after the wait -> short corner", str(s))


func _test_goal_kicks() -> void:
	var spot := Vector3(0, 0, 47.0)
	var mates := [Vector3(-14, 0, 38), Vector3(0, 0, 5)]
	var free := PlayerAI.decide(_ctx({"pos": spot, "set_piece": "goal_kick", "teammates": mates, "opponents": [Vector3(20, 0, 20)]}))
	_check(free["action"] == &"pass" and free.get("set_piece", "") == "goal_kick_short", "goal kick: free centre-back, no press -> short", str(free))
	var pressed := PlayerAI.decide(_ctx({"pos": spot, "set_piece": "goal_kick", "teammates": mates,
			"opponents": [Vector3(-8, 0, 36), Vector3(6, 0, 34), Vector3(20, 0, 20)]}))
	_check(pressed["action"] == &"lob_pass" and pressed.get("set_piece", "") == "goal_kick_long", "goal kick: two pressing -> long", str(pressed))
	var none := PlayerAI.decide(_ctx({"pos": spot, "set_piece": "goal_kick", "teammates": [Vector3(0, 0, -20)], "opponents": []}))
	_check(none.get("set_piece", "") == "", "goal kick: nobody in range -> open play")


func _test_free_kicks() -> void:
	var central := PlayerAI.decide(_ctx({"pos": Vector3(2, 0, -30), "set_piece": "free_kick", "opponents": [Vector3(0, 0, -39)]}))
	_check(central["action"] == &"shoot" and central.get("set_piece", "") == "free_kick_shot", "free kick 22 m central: direct shot", str(central))
	var wide := PlayerAI.decide(_ctx({"pos": Vector3(22, 0, -35), "set_piece": "free_kick"}))
	_check(wide.get("set_piece", "") == "", "free kick wide: no direct shot (open play decides)")
	var far := PlayerAI.decide(_ctx({"pos": Vector3(0, 0, -15), "set_piece": "free_kick"}))
	_check(far.get("set_piece", "") == "" and far["action"] != &"shoot", "free kick 37 m: no direct shot")
	var open := PlayerAI.decide(_ctx({"pos": Vector3(2, 0, -30), "opponents": [Vector3(0, 0, -39)]}))
	_check(open.get("set_piece", "") == "", "without a set piece the open-play decision is used")
