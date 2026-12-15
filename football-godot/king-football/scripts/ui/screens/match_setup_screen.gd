extends HubScreen

## Match Setup (Friendly): teams, stadium, duration, difficulty, conditions.
## Start in the real 3D engine or simulate instantly.

var _home := 0
var _away := 1
var _duration := maxi(0, MatchSetup.ALLOWED_DURATIONS.find(int(GameSettings.get_value("quick_match", "duration"))))
var _difficulty := maxi(0, MatchSetup.DIFFICULTIES.find(str(GameSettings.get_value("quick_match", "difficulty"))))
var _human := 0
var _weather := 0
var _time := 0
var _switch := -1          # -1 = the saved setting
var _stadium := 0          # 0 = the home club's stadium, then StadiumCatalog.STADIUMS in order
var _ball := 0             # index into BallCatalog.BALLS


func build() -> void:
	add_child(UIKit.title(Loc.t("SETUP_MATCH_SETUP_FRIENDLY")))
	if MatchSave.exists():
		var resume := UIKit.button(Loc.t("MATCH_LOAD_RESUME"), _resume_saved, 240)
		resume.name = "ResumeSaved"
		add_child(resume)
	var teams := team_names()
	if teams.size() < 2:
		add_child(UIKit.empty_state(Loc.t("SETUP_AT_LEAST_TWO_TEAMS_ARE_NEEDED")))
		return
	if app().user_team_id != "" and _home == 0:
		_home = maxi(0, team_names().find(db().get_team(app().user_team_id).display_name))
	_away = clampi(_away, 0, teams.size() - 1)
	if _away == _home:
		_away = (_home + 1) % teams.size()
	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 14)
	grid.add_theme_constant_override("v_separation", 8)
	grid.add_child(UIKit.label(Loc.t("SETUP_HOME_TEAM"), 15, UIKit.MUTED))
	var ho := UIKit.option(teams, _home, func(i: int) -> void: _home = i)
	ho.name = "HomeOption"
	grid.add_child(ho)
	grid.add_child(UIKit.label(Loc.t("SETUP_AWAY_TEAM"), 15, UIKit.MUTED))
	var ao := UIKit.option(teams, _away, func(i: int) -> void: _away = i)
	ao.name = "AwayOption"
	grid.add_child(ao)
	grid.add_child(UIKit.label(Loc.t("SETUP_STADIUM"), 15, UIKit.MUTED))
	var stadiums: Array = [Loc.t("SETUP_STADIUM_HOME")]
	for sid in StadiumCatalog.ids():
		stadiums.append(StadiumCatalog.display_name(sid))
	var so := UIKit.option(stadiums, _stadium, func(i: int) -> void: _stadium = i)
	so.name = "StadiumOption"
	grid.add_child(so)
	grid.add_child(UIKit.label(Loc.t("SETUP_BALL"), 15, UIKit.MUTED))
	var bo := UIKit.option(BallCatalog.ids().map(func(b: String) -> String: return BallCatalog.display_name(b)), _ball,
			func(i: int) -> void: _ball = i)
	bo.name = "BallOption"
	grid.add_child(bo)
	grid.add_child(UIKit.label(Loc.t("SETUP_DURATION_REAL_MINUTES"), 15, UIKit.MUTED))
	var durations: Array = MatchSetup.ALLOWED_DURATIONS.map(func(d: int) -> String: return Loc.f("SETUP_MINUTES", d))
	var dop := UIKit.option(durations, _duration, func(i: int) -> void:
		_duration = i
		GameSettings.set_value("quick_match", "duration", MatchSetup.ALLOWED_DURATIONS[i]))
	dop.name = "DurationOption"
	grid.add_child(dop)
	grid.add_child(UIKit.label(Loc.t("SETUP_DIFFICULTY"), 15, UIKit.MUTED))
	var dif := UIKit.option(Loc.enum_names("DIFFICULTY", MatchSetup.DIFFICULTIES), _difficulty, func(i: int) -> void:
		_difficulty = i
		GameSettings.set_value("quick_match", "difficulty", MatchSetup.DIFFICULTIES[i]))
	dif.name = "DifficultyOption"
	grid.add_child(dif)
	grid.add_child(UIKit.label(Loc.t("SETUP_YOU_CONTROL"), 15, UIKit.MUTED))
	grid.add_child(UIKit.option(Loc.enum_names("SIDE", MatchSetup.SIDES), _human, func(i: int) -> void: _human = i))
	grid.add_child(UIKit.label(Loc.t("SETTINGS_SWITCH_MODE"), 15, UIKit.MUTED))
	if _switch < 0:
		_switch = maxi(GameSettings.SWITCH_MODES.find(str(GameSettings.get_value("match", "switch_mode"))), 0)
	var sw := UIKit.option(GameSettings.SWITCH_MODES.map(func(m: String) -> String: return Loc.enum_name("SWITCHMODE", m)),
			_switch, func(i: int) -> void: _switch = i)
	sw.name = "SwitchModeOption"
	grid.add_child(sw)
	grid.add_child(UIKit.label(Loc.t("SETUP_WEATHER"), 15, UIKit.MUTED))
	grid.add_child(UIKit.option([Loc.t("SETUP_CLEAR"), Loc.t("SETUP_RAIN"), Loc.t("SETUP_FOG")], _weather, func(i: int) -> void: _weather = i))
	grid.add_child(UIKit.label(Loc.t("SETUP_TIME_OF_DAY"), 15, UIKit.MUTED))
	grid.add_child(UIKit.option([Loc.t("SETUP_DAY"), Loc.t("SETUP_DUSK"), Loc.t("SETUP_NIGHT")], _time, func(i: int) -> void: _time = i))
	add_child(UIKit.panel(grid))
	var bar := UIKit.hbox(8)
	var start := UIKit.button(Loc.t("SETUP_START_MATCH_3D"), _start, 170)
	start.name = "StartMatch"
	bar.add_child(start)
	var quick := UIKit.button(Loc.t("SETUP_QUICK_SIMULATE"), _quick, 150)
	quick.name = "QuickSim"
	bar.add_child(quick)
	add_child(bar)


func make_setup() -> MatchSetup:
	var s := MatchSetup.new()
	s.home_id = team_id_at(_home)
	s.away_id = team_id_at(_away)
	s.duration_minutes = MatchSetup.ALLOWED_DURATIONS[_duration]
	s.difficulty = _difficulty
	s.stadium_id = StadiumCatalog.HOME if _stadium <= 0 else StadiumCatalog.ids()[clampi(_stadium - 1, 0, StadiumCatalog.ids().size() - 1)]
	s.ball_id = BallCatalog.ids()[clampi(_ball, 0, BallCatalog.ids().size() - 1)]
	s.human_side = MatchSetup.SIDES[_human]
	if _switch >= 0:
		s.switch_mode = GameSettings.SWITCH_MODES[_switch]
	s.conditions = {"weather": ["clear", "rain", "fog"][_weather], "time_of_day": ["day", "dusk", "night"][_time]}
	s.rng_seed = randi()
	return s


## Continues the saved in-progress match (validated first; a damaged save falls back to the backup).
func _resume_saved() -> void:
	var r := MatchSave.read(db())
	if not r["ok"]:
		say("%s: %s" % [Loc.t("MATCH_LOAD_NONE"), r["errors"][0] if not (r["errors"] as Array).is_empty() else ""], true)
		return
	if r["recovered"]:
		say(Loc.t("MATCH_LOAD_RECOVERED"))
	get_node("/root/GameManager").resume_saved_match(r["data"])


func _start() -> void:
	var err: String = app().play_match(make_setup())
	if err != "":
		say(err, true)


func _quick() -> void:
	var s := make_setup()
	var problems := s.validate(db())
	if not problems.is_empty():
		say(problems[0], true)
		return
	var rng := RandomNumberGenerator.new()
	rng.seed = s.rng_seed
	var hr: int = db().get_team_rating(s.home_id) + 4
	var ar: int = db().get_team_rating(s.away_id)
	var hg: int = app()._goals(rng, hr - ar)
	var ag: int = app()._goals(rng, ar - hr)
	say("%s %s %s" % [db().get_team(s.home_id).display_name, Loc.score(hg, ag), db().get_team(s.away_id).display_name])
