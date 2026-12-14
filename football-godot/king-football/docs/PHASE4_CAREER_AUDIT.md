# Phase 4: Career Mode and Football Management audit (2026-12-14)

Base: `origin/main` at `ac68848` (merge of PR #96). Work branch: `feature/phase4-career-management`, in a separate worktree so the
uncommitted edits on `feature/career-ui-repair` (README.md, project.godot, phase1_menu.png) stay as they were.

## Method
Read the career code (`scripts/systems/career`, `transfers`, `finance`, `development`, `academy`, `scouting`, `competitions`),
`docs/FEATURE_STATUS.md` and the existing suites. A system counts as IMPLEMENTED only when a headless suite exercises it.
A system was changed only where there was evidence of a real gap. The prompt asked to rebuild many systems, but most of them are already
implemented and tested, so they were left alone.

## Inventory

| System | Status | Evidence (suite) |
|---|---|---|
| A Career core: creation, manager choice, calendar, seasons, save / load | IMPLEMENTED | `career_flow`, `career_wizard`, `scouting_manager` (manager selection), `calendar_v2`, `daily_sim`, `career_longevity` (12 seasons), `world_save_consistency`, `career_p1_long` |
| B Club management: squad, reputation, objectives | IMPLEMENTED | `squad_pitch`, `board_vision`, `living_world` |
| C Transfer market: search, offers, counters, AI transfers, history | IMPLEMENTED | `transfers_v2`, `transfers_ui`, `ai_offers`, `transfers_balance` (5 seasons), `listing_demand` |
| D Contracts: renewal, expiry, wage demands, loans, clauses | IMPLEMENTED | `transfers_v2`, `career_repair`, `career_bugfix` |
| E Finances: ledger, sponsors, broadcast, loans, sustainability rule | IMPLEMENTED (AI-club spending had a gap that is now FIXED, see below) | `economy_v2`, `phase10_finance`, `tools/measure_economy` |
| F Development and training: 40 detailed attributes, plans, sessions, fatigue | IMPLEMENTED | `detailed_attributes`, `player_development` |
| G Youth academy and scouting: weekly scouts, reports, accept / reject, promotion | IMPLEMENTED | `scouting_manager`, `player_development` (academy part) |
| H Coaching staff: six departments, market, negotiation, effects | IMPLEMENTED | `player_development`, `club_ops` |
| I Squad care: availability, injuries, suspensions, morale | IMPLEMENTED | `squad_pitch`, `relations`, `dressing_room` |
| J Board and objectives | IMPLEMENTED | `board_vision`, `phase9_manager` |
| K Competitions: pyramid, promotion / relegation, cups, continental | IMPLEMENTED | `league_pyramid`, `phase14_continental`, `calendar_v2` |
| L History: seasons, awards, trophies, hall of fame | IMPLEMENTED | `phase12_awards`, `media_fans`, `career_longevity` |
| M Career UI | IMPLEMENTED, PARTIAL per `FEATURE_STATUS.md`: the training-centre and youth-hub screens were not re-audited node by node | `career_ux`, `screens_ux`, `ui_scroll`, `ui_layout` |

Items still open in `FEATURE_STATUS.md` were not changed here: a separate youth-development coaching department, specialist-coach
influence on loans and mentoring, and tuning growth speed against real data.

## Finding fixed: AI clubs had no facility spending (BROKEN → FIXED)
Root cause. The managed club pays facility upgrades and upkeep, staff wages and academy grants, but AI clubs paid only player wages
and transfer fees. `Facilities.ai_develop` already existed (comment: "AI clubs use `ai_develop` with the same costs") and had a unit
test, but nothing in the career called it. `FEATURE_STATUS.md` listed this as "NOT DONE in C2: … AI clubs developing facilities". As a
result AI balances only grew.

Change (no economic constants were altered):
* `CareerState._ai_facilities_week()` runs in the weekly `club_ops` step for every AI club. It calls `Facilities.ai_develop` and pays
  the same `Facilities.weekly` upkeep as the user's club.
* `Facilities.ai_develop` got a second condition: an AI club invests only surplus. After the upgrade the balance must still be at or
  above its career-start (`opening_balance`). A first version without this condition drained all 7 fictional-world AI clubs to
  0.40x after 7 seasons (their unchanged baseline was 1.16x), so the condition was added because of that measurement.
* `CareerState.ai_facilities` stores one `Facilities` per AI club. It is saved under the optional key
  `ai_facilities: {club_id: {levels: {kind: int}, queue: [{kind, weeks_left, cost}]}}`. Saves from before Phase 4 have no key and load
  with every AI club at level 1. Malformed entries are skipped.
* `take_job` now swaps facilities: the old club keeps its facilities (they become AI facilities) and the manager takes over the new
  club's. Before this change, the facilities followed the manager.
* AI facility levels have no gameplay effect yet; they only cost money. Wiring the AI stadium level into matchday income would add
  income back, so it was left out.

Measurement: `tools/measure_economy.tscn -- 7 <pack>`, one deterministic run per pack. Ratio = balance / opening balance after each
season's `end_season()`. The before numbers for the real pack are from `FEATURE_STATUS.md` (2026-11-28, same tool and pack). The
fictional baseline was measured on a clean checkout of `ac68848`.

Real pack (`real_2025`, 297 AI clubs):

| Season | Before: median | After: median | After: min / p10 / p90 / max | After: clubs below start | Clubs <= 0 |
|---|---|---|---|---|---|
| 1 | 1.28x | 1.15x | 1.00 / 1.04 / 1.85 / 2.56 | 0 | 0 |
| 3 | 1.92x | 1.19x | 0.72 / 1.03 / 3.47 / 4.25 | 13 | 0 |
| 5 | 2.65x | 1.62x | 0.84 / 1.04 / 3.49 / 4.80 | 10 | 0 |
| 7 | 3.33x (min 1.03, p90 7.39, max 9.25) | 2.07x | 0.83 / 1.03 / 3.95 / 5.94 | 11 | 0 |

Fictional world (7 AI clubs), season 7: before median 1.16x (min 0.84, max 1.18); after median 1.01x (min 0.85, max 1.05); no club at or
below zero.

Verdict: on the real pack, growth is cut by about a third at the median and roughly in half at the top. The fictional world, which was
already balanced, stays balanced. No club goes bankrupt. Balances still rise from season 4 onward, because once a club's facilities are
complete the only remaining sink is upkeep. Possible next sink: AI staff wages, which the managed club pays and AI clubs do not. That
needs a design decision on the size of the wages, so it was not added.

## Tests
New checks:
* `club_ops_validation` 64 / 64: an AI club without surplus does not invest; in the career week a rich AI club invests in facilities; the user's club is not run as an AI club; AI
  facilities survive save / load; a pre-Phase-4 save loads.
* `phase9_manager_validation` 26 / 26: facilities stay with their club when the manager moves.

Quick suite: see the PR description. The run was started on the unchanged tree, but the edits were made while it was in its first
suites, so its results describe the changed code.
