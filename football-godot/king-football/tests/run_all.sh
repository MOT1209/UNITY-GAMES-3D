#!/usr/bin/env bash
# Runs every validation suite headless and prints a summary.
# Usage: tests/run_all.sh [--quick|--full] [path-to-godot]
#   --full  (default) every suite.
#   --quick every suite except the long career / performance runs listed in SLOW_SUITES
#           (minutes instead of half an hour; run --full before merging and releasing).
#   Godot is taken from the argument, else $GODOT, else `godot` on PATH.
#   Windows example: tests/run_all.sh /c/tools/godot/Godot_v4.7.2-stable_win64_console.exe
# Each suite has a hard time limit ($SUITE_TIMEOUT seconds, default 300) so a
# parse error that leaves the headless engine idle can never hang the run.
set -u
MODE=full
if [ "${1:-}" = "--quick" ] || [ "${1:-}" = "--full" ]; then
  MODE="${1#--}"
  shift
fi
GODOT="${1:-${GODOT:-godot}}"
# Suites skipped by --quick: multi-season career simulations and the database performance budget.
SLOW_SUITES=" career_longevity_validation db_performance_validation league_pyramid_validation phase12_awards_validation phase14_continental_validation career_p1_long_validation transfers_balance_validation match_quality_validation event_sim_validation "
SUITE_TIMEOUT="${SUITE_TIMEOUT:-1500}"   # the 12-season career test alone takes about 6 minutes
cd "$(dirname "$0")/.."

# B4: a fresh checkout (or a renamed project directory) has no `.godot/` global class
# cache, and every suite then dies with "Identifier X not declared" parse errors.
# Same behaviour as CI: import once before the first test run when the cache is missing.
if [ ! -f ".godot/global_script_class_cache.cfg" ]; then
  echo "no global class cache — running the editor import step first (B4)"
  "$GODOT" --headless --path . --import >/dev/null 2>&1 || true
fi

SUITES=(mobile_validation phase1_validation phase2_validation phase3_validation phase4_validation phase5_validation
        stadium_arena_validation stadiums_validation
        phaseT1_validation phaseT3_validation phaseT4_validation phaseT5_validation phaseT6_validation
        phaseT7_validation phaseT8_validation phaseT9_validation phaseT10_validation phaseT11_validation
        phaseT12_validation phase6_integration_validation localization_validation
        player_visual_validation player_v2_validation player_card_validation player_visual_integration_validation
        league_pyramid_validation laliga_2026_validation career_longevity_validation career_p1_validation career_p1_long_validation
        match_stats_validation match_analytics_validation match_event_log_validation passing_network_validation match_commentary_validation player_instructions_validation match_flow_validation phase7_localization_validation
        phase7_end_to_end_validation match_rules_validation match_restarts_validation ai_difficulty_validation
        input_system_validation gameplay_feel_validation mobile_input_validation controller_protocol_validation controller_session_validation controller_loopback_validation controller_gameplay_validation controller_page_validation controller_companion_validation two_human_validation
        phase8_tactics_validation phase9_manager_validation phase10_finance_validation phase11_world_validation
        phase12_awards_validation phase13_presentation_validation ai_attack_validation phase14_continental_validation
        db_clubs_validation db_players_validation squad_pitch_validation db_crests_validation db_kits_validation db_generation_validation db_tools_validation db_integration_validation db_migration_validation db_performance_validation
        crest_assets_validation arabic_ui_validation match_ux_validation camera_framing_validation flags_validation ui_layout_validation ui_scroll_validation screens_ux_validation controller_qr_validation career_ux_validation release_readiness_validation match_content_validation career_wizard_validation
        transfers_v2_validation ai_offers_validation listing_demand_validation transfers_ui_validation transfers_balance_validation world_save_consistency_validation career_flow_validation career_bugfix_validation dressing_room_validation matchday_manager_validation board_vision_validation club_ops_validation economy_v2_validation manager_progression_validation living_world_validation media_fans_validation relations_validation
        match_mechanics_validation advanced_mechanics_validation gameplay_core_validation team_intelligence_validation match_intelligence_validation match_quality_validation calendar_v2_validation daily_sim_validation event_sim_validation player_development_validation detailed_attributes_validation career_repair_validation scouting_manager_validation)

failed=0
total_pass=0
total_fail=0

# --- Guard 1: every tests/*_validation.tscn must be in SUITES -----------------
for f in tests/*_validation.tscn; do
  name="$(basename "$f" .tscn)"
  found=0
  for s in "${SUITES[@]}"; do [ "$s" = "$name" ] && found=1; done
  if [ $found -eq 0 ]; then
    echo ">>> $name exists in tests/ but is NOT in run_all.sh SUITES"
    failed=$((failed+1))
  fi
done

# --- Guard 2: no duplicate global class_name inside the project ---------------
dups=$(grep -rhoE --include=*.gd "^class_name[[:space:]]+[A-Za-z_][A-Za-z0-9_]*" scripts tests tools 2>/dev/null \
        | awk '{print $2}' | sort | uniq -d)
if [ -n "$dups" ]; then
  echo ">>> duplicate class_name: $dups"
  failed=$((failed+1))
else
  echo "class_name check: no duplicates"
fi

# --- Suites -------------------------------------------------------------------
echo "mode: $MODE"
for s in "${SUITES[@]}"; do
  if [ "$MODE" = "quick" ] && [[ "$SLOW_SUITES" == *" $s "* ]]; then
    echo "=== $s === (skipped in --quick)"
    continue
  fi
  echo "=== $s ==="
  started=$(date +%s)
  flags=""
  # Suites that play the full 3D engine for many seconds: a fixed 60 fps step makes them independent of machine speed
  # (ai_attack_validation failed now and then on slow CI runners: same commit, one run passed, one failed).
  case "$s" in match_mechanics_validation|match_quality_validation|ai_attack_validation) flags="--fixed-fps 60" ;; esac
  out=$(timeout "$SUITE_TIMEOUT" "$GODOT" --headless $flags --path . "res://tests/$s.tscn" 2>&1)
  code=$?
  echo "    (${s}: $(( $(date +%s) - started )) s)"
  echo "$out" | grep -E "FAIL|Validation summary|SCRIPT ERROR|Parse Error" || true
  summary=$(echo "$out" | grep -oE "[0-9]+ passed, [0-9]+ failed" | tail -1)
  if [ -n "$summary" ]; then
    total_pass=$((total_pass + $(echo "$summary" | awk '{print $1}')))
    total_fail=$((total_fail + $(echo "$summary" | awk '{print $3}')))
  else
    echo ">>> $s printed no summary line"
    [ $code -eq 0 ] && code=1
  fi
  if [ $code -eq 124 ]; then echo ">>> $s TIMED OUT after ${SUITE_TIMEOUT}s"; fi
  if [ $code -ne 0 ]; then failed=$((failed+1)); echo ">>> $s FAILED (exit $code)"; fi
done

echo "Checks: $total_pass passed, $total_fail failed"
echo "Suites failed: $failed"
exit $failed
