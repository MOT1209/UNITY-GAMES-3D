class_name MatchResultsView
extends PanelContainer

## Post-match results screen (Phase 7.2). Shows ONLY what the `MatchReport` contains:
## score, scorers with minutes, and — when the report lists them as `measured` — possession, shots,
## shots on target, passes, pass accuracy, saves, substitutions, player ratings and the man of the
## match. A report of a quick-simulated match has only the score, so nothing else is shown.

signal continue_pressed
## Only offered for a free match (no competition fixture): a fixture is played once.
signal rematch_pressed

var report: Dictionary = {}
var _db: Node
var _can_rematch := false


static func create(p_report: Dictionary, db: Node, can_rematch := false) -> MatchResultsView:
	var v := MatchResultsView.new()
	v.report = p_report
	v._db = db
	v._can_rematch = can_rematch
	v.name = "MatchResultsView"
	v._build()
	return v


func _team_name(side: String) -> String:
	var t: TeamData = _db.get_team(report["home_id" if side == "home" else "away_id"])
	return t.display_name if t != null else "?"


func _player_name(player_id: String) -> String:
	var p: PlayerData = _db.get_player(player_id)
	return p.display_name if p != null else player_id


func _measured(key: String) -> bool:
	return key in (report.get("measured", []) as Array)


func _estimated(key: String) -> bool:
	return key in (report.get("estimated", []) as Array)


func _build() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	add_theme_stylebox_override("panel", UIKit.overlay_box())        # opaque: the arena's own HUD text must not show through
	var scroll := ScrollContainer.new()
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	add_child(scroll)
	var center := CenterContainer.new()
	center.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(center)
	var col := UIKit.vbox(10)
	col.custom_minimum_size = Vector2(620, 0)
	center.add_child(col)
	# headline: outcome for the human side, else just "Full time"
	var outcome: String = report.get("outcome_human", "")
	var head := UIKit.label(Loc.t("RESULT_" + outcome.to_upper()) if outcome != "" else Loc.t("HUD_FULL_TIME"), 30,
			{"win": UIKit.GOOD, "loss": UIKit.BAD}.get(outcome, UIKit.GOLD))
	head.name = "OutcomeLabel"
	head.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	col.add_child(head)
	# scoreboard in reading order: home first = left in LTR languages, RIGHT in Arabic
	var board := HBoxContainer.new()
	board.name = "Scoreboard"
	board.alignment = BoxContainer.ALIGNMENT_CENTER
	board.add_theme_constant_override("separation", 24)
	var h := UIKit.label(Loc.iso(_team_name("home")), 22)
	h.custom_minimum_size = Vector2(200, 0)
	h.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	var hg := int(report["home_goals"])
	var ag := int(report["away_goals"])
	# The score is drawn left-to-right (an RTL label once showed "0 - 1" for 1 - 0); in Arabic the home team
	# sits on the right, so its goals are written last to sit next to its name.
	var score := UIKit.label("%d - %d" % ([ag, hg] if Loc.is_rtl() else [hg, ag]), 44, CardCategory.GOLD)
	score.name = "ScoreLabel"
	score.text_direction = Control.TEXT_DIRECTION_LTR
	score.language = "en"
	var a := UIKit.label(Loc.iso(_team_name("away")), 22)
	a.custom_minimum_size = Vector2(200, 0)
	for n in [UIKit.crest(_db, report["home_id"], 44, "card"), h, score, a, UIKit.crest(_db, report["away_id"], 44, "card")]:
		board.add_child(n)
	col.add_child(board)
	if report.has("home_pens"):
		var hp := int(report["home_pens"])
		var ap := int(report["away_pens"])
		var pens := UIKit.muted(Loc.f("RESULT_PENALTIES", [ap, hp] if Loc.is_rtl() else [hp, ap]))
		pens.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		col.add_child(pens)
	if report.get("source", "") == "simulation":
		col.add_child(UIKit.muted(Loc.t("RESULT_SIMULATED_NOTE")))
	if _measured("scorers"):
		col.add_child(_scorers())
	if _measured("possession"):
		col.add_child(_team_stats())
	if _measured("shot_map") and report.has("heatmaps"):
		col.add_child(_analytics())
	if _has_pass_data():
		col.add_child(_passing_network())
	if _measured("ratings") and not (report["players"] as Array).is_empty():
		col.add_child(_ratings())
	var cont := UIKit.button(Loc.t("COMMON_CONTINUE"), func() -> void: continue_pressed.emit(), 220)
	cont.name = "ContinueButton"
	var bar := UIKit.hbox(12)
	bar.alignment = BoxContainer.ALIGNMENT_CENTER
	bar.add_child(cont)
	if _can_rematch:
		var again := UIKit.button(Loc.t("RESULT_REMATCH"), func() -> void: rematch_pressed.emit(), 220)
		again.name = "RematchButton"
		bar.add_child(again)
	col.add_child(bar)
	cont.grab_focus.call_deferred()


func _scorers() -> Control:
	var box := UIKit.vbox(2)
	box.name = "Scorers"
	box.add_child(UIKit.label(Loc.t("RESULT_GOALS"), 16, UIKit.GOLD))
	if (report["scorers"] as Array).is_empty():
		box.add_child(UIKit.muted(Loc.t("RESULT_NO_GOALS")))
	for g in report["scorers"]:
		var text := "%d'  %s" % [int(g["minute"]), Loc.iso(_player_name(g["player_id"]) if g["player_id"] != "" else "—")]
		if g["own_goal"]:
			text += "  " + Loc.t("RESULT_OWN_GOAL")
		elif g["assist_id"] != "":
			text += "  (" + Loc.f("RESULT_ASSIST", Loc.iso(_player_name(g["assist_id"]))) + ")"
		var row := UIKit.label(text, 15)
		row.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT if g["side"] == "home" else HORIZONTAL_ALIGNMENT_RIGHT
		box.add_child(row)
	return UIKit.panel(box)


func _team_stats() -> Control:
	var grid := GridContainer.new()
	grid.name = "TeamStats"
	grid.columns = 3            # home column first: left in LTR, right in Arabic (same side as the scoreboard)
	grid.add_theme_constant_override("h_separation", 20)
	var ts: Dictionary = report["team_stats"]
	var rows: Array = [
		["possession", "RESULT_POSSESSION", func(s: Dictionary) -> String: return "%s%%" % str(s["possession"])],
		["shots", "RESULT_SHOTS", func(s: Dictionary) -> String: return str(s["shots"])],
		["shots_on_target", "RESULT_SHOTS_ON_TARGET", func(s: Dictionary) -> String: return str(s["shots_on_target"])],
		["passes", "RESULT_PASSES", func(s: Dictionary) -> String: return "%d (%d)" % [int(s["passes"]), int(s["passes_ok"])]],
		["pass_accuracy", "RESULT_PASS_ACCURACY", func(s: Dictionary) -> String: return "%s%%" % str(s["pass_accuracy"])],
		["xg", "RESULT_XG", func(s: Dictionary) -> String: return "%.2f" % float(s.get("xg", 0.0))],
		["saves", "RESULT_SAVES", func(s: Dictionary) -> String: return str(s["saves"])],
		["substitutions", "RESULT_SUBSTITUTIONS", func(s: Dictionary) -> String: return str(s["substitutions"])],
		["fouls", "RESULT_FOULS", func(s: Dictionary) -> String: return str(int(s.get("fouls", 0)))],
		["corners", "RESULT_CORNERS", func(s: Dictionary) -> String: return str(int(s.get("corners", 0)))],
		["throw_ins", "RESULT_THROW_INS", func(s: Dictionary) -> String: return str(int(s.get("throw_ins", 0)))],
		["offsides", "RESULT_OFFSIDES", func(s: Dictionary) -> String: return str(int(s.get("offsides", 0)))],
		["cards", "RESULT_CARDS", func(s: Dictionary) -> String: return "%d / %d" % [int(s.get("yellows", 0)), int(s.get("reds", 0))]],
	]
	for r in rows:
		if r[0] == "xg":
			if not _estimated("xg") or not ts["home"].has("xg"):
				continue                                     # xG is a model estimate: shown only when the report declares it
		elif not _measured(r[0]):
			continue
		var hl := UIKit.label(r[2].call(ts["home"]), 16)
		hl.text_direction = Control.TEXT_DIRECTION_LTR
		hl.custom_minimum_size = Vector2(110, 0)
		hl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		var mid := UIKit.label(Loc.t(r[1]), 14, UIKit.MUTED)
		mid.custom_minimum_size = Vector2(190, 0)
		mid.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		var al := UIKit.label(r[2].call(ts["away"]), 16)
		al.text_direction = Control.TEXT_DIRECTION_LTR
		al.custom_minimum_size = Vector2(110, 0)
		grid.add_child(hl)
		grid.add_child(mid)
		grid.add_child(al)
	return UIKit.panel(grid)


## Heat maps (measured positions) and shot maps (measured positions, estimated xG) of both teams, home first like the stats.
func _analytics() -> Control:
	var box := UIKit.vbox(6)
	box.name = "Analytics"
	var hm: Dictionary = report["heatmaps"]
	for part in [["RESULT_HEATMAP", true], ["RESULT_SHOT_MAP", false]]:
		box.add_child(UIKit.label(Loc.t(part[0]), 16, UIKit.GOLD))
		var row := HBoxContainer.new()
		row.alignment = BoxContainer.ALIGNMENT_CENTER
		row.add_theme_constant_override("separation", 30)
		for side in ["home", "away"]:
			var c := UIKit.vbox(2)
			c.add_child(UIKit.label(Loc.iso(_team_name(side)), 14, UIKit.MUTED))
			var view: PitchAnalyticsView
			if part[1]:
				view = PitchAnalyticsView.heat(hm[side], Vector2(150, 220))
			else:
				var mine: Array = (report["shot_map"] as Array).filter(func(sh: Dictionary) -> bool: return sh["side"] == side)
				view = PitchAnalyticsView.shot_map(mine, Vector2(150, 220))
			view.name = "%s_%s" % ["Heat" if part[1] else "Shots", side]
			c.add_child(view)
			row.add_child(c)
		box.add_child(row)
	if _estimated("xg"):
		box.add_child(UIKit.muted(Loc.t("RESULT_ESTIMATE_NOTE")))
	return UIKit.panel(box)


func _ratings() -> Control:
	var box := UIKit.vbox(2)
	box.name = "Ratings"
	box.add_child(UIKit.label(Loc.t("RESULT_RATINGS"), 16, UIKit.GOLD))
	var motm: String = report.get("motm", "")
	if motm != "":
		var m := UIKit.label(Loc.f("RESULT_MOTM", Loc.iso(_player_name(motm))), 18, CardCategory.GOLD)
		m.name = "ManOfTheMatch"
		box.add_child(m)
	var cols := HBoxContainer.new()            # home column on the reading-start side
	cols.add_theme_constant_override("separation", 30)
	for side in ["home", "away"]:
		var c := UIKit.vbox(1)
		c.custom_minimum_size = Vector2(280, 0)
		c.add_child(UIKit.label(Loc.iso(_team_name(side)), 14, UIKit.MUTED))
		var n := 0
		for p in report["players"]:
			if p["side"] != side or n >= 6:
				continue
			n += 1
			var line := UIKit.label("%.1f  %s" % [float(p["rating"]), Loc.iso(_player_name(p["player_id"]))], 14,
					CardCategory.GOLD if p["player_id"] == motm else UIKit.TEXT)
			c.add_child(line)
		cols.add_child(c)
	box.add_child(cols)
	return UIKit.panel(box)


# --- passing network (F4) -----------------------------------------------------------------------
# Honest, compact TEXT view, not a fake graph. `MatchReport.build` now stores a measured `passing_network`
# built from the REAL completed-pass log (MatchState.pass_events). The "not logged" note remains only for
# reports with no passes (e.g. quick simulations). A full node/link drawing would need a new scene/canvas;
# this panel shows the same numbers without pretending to be one.
# Strings are literal English: adding translations is outside this change's file ownership.

func _has_pass_data() -> bool:
	if report.has("passing_network") and report["passing_network"] is Dictionary:
		return true
	var events: Variant = report.get("pass_events", [])
	return (events is Array and not (events as Array).is_empty()) or _measured("passes")


func _network_metadata() -> Dictionary:
	var out: Dictionary = {}
	if _db == null:
		return out
	for p in report.get("players", []):
		var pid := str((p as Dictionary).get("player_id", ""))
		if pid == "":
			continue
		var pos := ""
		var player: PlayerData = _db.get_player(pid)
		if player != null:
			var keys: Array = PlayerData.Position.keys()
			if int(player.position) >= 0 and int(player.position) < keys.size():
				pos = str(keys[int(player.position)])
		out[pid] = {"name": _player_name(pid), "position": pos}
	return out


func _passing_network() -> Control:
	var box := UIKit.vbox(5)
	box.name = "PassingNetwork"
	box.add_child(UIKit.label(Loc.t("RESULT_PASS_NETWORK"), 16, UIKit.GOLD))
	var net: Dictionary
	if report.has("passing_network") and report["passing_network"] is Dictionary:
		net = report["passing_network"]
	else:
		net = PassingNetwork.build(report.get("pass_events", []), _network_metadata())
	if int(net.get("pass_count", 0)) == 0:
		box.add_child(UIKit.muted(Loc.t("RESULT_PASS_NETWORK_NONE")))
		return UIKit.panel(box)
	var links: Array = PassingNetwork.top_links(net, 5)
	box.add_child(UIKit.label(Loc.t("RESULT_PASS_LINKS"), 14, UIKit.MUTED))
	for item in links:
		var edge: Dictionary = item
		box.add_child(UIKit.label("%s → %s: %d" % [Loc.iso(_network_name(str(edge["from"]))),
				Loc.iso(_network_name(str(edge["to"]))), int(edge["count"])], 14))
	box.add_child(UIKit.label(Loc.t("RESULT_PASS_INVOLVEMENT"), 14, UIKit.MUTED))
	for item in PassingNetwork.most_involved(net, 8):
		var n: Dictionary = item
		var who := _network_name(str(n["id"]))
		if str(n["position"]) != "":
			who += " (" + str(n["position"]) + ")"
		box.add_child(UIKit.label("%s  %d / %d" % [Loc.iso(who), int(n["passes_made"]), int(n["passes_received"])], 14))
	box.add_child(UIKit.muted(str(net.get("note", ""))))
	return UIKit.panel(box)


func _network_name(player_id: String) -> String:
	if _db != null:
		return _player_name(player_id)
	return player_id
