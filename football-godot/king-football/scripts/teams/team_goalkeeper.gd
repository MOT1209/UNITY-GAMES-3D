class_name TeamGoalkeeper
extends TeamPlayer

## Goalkeeper AI: guards the line, reads shots, dives, catches and throws the
## ball back out.
##
## Adapted to the project's ball contract (Phase 3 / 4):
##   - the ball is found through the `BallController.BALL_GROUP` group, so the
##     keeper works with the real match ball,
##   - a caught ball is HELD with forces only — it is never frozen, never
##     teleported and its velocity is never written; the hands absorb it with
##     one mass-scaled impulse and a spring keeps it there,
##   - a release is a normal `apply_kick()` impulse.
##
## States: GUARD → DIVE / HOLD → RECOVER.

signal dived(side: int)
signal ball_caught
signal ball_released

enum State { GUARD, DIVE, HOLD, RECOVER }

## Half of the goal width the keeper stays inside (m).
@export var goal_half_width := 3.66
## How far in front of the goal line the keeper stands at rest (m). The goal
## structure itself reaches ~2 m in front of the line, so the keeper has to
## stay clear of it.
@export var guard_depth := 2.6
## Walking speed of the keeper (m/s).
@export var move_speed := 5.5
## Maximum dive length (m).
@export var dive_distance := 3.0
## Fastest ball (m/s) the keeper can still hold, x his rating factor (Phase M2: 22 -> 30, shots now leave the foot at 23-32 m/s).
@export var catch_speed_limit := 30.0
## Phase 1: time (s) from the shot leaving the foot to the keeper's first move, / his rating factor (0.22 s at 1.0,
## 0.18 s for the best keeper). Before, he read the shot on its first frame with a perfect prediction.
@export var reaction_time := 0.22
## Phase 1: sideways dive speed (m/s), x his rating factor: a full 3 m dive takes ~0.45 s. Before, the dive lasted
## the ball's flight time (min 0.25 s), so he covered 3 m at up to 12 m/s and reached every shot he could see.
@export var dive_speed := 6.5
## Phase 1: share of the catch speed limit left at full stretch: a shot reached at the end of a dive is parried by the
## physics (a rebound), a shot near his body is still held. Before, every shot under 30-37 m/s was held (0 parries).
@export var stretch_catch_share := 0.45
## How long the keeper holds the ball before throwing it out (s).
@export var hold_time := 1.0
## Speed of the throw (m/s).
@export var throw_speed := 15.0
## Catching reach around the keeper (m).
@export var catch_reach := 0.95
## Ball height above the ground that counts as a high catch (m).
@export var catch_high_height := 1.3
## Hold spring: pull toward the hands (N per metre) and damping (N per m/s).
@export var hold_pull := 40.0
@export var hold_damping := 8.0
@export var hold_max_force := 40.0
## Where the hands are, relative to the keeper.
@export var hold_height := 1.0
@export var hold_forward := 0.55

## Penalty kick (shoot-out): the keeper stays at his line depth instead of coming out, and dives
## to `penalty_guess` (world x direction: -1 / +1, 0 = stays in the middle) the moment the ball is
## struck — keepers commit before they can read the shot.
var penalty_mode := false
var penalty_guess := 0

var state := State.GUARD
var ball: BallController
var _timer := 0.0
var _dive_from := Vector3.ZERO
var _dive_to := Vector3.ZERO
var _dive_t := 0.0
var _react_cooldown := 0.0
var _react_left := -1.0
## Phase 2: seconds the keeper is still "set" after biting on a fake shot (he cannot start reading a shot meanwhile).
var _planted := 0.0
var fake_bites := 0          # Phase 1: reaction still running for the shot in flight (s); < 0 = none
## Phase 2: set each tick by `MatchAIDriver` while an opponent runs at goal with nobody in the way (narrow the angle).
var one_on_one := false
var gk_visual: GoalkeeperVisual
## Optional per-player ratings (MatchManager sets it). Without it the keeper
## behaves exactly as tuned (factor 1.0), so the demo scene is unchanged.
var attribute_modifiers: AttributeModifiers


## Goalkeeping rating scale 0.75–1.25 around the tuned values.
func _gk_factor() -> float:
	if attribute_modifiers == null:
		return 1.0
	return clampf(attribute_modifiers.goalkeeping_factor(), 0.75, 1.25)


## Puts the keeper back on his line for a restart (kick-off after a goal or at
## half-time, when the teams change ends). `facing_z` < 0 faces -Z.
func reset_to(home_pos: Vector3, facing_z: float) -> void:
	home = home_pos
	global_position = home_pos
	velocity = Vector3.ZERO
	rotation.y = 0.0 if facing_z < 0.0 else PI
	state = State.GUARD
	one_on_one = false
	_react_cooldown = 0.0
	_react_left = -1.0
	_timer = 0.0


func _ready() -> void:
	gk_visual = visual as GoalkeeperVisual
	if gk_visual != null:
		gk_visual.action_finished.connect(_on_action_finished)


## +1 when the keeper's own goal is at +Z, -1 when it is at -Z.
func _goal_sign() -> float:
	if is_zero_approx(home.z):
		return 1.0
	return signf(home.z)


func _physics_process(delta: float) -> void:
	_find_ball()
	if ball == null:
		return
	_react_cooldown = maxf(0.0, _react_cooldown - delta)
	_planted = maxf(0.0, _planted - delta)
	match state:
		State.GUARD:
			_guard(delta)
		State.DIVE:
			_dive_step(delta)
		State.HOLD:
			_hold(delta)
		State.RECOVER:
			pass


## Caches the match ball (the project's `BallController`, group
## `football_ball`).
func _find_ball() -> void:
	if ball != null and is_instance_valid(ball):
		return
	var found := get_tree().get_nodes_in_group(&"football_ball")
	ball = found[0] as BallController if found.size() > 0 else null


# --- GUARD --------------------------------------------------------------------

func _guard(delta: float) -> void:
	var gs := _goal_sign()
	var goal_z := gs * FootballPitch.PITCH_LENGTH * 0.5
	var bp := ball.global_position
	# The closer the ball is to the goal, the further the keeper comes out.
	var closeness := clampf(1.0 - absf(bp.z - goal_z) / (FootballPitch.PITCH_LENGTH * 0.5),
			0.0, 1.0)
	var tx := clampf(bp.x * 0.22, -goal_half_width + 0.5, goal_half_width - 0.5)
	var tz := goal_z - gs * (guard_depth + (0.0 if penalty_mode else closeness * 2.5))
	if not penalty_mode:
		var depth := guard_depth + closeness * 2.5
		if one_on_one:
			# narrow the angle: come off the line towards the carrier, at most ONE_ON_ONE_DEPTH m (never a blind rush)
			var ball_dist := Vector2(bp.x, bp.z - goal_z).length()
			depth = clampf(ball_dist * 0.4, depth, ONE_ON_ONE_DEPTH)
		var g := guard_target(bp, goal_z, gs, goal_half_width, depth)
		tx = g.x
		tz = g.z
	var to := Vector3(tx, 0.0, tz) - position
	to.y = 0.0
	velocity = Vector3.ZERO
	if to.length() > 0.05:
		velocity = to.normalized() * move_speed
		move_and_slide()
	if gk_visual != null:
		gk_visual.set_speed(velocity.length())

	# Face the ball (smoothly — a dive must not snap the body around).
	var look := bp - global_position
	look.y = 0.0
	if look.length() > 0.5:
		rotation.y = lerp_angle(rotation.y, atan2(-look.x, -look.z), 1.0 - exp(-8.0 * delta))

	_check_catch()
	_read_shot(delta)


## Phase 2 positioning: the keeper stands on the bisector of the angle the ball sees between the two posts, `depth` m
## off the line (the classic "narrow the angle" spot: from wide he covers the near post, centrally he stays central).
## Before, he stood at 0.22 x the ball's x whatever the angle. x stays inside the posts (0.3 m in).
const ONE_ON_ONE_DEPTH := 7.0


static func guard_target(ball: Vector3, goal_z: float, gs: float, half_width: float, depth: float) -> Vector3:
	var z := goal_z - gs * depth
	var a := Vector3(-half_width, 0.0, goal_z) - Vector3(ball.x, 0.0, ball.z)
	var b := Vector3(half_width, 0.0, goal_z) - Vector3(ball.x, 0.0, ball.z)
	var limit := half_width - 0.3
	if a.length() < 0.01 or b.length() < 0.01:
		return Vector3(clampf(ball.x, -limit, limit), 0.0, z)
	var bis := (a.normalized() + b.normalized())
	if absf(bis.z) < 0.001 or (ball.z - z) * gs > 0.0:
		return Vector3(clampf(ball.x, -limit, limit), 0.0, z)    # ball level with or behind the spot: mirror it
	var s := (z - ball.z) / bis.z
	return Vector3(clampf(ball.x + bis.x * s, -limit, limit), 0.0, z)


## Where the ball in flight crosses the keeper's plane: {t, px} — empty when it is no shot on this goal (slow, away,
## wide, over the bar) or it arrives too soon / too late to react to.
func _predict_shot() -> Dictionary:
	var gs := _goal_sign()
	var v := ball.linear_velocity
	if v.z * gs < 7.0:
		return {}       # not a shot towards this goal
	var t := (position.z - ball.global_position.z) / v.z
	if t < 0.03 or t > 1.1:
		return {}       # too late or too far away to react
	var px := ball.global_position.x + v.x * t
	# Phase 2: a curled shot (sidespin, BallController Magnus) bends while it flies. The keeper allows for part of the
	# bend — the better the keeper, the more (0.45 .. 0.85 of it); the rest of the curl is what beats him.
	if ball.config != null and ball.config.magnus_coefficient > 0.0 and absf(ball.angular_velocity.y) > 0.5:
		var lat := Vector3.UP.cross(Vector3(v.x, 0.0, v.z)) * (ball.config.magnus_coefficient * ball.angular_velocity.y)
		px += 0.5 * lat.x * t * t * clampf(0.45 + 0.35 * (_gk_factor() - 0.5), 0.45, 0.85)
	var py := ball.global_position.y + v.y * t - 0.5 * 9.8 * t * t
	py = maxf(py, 0.11)    # the ball rolls / bounces on the grass instead of sinking
	if absf(px) > goal_half_width + 1.0 or py > 2.7:
		return {}       # wide or over the bar
	return {"t": t, "px": px}


## Reads the shot and decides whether to dive. Phase 1: the keeper needs `reaction_time` before he moves, and then reads
## the ball where it is by then (a deflection on the way is seen); a shot that arrives first beats him.
func _read_shot(delta: float) -> void:
	if _react_cooldown > 0.0 or _planted > 0.0:
		return
	var shot := _predict_shot()
	if shot.is_empty():
		_react_left = -1.0
		return
	if penalty_mode:
		_react_cooldown = 1.2
		if penalty_guess == 0:
			return                                   # stays up in the middle
		var reach_p := dive_distance * _gk_factor()
		_start_dive(float(penalty_guess), reach_p, clampf(float(shot["t"]), 0.25, 0.6), position.x + float(penalty_guess) * reach_p, position.z)
		return
	if _react_left < 0.0:
		_react_left = reaction_time / _gk_factor()
		return
	_react_left -= delta
	if _react_left > 0.0:
		return
	_react_left = -1.0
	_react_cooldown = 1.2
	var px: float = shot["px"]
	var dx := px - position.x
	if absf(dx) < 0.55:
		return          # straight at the keeper: stand and block
	var reach := dive_distance * _gk_factor()
	var dist := clampf(dx, -reach, reach)
	_start_dive(signf(dx), dist, maxf(absf(dist) / (dive_speed * _gk_factor()), 0.2), px, position.z)


## Phase 2: the keeper bought a fake shot — he sets himself and needs 0.4 s / rating before he can read the real one.
func on_fake_shot() -> void:
	_planted = 0.4 / _gk_factor()
	fake_bites += 1


## Starts the dive towards the predicted intercept point.
##
## The keeper dives ALONG his line (sideways), which is what a real keeper
## does: the shot is read where it crosses his plane, and he moves sideways
## to meet it there. He never lunges forward into his own goal.
func _start_dive(dir_world_x: float, dist: float, dur: float,
		target_x: float, target_z: float) -> void:
	state = State.DIVE
	_dive_from = position
	var reach := dive_distance * _gk_factor()
	var dx := clampf(target_x - position.x, -reach, reach)
	_dive_to = position + Vector3(dx, 0.0, 0.0)
	_dive_t = 0.0
	_timer = dur
	# The keeper's right is +X when facing -Z (goal at +Z).
	var keeper_right := dir_world_x * (1.0 if _goal_sign() > 0.0 else -1.0)
	var side := 1 if keeper_right > 0.0 else -1
	if gk_visual != null:
		gk_visual.dive(side)
	dived.emit(side)


func _dive_step(delta: float) -> void:
	_dive_t += delta
	var k := clampf(_dive_t / _timer, 0.0, 1.0)
	position = _dive_from.lerp(_dive_to, 1.0 - pow(1.0 - k, 2.0))
	_check_catch()
	if state == State.DIVE and gk_visual != null and not gk_visual.is_acting():
		state = State.GUARD


# --- Catching & holding -------------------------------------------------------

func _check_catch() -> void:
	if ball == null or state == State.HOLD:
		return
	var d := ball.global_position - global_position
	if Vector2(d.x, d.z).length() > catch_reach or d.y > 2.2:
		return
	var limit := catch_speed_limit * _gk_factor()
	if state == State.DIVE:          # Phase 1: at full stretch only a slow ball is held
		var stretch := clampf(absf(position.x - _dive_from.x) / maxf(dive_distance * _gk_factor(), 0.01), 0.0, 1.0)
		limit *= lerpf(1.0, stretch_catch_share, stretch)
	if ball.linear_velocity.length() > limit:
		return          # too fast to hold — the physics parries it
	var v := ball.linear_velocity
	if v.length() > 0.5 and v.z * _goal_sign() <= 0.0:
		return          # travelling away from this goal: not ours to catch
	_catch(ball.global_position.y)


## Puts the ball into the keeper's hands. The ball keeps simulating — it is
## only slowed down by forces, never frozen and never moved by script.
func _catch(by: float) -> void:
	state = State.HOLD
	_timer = hold_time
	# The hands absorb the ball: one mass-scaled impulse cancels its motion
	# (a physical impulse, not a velocity write).
	ball.apply_impulse(-ball.linear_velocity * ball.mass)
	if gk_visual != null:
		if by > catch_high_height:
			gk_visual.catch_high()
		else:
			gk_visual.catch_low()
	ball_caught.emit()


## Holds the ball at the hands with a spring + damper.
func _hold(delta: float) -> void:
	var hands := global_position + Vector3.UP * hold_height \
		+ (-global_transform.basis.z) * hold_forward
	var to_hands := hands - ball.global_position
	var force := to_hands * hold_pull - ball.linear_velocity * hold_damping
	force = force.limit_length(hold_max_force)
	ball.sleeping = false
	ball.apply_force(force)
	_timer -= delta
	if _timer <= 0.0:
		_release()


## Throws the ball back into play.
func _release() -> void:
	if gk_visual != null:
		gk_visual.throw_ball()
	state = State.RECOVER
	_react_cooldown = 1.5
	var out := Vector3(0.35 * signf(-global_position.x), 0.0, -_goal_sign()).normalized()
	ball.apply_kick(out, throw_speed, 3.0)
	ball_released.emit()


func _on_action_finished() -> void:
	if state == State.RECOVER:
		state = State.GUARD
