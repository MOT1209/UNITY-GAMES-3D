## Developer tool: measures how club balances evolve over several simulated seasons (economy inflation check).
##   godot --headless --path . res://tools/measure_economy.tscn -- [seasons] [pack]
## Prints, after every season, the median / min / max of balance / opening balance over all AI clubs, how many clubs are
## at or below zero, and the median season change. Read-only: it changes no game data.
extends Node


func _pct(sorted_values: Array, q: float) -> float:
	return float(sorted_values[mini(int(sorted_values.size() * q), sorted_values.size() - 1)])


func _ready() -> void:
	await get_tree().process_frame
	var a := OS.get_cmdline_user_args()
	var seasons := int(a[0]) if a.size() > 0 else 7
	var pack := a[1] if a.size() > 1 else "real_2025"
	var db: TeamDatabase = get_node("/root/TeamDB")
	db.load_world(pack)
	if pack != "" and db.pack_id != pack:
		push_error("measure_economy: pack '%s' was not loaded (got '%s')" % [pack, db.pack_id])
		get_tree().quit(1)
		return
	var club := "eng_leicester_city_fc" if pack == "real_2025" else ""
	if club == "":
		var clubs := db.list_teams(TeamData.Category.CLUB)
		club = clubs[0].id
	var c := CareerState.start(db, club)
	if c.pyramids.is_empty():
		c.add_default_league()
	var start := {}
	for tid in c.ledgers:
		start[tid] = int((c.ledgers[tid] as FinanceLedger).balance)
	print("clubs with a ledger: %d (pack %s, user club %s)" % [start.size(), pack, club])
	var prev := start.duplicate()
	for s in seasons:
		var t0 := Time.get_ticks_msec()
		for w in CareerState.WEEKS_PER_SEASON:
			c.advance_week()
		c.end_season()                        # pays the league prizes and parachute money: measure AFTER the settlement
		var ratios: Array = []
		var deltas: Array = []
		var broke := 0
		var below_start := 0
		var population := 0
		for tid in c.ledgers:
			if tid == club or not start.has(tid):
				continue
			var b := int((c.ledgers[tid] as FinanceLedger).balance)
			population += 1
			if b <= 0:
				broke += 1
			if b < int(start[tid]):
				below_start += 1
			if int(start[tid]) > 0:               # ratios only make sense with a positive opening balance
				ratios.append(float(b) / float(start[tid]))
				deltas.append(float(b - int(prev[tid])) / float(start[tid]))
			prev[tid] = b
		if ratios.is_empty():
			print("season %d: no AI club has a positive opening balance - ratios unavailable | clubs <= 0: %d, below start: %d / %d" % [s + 1, broke, below_start, population])
			continue
		ratios.sort()
		deltas.sort()
		print("season %d: balance/start median %.2fx, min %.2fx, p10 %.2fx, p90 %.2fx, max %.2fx | season change median %+.1f %% of start | clubs <= 0: %d, below start: %d / %d | %d s" % [
				s + 1, _pct(ratios, 0.5), float(ratios[0]), _pct(ratios, 0.1), _pct(ratios, 0.9), float(ratios[-1]),
				100.0 * _pct(deltas, 0.5), broke, below_start, population, (Time.get_ticks_msec() - t0) / 1000])
	get_tree().quit()
