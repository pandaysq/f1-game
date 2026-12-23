# gdlint: disable=max-file-lines
class_name Car
extends RigidBody3D
## Open-wheel car physics (Phase 1): custom raycast-suspension vehicle.
##
## Emitted when R (reset) was requested and the car needs a track reference.
signal reset_requested
## Body origin sits at wheel-attach plane height; center of mass is offset
## down per vehicle.json. The physics step comes from delta (60 or 120 Hz).
## All constants come from assets/data/vehicle.json. See docs/PHYSICS.md
## for formulas and units.

const KERB_DECAY_PER_S := 3.0

## Set by tests / replay code to drive the car deterministically.
## Dictionary with keys: throttle, brake, steer [-1..1], nitro, shift_up,
## shift_down. When non-null, real input is ignored.
var external_input: Variant = null

## Aero context (Phase 2), set each tick by the race session or tests:
## - aero_wake_df   0..1 dirty air depth (short range) -> downforce loss
## - aero_wake_drag  0..1 slipstream depth (long range) -> drag cut
## Active aero (0.12.0, F1 2026): Corner Mode keeps both wings loaded,
## Straight Mode sheds front/rear downforce and drag. The car switches
## automatically from throttle/brake/steer unless aero_auto is disabled.
var aero_wake_df: float = 0.0
var aero_wake_drag: float = 0.0
var aero_mode: String = "corner"
var aero_auto: bool = true
## Legacy 0.2-0.11 flag: true forces Straight Mode in _apply_aero().
var drs_active: bool = false
## Overtake Mode (0.12.0): a 0.5 MJ battery spent as extra thrust while the
## race director says a pass is available. Requested by the driver each tick.
var overtake_requested: bool = false
var overtake_active: bool = false
var overtake_left_mj: float = 0.0

## Last gathered input dict — audio/HUD read what the driver actually asked
## for (nitro state lives here for touch and keyboard alike).
var last_input: Dictionary = {}
## Nitro boost (0.5.0): thrust while held and the tank has charge; the tank
## drains while boosting and refills while idle. Data: vehicle.json "nitro".
var nitro_active: bool = false
var nitro_left: float = 0.0

var data: Dictionary = {}
var powertrain: Powertrain
var assists_on: Dictionary = {}

var sim_time: float = 0.0
var steering_angle: float = 0.0
var wheel_spin: Array[float] = [0.0, 0.0, 0.0, 0.0]  # FL FR RL RR [rad/s]
var wheel_contacts: Array[bool] = [false, false, false, false]
var wheel_loads: Array[float] = [0.0, 0.0, 0.0, 0.0]
var wheel_slip_ratios: Array[float] = [0.0, 0.0, 0.0, 0.0]
var wheel_slip_angles: Array[float] = [0.0, 0.0, 0.0, 0.0]
var wheel_fx: Array[float] = [0.0, 0.0, 0.0, 0.0]
var wheel_fy: Array[float] = [0.0, 0.0, 0.0, 0.0]
var wheel_vf: Array[float] = [0.0, 0.0, 0.0, 0.0]
# Kerb rumble intensity 0..1 (smoothed); main.gd maps it to camera shake.
var kerb_level := 0.0

## Weather (0.10.0): tyre compound ("slick" / "inter" / "wet") and the
## track wetness 0..1. Both default to the untouched 0.9.0 physics
## (slick on a dry track = multiplier exactly 1.0). Race setup / main
## sets them per race; TyreCompound turns them into grip / wear factors.
var compound: String = TyreCompound.DEFAULT_COMPOUND
var track_wetness := 0.0
## Race-only wear scale (0.14.0): pit-stop races use a higher rate so a
## stint actually matters over a short sprint. 1.0 = the old behaviour.
var wear_rate_mult := 1.0
## Pit limiter target in m/s (0 = disabled). The physics step cuts throttle
## and adds brake when the car is over the target; steering stays live.
var pit_limiter_mps := 0.0
## Fuel (0.18.0): carried mass, burned per metre scaled by throttle; an empty
## tank drops engine output to fuel.empty_power_scale. setup_fuel() arms it.
var fuel_enabled := false
var fuel_left := 0.0
var fuel_start := 0.0
var fuel_per_meter := 0.0
## Damage (0.18.0): 0..1 per component from contacts; repaired in the pits.
var damage_front_wing := 0.0
var damage_floor := 0.0
var damage_suspension := 0.0

# dynamic (relaxation-length) slip states per wheel
var _slip_lon_state: Array[float] = [0.0, 0.0, 0.0, 0.0]
var _slip_lat_state: Array[float] = [0.0, 0.0, 0.0, 0.0]
# Smoothed visual suspension travel / steering (0.10.5): the raw raycast
# length changes every physics tick on bumps and kerbs; feeding it straight
# into WheelHolder.position made the wheels visibly shake ("drunk").
var _visual_compression: Array[float] = [0.0, 0.0, 0.0, 0.0]
var _visual_steer := 0.0

## Last suspension-ray length per wheel (audit A2): the per-frame wheel
## visuals reuse the physics tick's ray instead of casting four extra
## rays every rendered frame.
var _ray_dist: Array[float] = [1.0, 1.0, 1.0, 1.0]
# per-wheel tire wear 0..1 (race-long) and the surface probe stored from
# the suspension raycast (grip / surface name of the ground under the wheel)
var _wear: Array[float] = [0.0, 0.0, 0.0, 0.0]
var _surf_grips: Array[float] = [1.0, 1.0, 1.0, 1.0]
var _surf_names: Array[String] = ["asphalt", "asphalt", "asphalt", "asphalt"]

var _wheel_local_pos: Array[Vector3] = []
var _front_mask: Array[bool] = [true, true, false, false]
var _driven_mask: Array[bool] = [false, false, true, true]
# rate-limited traction-control cut factor (0 = no cut): a static slip
# threshold + gain creates a thrust-slip-pitch limit cycle (~10 Hz hop)
# at full throttle near the grip limit; slewing the cut rate-limits the
# loop energy instead of pumping it
var _tc_cut: float = 0.0
var _tires: Dictionary
var _susp: Dictionary
var _aero: Dictionary
var _assist_params: Dictionary
var _steer_params: Dictionary
var _brakes: Dictionary
var _nitro_cfg: Dictionary
var _engine_cfg: Dictionary
var _kerb_cfg: Dictionary
var _mass := 750.0
# per-tick JSON constants, cached at setup (0.10.2 fps triage)
var _wheel_radius_m := 0.33
var _wheel_spin_inertia := 0.9
var _steer_max := 0.55
var _steer_min := 0.09
var _steer_top := 80.0
var _steer_rate := 4.5
var _steer_gain := 0.35
var _susp_rest := 0.25
var _susp_spring := 120000.0
var _susp_damper := 8000.0
var _susp_arb := 18000.0
var _brake_max := 4000.0
var _brake_bias := 0.58
var _nitro_min_speed := 2.0
var _nitro_thrust := 3600.0
var _wake_drag_cut := 0.35
var _wake_df_loss := 0.12
var _wake_dirty_rear := 0.8
var _drag_coeff := 0.48
var _front_wing_cf := 0.45
var _rear_wing_cf := 0.55
var _aero_modes: Dictionary = {}
var _overtake_capacity_mj := 0.5
var _overtake_thrust := 1200.0
var _overtake_min_speed := 30.0
var _overtake_regen_brake := 0.08
var _overtake_regen_coast := 0.004
# Re-arm threshold: without it an empty battery held on a straight would
# re-fire every few ticks, stuttering the boost and the HUD badge.
var _overtake_restart_mj := 0.01
var _aero_straight_time := 0.0
var _stability_yaw_gain := 2.5
var _stability_damper_gain := 5000.0
var _stability_torque_max := 5000.0
# Grip-aware steering assist (0.10.5): full lock never asks the front axle
# for more lateral force than the tires can realistically make. Without it
# the player's raw 0.25 rad at 180 km/h overheats the front slip angle
# (1.2+ rad measured) and the car plows instead of turning.
var _wheelbase := 3.1
var _steer_assist_grip := 0.90
var _steer_assist_margin := 0.10
var _steer_assist_min_speed := 8.0
# Tuning (0.17.0): pristine constants cached in _ready so apply_tuning() can
# combine garage setup + career upgrades from the same base every time.
var _base_mass := 750.0
var _base_com_y := -0.30
var _base_susp_spring := 120000.0
var _base_susp_damper := 8000.0
var _base_susp_arb := 18000.0
var _base_brake_max := 4000.0
var _base_brake_bias := 0.58
var _base_drag_coeff := 0.48
var _base_front_wing_cf := 0.45
var _base_rear_wing_cf := 0.55
var _base_rr_coeff := 0.013
var _setup_grip_mult := 1.0
var _setup_rr_mult := 1.0
var _upgrade_wear_mult := 1.0
var _fuel_cfg: Dictionary = {}
var _damage_cfg: Dictionary = {}
var _fuel_mass_accum := 0.0
var _upgrade_mass_delta := 0.0
# cached damage multipliers (recomputed on impact / repair, read per tick)
var _dmg_front_df := 1.0
var _dmg_rear_df := 1.0
var _dmg_drag := 1.0
var _dmg_grip := 1.0


func _ready() -> void:
	var text := FileAccess.get_file_as_string("res://assets/data/vehicle.json")
	data = JSON.parse_string(text) as Dictionary
	_tires = data.get("tires", {})
	_susp = data.get("suspension", {})
	_aero = data.get("aero", {})
	_assist_params = data.get("assists", {})
	_steer_params = data.get("steering", {})
	_brakes = data.get("brakes", {})
	_nitro_cfg = data.get("nitro", {})
	_engine_cfg = data.get("engine", {})
	_kerb_cfg = data.get("kerb", {})
	_fuel_cfg = data.get("fuel", {})
	_damage_cfg = data.get("damage", {})
	_mass = float(data.get("mass_kg", 750.0))
	# 120 Hz hot path: read every JSON constant once instead of per tick
	_wheel_radius_m = float(data.get("wheel", {}).get("radius_m", 0.33))
	_wheel_spin_inertia = float(data.get("wheel", {}).get("spin_inertia_kg_m2", 0.9))
	_steer_max = float(_steer_params.get("max_angle_rad", 0.55))
	_steer_min = float(_steer_params.get("min_angle_at_top_speed_rad", 0.09))
	_steer_top = float(_steer_params.get("top_speed_for_min_rad", 80.0))
	_steer_rate = float(_steer_params.get("rate_rad_per_s", 4.5))
	_steer_gain = float(_assist_params.get("steering_assist_speed_gain", 0.35))
	_steer_assist_grip = float(_steer_params.get("assist_grip_fraction", 0.90))
	_steer_assist_margin = float(_steer_params.get("assist_slip_margin_rad", 0.10))
	_steer_assist_min_speed = float(_steer_params.get("assist_min_speed_mps", 8.0))
	_stability_damper_gain = float(_assist_params.get("stability_damper_gain", 5000.0))
	_stability_torque_max = float(_assist_params.get("stability_torque_max_nm", 5000.0))
	_susp_rest = float(_susp.get("rest_length_m", 0.25))
	_susp_spring = float(_susp.get("spring_rate_n_per_m", 120000.0))
	_susp_damper = float(_susp.get("damper_n_s_per_m", 8000.0))
	_susp_arb = float(_susp.get("anti_roll_bar_n_per_m", 18000.0))
	_brake_max = float(_brakes.get("max_torque_nm", 4000.0))
	_brake_bias = float(_brakes.get("bias_front", 0.58))
	_nitro_min_speed = float(_nitro_cfg.get("min_speed_mps", 2.0))
	_nitro_thrust = float(_nitro_cfg.get("thrust_n", 3600.0))
	var wake_cfg: Dictionary = _aero.get("wake", {})
	_wake_drag_cut = float(wake_cfg.get("drag_cut_max", 0.35))
	_wake_df_loss = float(wake_cfg.get("downforce_loss_max", 0.12))
	_wake_dirty_rear = float(wake_cfg.get("dirty_rear_factor", 0.8))
	_drag_coeff = float(_aero.get("drag_coeff", 0.48))
	_front_wing_cf = float(_aero.get("front_wing_coeff", 0.45))
	_rear_wing_cf = float(_aero.get("rear_wing_coeff", 0.55))
	_stability_yaw_gain = float(_assist_params.get("stability_yaw_gain", 2.5))
	# Active aero modes: corner is the baseline, straight sheds drag/downforce.
	# Fall back to the old DRS block when loading a pre-0.12 vehicle.json.
	var modes_cfg: Dictionary = _aero.get("modes", {})
	if modes_cfg.is_empty():
		var drs_cfg: Dictionary = _aero.get("drs", {})
		modes_cfg = {
			"corner": {"front": 1.0, "rear": 1.0, "drag": 1.0},
			"straight":
			{
				"front": 1.0 - float(drs_cfg.get("front_df_cut", 0.0)),
				"rear": 1.0 - float(drs_cfg.get("rear_df_cut", 0.24)),
				"drag": 1.0 - float(drs_cfg.get("drag_cut", 0.28)),
			},
		}
	_aero_modes = modes_cfg
	var ot_cfg: Dictionary = _aero.get("overtake", {})
	_overtake_capacity_mj = float(ot_cfg.get("energy_mj", 0.5))
	_overtake_thrust = float(ot_cfg.get("extra_thrust_n", 1200.0))
	_overtake_min_speed = float(ot_cfg.get("min_speed_mps", 30.0))
	# The MGU-K harvests mostly under braking; a small trickle keeps the
	# battery from staying empty after a long straight without stops.
	var legacy_regen := float(ot_cfg.get("regen_mj_per_s", 0.004))
	_overtake_regen_brake = float(ot_cfg.get("regen_brake_mj_per_s", 0.08))
	_overtake_regen_coast = float(ot_cfg.get("regen_coast_mj_per_s", legacy_regen))

	powertrain = Powertrain.new(data)
	nitro_left = nitro_capacity()
	overtake_left_mj = _overtake_capacity_mj
	assists_on = {
		"auto_gearbox": true,
		"steering_assist": true,
		"stability_control": true,
		"abs": true,
		"traction_control": true,
	}

	var wheelbase := float(data.get("wheelbase_m", 3.1))
	_wheelbase = wheelbase
	# CG to front axle distance = wheelbase * (1 - front load fraction)
	var half_front := wheelbase * (1.0 - float(data.get("weight_distribution_front", 0.45)))
	var half_rear := wheelbase - half_front
	var track_width := float(data.get("track_width_m", 1.9)) * 0.5
	_wheel_local_pos = [
		Vector3(-track_width, 0.0, -half_front),
		Vector3(track_width, 0.0, -half_front),
		Vector3(-track_width, 0.0, half_rear),
		Vector3(track_width, 0.0, half_rear),
	]

	mass = _mass
	center_of_mass_mode = RigidBody3D.CENTER_OF_MASS_MODE_CUSTOM
	# origin sits at wheel-attach plane; COM is below it per config
	center_of_mass = Vector3(0.0, -float(data.get("center_of_mass_height_m", 0.30)), 0.0)
	# Body inertia comes from vehicle.json (audit B1): without an explicit
	# tensor Godot derives one from the collision shapes, silently ignoring
	# the spec pitch/yaw/roll values. Local axes: X = right (pitch),
	# Y = up (yaw), Z = back (roll).
	var inertia_cfg: Dictionary = data.get("inertia_kg_m2", {})
	if not inertia_cfg.is_empty():
		inertia = Vector3(
			float(inertia_cfg.get("pitch", 1215.0)),
			float(inertia_cfg.get("yaw", 1440.0)),
			float(inertia_cfg.get("roll", 300.0)),
		)
	# Godot applies default linear/angular damping (0.1) to rigid bodies:
	# that is a hidden speed-proportional brake. Our aero model owns drag,
	# so damping is zeroed explicitly (see docs/PHYSICS.md).
	linear_damp = 0.0
	angular_damp = 0.0
	physics_material_override = PhysicsMaterial.new()
	physics_material_override.friction = 0.2  # body contacts, not wheels
	contact_monitor = true
	max_contacts_reported = 4
	_base_mass = _mass
	_base_com_y = center_of_mass.y
	_base_susp_spring = _susp_spring
	_base_susp_damper = _susp_damper
	_base_susp_arb = _susp_arb
	_base_brake_max = _brake_max
	_base_brake_bias = _brake_bias
	_base_drag_coeff = _drag_coeff
	_base_front_wing_cf = _front_wing_cf
	_base_rear_wing_cf = _rear_wing_cf
	_base_rr_coeff = float(_tires.get("rolling_resistance_coeff", 0.013))


func _physics_process(delta: float) -> void:
	sim_time += delta
	kerb_level = maxf(kerb_level - KERB_DECAY_PER_S * delta, 0.0)
	var input := _gather_input()
	pit_limiter_tick(input)
	_burn_fuel(float(input.get("throttle", 0.0)), delta)
	if bool(input.get("reverse", false)):
		toggle_reverse()
	_update_steering(input, delta)
	_step_wheels(input, delta)
	_update_aero_mode(input, delta)
	_apply_aero()
	_apply_nitro(input, delta)
	_apply_overtake(input, delta)
	_apply_assists(input)
	_update_visual_wheels(delta)


# ---------------------------------------------------------------- input


func _gather_input() -> Dictionary:
	var input: Dictionary
	if external_input != null:
		input = external_input
	else:
		input = {
			"throttle": Input.get_action_strength("throttle"),
			"brake": Input.get_action_strength("brake"),
			"steer": Input.get_axis("steer_left", "steer_right"),
			"nitro": Input.is_action_pressed("nitro"),
			"shift_up": Input.is_action_just_pressed("shift_up"),
			"shift_down": Input.is_action_just_pressed("shift_down"),
			"reverse": Input.is_action_just_pressed("reverse_gear"),
		}
	last_input = input
	return input


## Pit limiter (0.14.0): clamp the forward speed to pit_limiter_mps by cutting
## throttle and adding brake. Steering stays live so the driver keeps the
## lane; the input dictionary is edited in place (it is either the fresh
## player dict or the AI's own buffer, which the AI rewrites on its decision).
func pit_limiter_tick(input: Dictionary) -> void:
	if pit_limiter_mps <= 0.0:
		return
	var forward_speed := linear_velocity.dot(-global_transform.basis.z)
	if forward_speed > pit_limiter_mps:
		input["throttle"] = 0.0
		var over := clampf((forward_speed - pit_limiter_mps) * 0.8 + 0.2, 0.0, 1.0)
		input["brake"] = maxf(float(input.get("brake", 0.0)), over)
	elif forward_speed > pit_limiter_mps - 1.0:
		input["throttle"] = minf(float(input.get("throttle", 0.0)), 0.35)


## Fresh tyres of the given compound (0.14.0 pit service): resets the wear of
## all four wheels and applies the new compound. Unknown names fall back to
## the default through TyreCompound.sanitize().
func reset_tyres(new_compound: String = "") -> void:
	if not new_compound.is_empty():
		compound = TyreCompound.sanitize(new_compound)
	for i in range(_wear.size()):
		_wear[i] = 0.0


## Garage setup + career upgrades (0.17.0). Must be called after the car is
## in the tree (_ready cached the base constants). Empty dictionaries give
## the stock car; CarSetup defaults and zero upgrade levels are an identity.
func apply_tuning(setup: Dictionary, upgrades: Dictionary = {}) -> void:
	var s := CarSetup.mods(setup)
	var u := CareerSeasonStore.performance_mods(upgrades)
	var df_mult := float(s["downforce"]) * float(u["downforce"])
	_front_wing_cf = _base_front_wing_cf * float(s["front_wing"]) * df_mult
	_rear_wing_cf = _base_rear_wing_cf * float(s["rear_wing"]) * df_mult
	_drag_coeff = _base_drag_coeff * float(s["drag"]) * float(u["drag"])
	var stiffness := float(s["stiffness"])
	_susp_spring = _base_susp_spring * stiffness
	_susp_damper = _base_susp_damper * stiffness
	_susp_arb = _base_susp_arb * stiffness
	_brake_bias = clampf(float(s["brake_bias"]), 0.3, 0.8)
	_brake_max = _base_brake_max * float(u["brake"])
	_setup_grip_mult = float(s["grip"])
	_setup_rr_mult = float(s["rolling_resistance"])
	center_of_mass_mode = RigidBody3D.CENTER_OF_MASS_MODE_CUSTOM
	center_of_mass = Vector3(0.0, _base_com_y + float(s["com_dy"]), 0.0)
	_upgrade_mass_delta = float(u["mass_delta"])
	_apply_effective_mass()
	_upgrade_wear_mult = float(u["wear"])
	if powertrain != null:
		powertrain.torque_mult = float(u["torque"])


## Current tuning read-back for HUD/tests: effective multipliers vs stock.
func tuning_snapshot() -> Dictionary:
	return {
		"mass": _mass,
		"front_wing_cf": _front_wing_cf,
		"rear_wing_cf": _rear_wing_cf,
		"drag_coeff": _drag_coeff,
		"spring": _susp_spring,
		"brake_bias": _brake_bias,
		"brake_max": _brake_max,
		"grip": _setup_grip_mult,
		"torque_mult": powertrain.torque_mult if powertrain != null else 1.0,
		"wear_mult": _upgrade_wear_mult,
	}


## Starts a race fuel load (0.18.0). burn_kg_per_lap 0 means no burn (time
## trial ballast / tests); the mass immediately includes the fuel.
func setup_fuel(start_kg: float, burn_kg_per_lap: float, lap_length_m: float = 0.0) -> void:
	var tank := float(_fuel_cfg.get("tank_kg", 100.0))
	fuel_start = clampf(start_kg, 0.0, tank)
	fuel_left = fuel_start
	fuel_enabled = fuel_start > 0.0
	if burn_kg_per_lap > 0.0 and lap_length_m > 0.0:
		fuel_per_meter = burn_kg_per_lap / lap_length_m
	else:
		fuel_per_meter = 0.0
	_fuel_mass_accum = 0.0
	_apply_effective_mass()


## Race fuel load: laps x per_lap x race_fraction + reserve, capped by tank.
static func race_fuel_kg(laps: int, cfg: Dictionary) -> float:
	var tank := float(cfg.get("tank_kg", 100.0))
	var per_lap := float(cfg.get("per_lap_kg", 12.0))
	var frac := float(cfg.get("race_fraction", 0.78))
	var reserve := float(cfg.get("reserve_kg", 6.0))
	return clampf(float(maxi(laps, 0)) * per_lap * frac + reserve, 0.0, tank)


## Pure fuel burn [kg]: distance x per-metre rate x throttle scaling.
static func fuel_burn_kg(
	distance_m: float, per_meter_kg: float, throttle: float, floor_frac: float
) -> float:
	if distance_m <= 0.0 or per_meter_kg <= 0.0:
		return 0.0
	var floor_v := clampf(floor_frac, 0.0, 1.0)
	return distance_m * per_meter_kg * (floor_v + (1.0 - floor_v) * clampf(throttle, 0.0, 1.0))


func fuel_frac() -> float:
	if not fuel_enabled or fuel_start <= 0.0:
		return 0.0
	return clampf(fuel_left / fuel_start, 0.0, 1.0)


func fuel_empty() -> bool:
	return fuel_enabled and fuel_left <= 0.0001


func engine_power_scale() -> float:
	if not fuel_empty():
		return 1.0
	return float(_fuel_cfg.get("empty_power_scale", 0.25))


func _burn_fuel(throttle: float, delta: float) -> void:
	if not fuel_enabled or fuel_per_meter <= 0.0 or fuel_left <= 0.0:
		return
	var distance := linear_velocity.length() * delta
	var burn := fuel_burn_kg(
		distance, fuel_per_meter, throttle, float(_fuel_cfg.get("throttle_floor", 0.35))
	)
	fuel_left = maxf(fuel_left - burn, 0.0)
	_fuel_mass_accum += burn
	if _fuel_mass_accum >= float(_fuel_cfg.get("mass_update_step_kg", 0.25)) or fuel_left <= 0.0:
		_fuel_mass_accum = 0.0
		_apply_effective_mass()


func _apply_effective_mass() -> void:
	_mass = _base_mass + _upgrade_mass_delta + (fuel_left if fuel_enabled else 0.0)
	mass = _mass


## Impact damage (0.18.0): strength 0..1.5 scales the three components.
func apply_impact_damage(strength: float) -> void:
	var s := clampf(strength, 0.0, 1.5)
	if s <= 0.0:
		return
	damage_front_wing = clampf(
		damage_front_wing + s * float(_damage_cfg.get("front_wing_per_impact", 0.30)), 0.0, 1.0
	)
	damage_floor = clampf(
		damage_floor + s * float(_damage_cfg.get("floor_per_impact", 0.20)), 0.0, 1.0
	)
	damage_suspension = clampf(
		damage_suspension + s * float(_damage_cfg.get("suspension_per_impact", 0.15)), 0.0, 1.0
	)
	_refresh_damage_factors()


func repair_damage() -> void:
	damage_front_wing = 0.0
	damage_floor = 0.0
	damage_suspension = 0.0
	_refresh_damage_factors()


func damage_summary() -> Dictionary:
	return {
		"front_wing": damage_front_wing,
		"floor": damage_floor,
		"suspension": damage_suspension,
	}


## Damage multipliers: aero/grip losses and drag gain.
func damage_factors() -> Dictionary:
	return {
		"front_df":
		(
			1.0
			- (
				float(_damage_cfg.get("front_wing_df_loss_max", 0.35))
				* clampf(damage_front_wing, 0.0, 1.0)
			)
		),
		"rear_df":
		1.0 - float(_damage_cfg.get("floor_df_loss_max", 0.20)) * clampf(damage_floor, 0.0, 1.0),
		"drag":
		1.0 + float(_damage_cfg.get("floor_drag_gain_max", 0.12)) * clampf(damage_floor, 0.0, 1.0),
		"grip":
		(
			1.0
			- (
				float(_damage_cfg.get("suspension_grip_loss_max", 0.15))
				* clampf(damage_suspension, 0.0, 1.0)
			)
		),
	}


func _refresh_damage_factors() -> void:
	var f := damage_factors()
	_dmg_front_df = float(f["front_df"])
	_dmg_rear_df = float(f["rear_df"])
	_dmg_drag = float(f["drag"])
	_dmg_grip = float(f["grip"])


func _update_steering(input: Dictionary, delta: float) -> void:
	var speed := linear_velocity.length()
	var max_angle := _max_steer_angle(speed)
	if bool(assists_on.get("steering_assist", false)):
		max_angle = _assisted_steer_angle(speed, max_angle)
	var target := float(input.get("steer", 0.0)) * max_angle
	var rate := _steer_rate * delta
	steering_angle = move_toward(steering_angle, target, rate)


func _max_steer_angle(speed: float) -> float:
	var t := clampf(speed / maxf(_steer_top, 1.0), 0.0, 1.0)
	return lerpf(_steer_max, _steer_min, t)


## Steering assist (0.10.5): cap the wheel angle by the lateral acceleration
## the tires can actually produce at this speed (weight + downforce), plus a
## slip-angle margin. The old helper only reduced lock linearly with speed, so
## full stick at 180 km/h asked for ~6 g and the front axle slid at 70 deg.
## The bicycle-model term alone puts the front tire below its force peak (the
## car understeered at 0.05 rad slip), hence the additive margin: it lets the
## player actually reach the grip limit without snapping into a slide.
func _assisted_steer_angle(speed: float, lock: float) -> float:
	if speed <= _steer_assist_min_speed:
		return lock
	var downforce_coeff := _front_wing_cf + _rear_wing_cf
	var lat_mu := float(_tires.get("lat_mu", 1.65)) * _steer_assist_grip
	var a_lat := lat_mu * (9.81 + downforce_coeff * speed * speed / maxf(_mass, 1.0))
	if a_lat <= 0.0:
		return lock
	var grip_angle := atan(a_lat * _wheelbase / (speed * speed)) + _steer_assist_margin
	return minf(lock, grip_angle)


# ---------------------------------------------------------------- wheels


func _step_wheels(input: Dictionary, delta: float) -> void:
	var throttle := float(input.get("throttle", 0.0))
	var brake := float(input.get("brake", 0.0))
	var space := get_world_3d().direct_space_state
	var wheel_radius := _wheel_radius_m
	var spin_inertia := _wheel_spin_inertia
	var rest_length := _susp_rest
	var spring_rate := _susp_spring
	var damper := _susp_damper
	var arb := _susp_arb
	var brake_torque := _brake_max * brake
	var bias := _brake_bias

	# average rear wheel speed drives rpm estimate (reverse-aware sign)
	var rear_speed := (wheel_spin[2] + wheel_spin[3]) * 0.5
	powertrain.update_rpm(rear_speed, throttle)
	if bool(assists_on.get("auto_gearbox", false)):
		# shift on road speed, not driven-wheel speed: wheelspin at launch
		# would otherwise trigger an early upshift and the box hunts 1-2-3
		var forward_speed := linear_velocity.dot(-global_transform.basis.z)
		powertrain.auto_shift(forward_speed / maxf(wheel_radius, 0.01), throttle, sim_time)

		# TC as a rate-limited controller: target cut from slip error,
		# slew toward it; no static on/off threshold hunting

	elif bool(input.get("shift_up", false)):
		powertrain.request_shift(1, sim_time)

		# TC as a rate-limited controller: target cut from slip error,
		# slew toward it; no static on/off threshold hunting

	elif bool(input.get("shift_down", false)):
		powertrain.request_shift(-1, sim_time)

		# TC as a rate-limited controller: target cut from slip error,
		# slew toward it; no static on/off threshold hunting

	var drive_torque := powertrain.wheel_torque(sim_time, throttle) * engine_power_scale()
	if bool(assists_on.get("traction_control", false)):
		# TC as a rate-limited controller: target cut from slip error,
		# slew toward it; no static on/off threshold hunting
		var rear_slip := maxf(wheel_slip_ratios[2], wheel_slip_ratios[3])
		var tc_start := float(_assist_params.get("tc_slip_threshold", 0.15))
		var tc_min := float(_assist_params.get("tc_throttle_cut", 0.1))
		var target_cut := 0.0
		if rear_slip > tc_start:
			target_cut = clampf((rear_slip - tc_start) / 0.15, 0.0, 1.0) * (1.0 - tc_min)
		var slew := float(_assist_params.get("tc_slew_per_s", 8.0))
		_tc_cut = move_toward(_tc_cut, target_cut, slew * delta)
		drive_torque *= 1.0 - _tc_cut

	# engine braking (0.7.0): closed-throttle engine drag on the driven
	# axle; split across both rear wheels in the spin update below
	var engine_brake := engine_brake_nm(
		powertrain.rpm, powertrain.redline_rpm(), throttle, _engine_cfg
	)
	var compressions: Array[float] = [0.0, 0.0, 0.0, 0.0]
	for i in range(4):
		compressions[i] = _raycast_compression(i, rest_length, wheel_radius, space)

	for i in range(4):
		var attach_global := to_global(_wheel_local_pos[i])
		var up := global_transform.basis.y
		var compression := compressions[i]
		wheel_contacts[i] = compression > 0.0

		if not wheel_contacts[i]:
			wheel_loads[i] = 0.0
			wheel_spin[i] *= 0.999
			continue

		var compression_rate := _compression_rate(i)
		var spring_force := spring_rate * compression + damper * compression_rate
		spring_force = maxf(spring_force, 0.0)
		var other := i + 1 if i % 2 == 0 else i - 1
		var arb_force := arb * (compressions[i] - compressions[other])
		# ARB force can exceed the spring load on the unloaded wheel: clamp so
		# a stretched wheel never pulls the car down (negative Fz is a tire bug)
		var fz := maxf(spring_force + arb_force, 0.0)
		wheel_loads[i] = fz
		apply_force(up * fz, attach_global - global_transform.origin)
		# kerb rumble (0.7.0): high-frequency vertical excitation under the
		# contact patch; bump fraction feeds the camera shake path
		if _surf_names[i] == "kerb" and fz > 0.0:
			var bump := kerb_bump_force(fz, sim_time, _kerb_cfg)
			apply_force(up * bump, attach_global - global_transform.origin)
			kerb_level = maxf(
				kerb_level, absf(bump) / maxf(fz * float(_kerb_cfg.get("force_frac", 0.12)), 1.0)
			)

		var steer := steering_angle if _front_mask[i] else 0.0
		# positive steer = wheels point RIGHT (input axis convention: D = +1);
		# a +Y rotation turns -Z toward -X (left), hence the minus sign
		var forward := (global_transform.basis.z * -1.0).rotated(global_transform.basis.y, -steer)
		var side := forward.cross(Vector3.UP).normalized()
		var contact := attach_global - up * (rest_length + wheel_radius - compression)
		var contact_velocity := _velocity_at(contact)

		var v_forward := contact_velocity.dot(forward)
		var v_side := contact_velocity.dot(side)

		var relax := float(_tires.get("relaxation_length_m", 0.15))
		var tau := relax / maxf(absf(v_forward), 0.5)
		var alpha := clampf(delta / maxf(tau, 0.001), 0.02, 1.0)
		var ss_slip_ratio := (wheel_spin[i] * wheel_radius - v_forward) / maxf(absf(v_forward), 1.0)
		var ss_slip_angle := atan2(v_side, maxf(absf(v_forward), 1.0))
		_slip_lon_state[i] = lerpf(_slip_lon_state[i], ss_slip_ratio, alpha)
		# lateral relaxation mirrors the longitudinal one: the raw slip angle
		# snapped the front axle to peak force within one tick (twitchy steering)
		_slip_lat_state[i] = lerpf(_slip_lat_state[i], ss_slip_angle, alpha)
		var slip_ratio := _slip_lon_state[i]
		var slip_angle := _slip_lat_state[i]
		wheel_slip_ratios[i] = slip_ratio
		wheel_slip_angles[i] = slip_angle

		# tire wear (0.7.0): slip energy under load eats grip over a race;
		# the wear factor multiplies the surface friction per wheel
		var surface_mu := (
			_surface_grip(i) * wear_grip_factor(_wear[i], _tires) * _setup_grip_mult * _dmg_grip
		)
		surface_mu *= TyreCompound.grip(compound, track_wetness, _tires)
		var fx := TireModel.longitudinal_force(fz, slip_ratio, surface_mu, _tires)
		var fy := -TireModel.lateral_force(fz, slip_angle, surface_mu, _tires)
		var combined := TireModel.combine(fx, fy, fz, TireModel.peak_mu(fz, surface_mu, _tires))
		fx = combined.x
		fy = combined.y
		wheel_fx[i] = fx
		wheel_fy[i] = fy
		wheel_vf[i] = v_forward
		_wear[i] = wear_step(
			_wear[i],
			fz,
			slip_ratio,
			slip_angle,
			delta,
			_tires,
			(
				TyreCompound.wear_mult(compound, track_wetness, _tires)
				* wear_rate_mult
				* _upgrade_wear_mult
			),
		)

		var axle_bias := bias if _front_mask[i] else 1.0 - bias
		var this_brake := brake_torque * axle_bias * 0.5
		if bool(assists_on.get("abs", false)) and slip_ratio < 0.0:
			var abs_start := float(_assist_params.get("abs_slip_threshold", -0.25))
			if slip_ratio < abs_start:
				this_brake *= lerpf(
					1.0,
					float(_assist_params.get("abs_brake_scale", 0.15)),
					clampf((-slip_ratio + abs_start) / 0.25, 0.0, 1.0)
				)
		var net_torque := drive_torque * (1.0 if _driven_mask[i] else 0.0) - fx * wheel_radius
		if _driven_mask[i]:
			net_torque -= signf(wheel_spin[i]) * engine_brake * 0.5
		net_torque -= signf(wheel_spin[i]) * this_brake
		net_torque -= float(_tires.get("spin_damp_nms", 1.2)) * wheel_spin[i]
		wheel_spin[i] += net_torque / spin_inertia * delta
		if (
			brake > 0.0
			and drive_torque == 0.0
			and absf(wheel_spin[i]) < this_brake / spin_inertia * delta
		):
			wheel_spin[i] = 0.0
		apply_force(forward * fx + side * fy, contact - global_transform.origin)
		# rolling resistance (0.7.0): small load-proportional road drag that
		# makes the car coast down instead of rolling forever
		var rr_coeff := _base_rr_coeff * _setup_rr_mult
		apply_force(
			forward * rolling_resistance(fz, v_forward, rr_coeff), contact - global_transform.origin
		)


func _raycast_compression(
	i: int, rest_length: float, wheel_radius: float, space: PhysicsDirectSpaceState3D
) -> float:
	var attach_global := to_global(_wheel_local_pos[i])
	var up := global_transform.basis.y
	var from := attach_global
	var to := attach_global - up * (rest_length + wheel_radius)
	var query := PhysicsRayQueryParameters3D.create(from, to, 1, [get_rid()])
	var hit := space.intersect_ray(query)
	if hit.is_empty():
		_ray_dist[i] = rest_length + wheel_radius
		_surf_grips[i] = 1.0
		_surf_names[i] = "asphalt"
		return 0.0
	_ray_dist[i] = from.distance_to(hit["position"] as Vector3)
	# surface probe rides the SAME ray as the suspension probe: the extra
	# 4 rays/tick of the Phase-1 _surface_grip raycast are gone
	var node := hit.get("collider") as Node
	if node != null and node.has_meta("grip"):
		_surf_grips[i] = float(node.get_meta("grip"))
		_surf_names[i] = (str(node.get_meta("surface")) if node.has_meta("surface") else "asphalt")
	else:
		_surf_grips[i] = 1.0
		_surf_names[i] = "asphalt"
	var distance := from.distance_to(hit["position"] as Vector3)
	var compression := rest_length + wheel_radius - distance
	return clampf(compression, 0.0, float(_susp.get("max_compression_m", 0.14)))


func _compression_rate(_i: int) -> float:
	# Phase 1 simplification: derive damper velocity from body angular/linear
	# velocity at attach point projected on up axis
	var attach_global := to_global(_wheel_local_pos[_i])
	var velocity_at := _velocity_at(attach_global)
	return -velocity_at.dot(global_transform.basis.y)


func _velocity_at(global_point: Vector3) -> Vector3:
	return linear_velocity + angular_velocity.cross(global_point - global_transform.origin)


func _surface_grip(i: int) -> float:
	return _surf_grips[i]


# -------------------------------------------------- surface/wear helpers


## Pure kerb rumble force [N]: a vertical sinusoid under the contact patch.
## fz: wheel load [N], sim_time: physics clock [s], cfg: vehicle.json "kerb".
static func kerb_bump_force(fz: float, sim_time: float, cfg: Dictionary) -> float:
	if fz <= 0.0:
		return 0.0
	var frac := float(cfg.get("force_frac", 0.12))
	var hz := maxf(float(cfg.get("vibration_hz", 18.0)), 0.1)
	return fz * frac * sin(sim_time * TAU * hz)


## Pure engine-brake torque [Nm] at the crank: closed-throttle drag scaled by
## the rpm share of the redline. Zero with any real throttle input.
static func engine_brake_nm(rpm: float, redline: float, throttle: float, cfg: Dictionary) -> float:
	if throttle > 0.02 or redline <= 0.0:
		return 0.0
	var max_nm := float(cfg.get("brake_nm", 60.0))
	return maxf(rpm, 0.0) / redline * max_nm


## Pure rolling-resistance force [N]: opposes the direction of travel.
static func rolling_resistance(fz: float, v_forward: float, coeff: float) -> float:
	if fz <= 0.0:
		return 0.0
	return -signf(v_forward) * coeff * fz


## Pure tire-wear step [0..1]: load + slip energy accumulate damage.
## wear_rate_per_s calibrates the pace; wear_slip_weight makes sliding
## tires (lockups, big slides) wear much faster than loaded rolling ones.
static func wear_step(
	wear: float,
	fz: float,
	slip_ratio: float,
	slip_angle: float,
	delta: float,
	tires: Dictionary,
	rate_mult: float = 1.0,
) -> float:
	var rate := float(tires.get("wear_rate_per_s", 0.00035))
	var slip_weight := float(tires.get("wear_slip_weight", 5.0))
	var nominal := maxf(float(tires.get("nominal_load_n", 2000.0)), 1.0)
	var load := clampf(fz / nominal, 0.0, 3.0)
	var slip_mag := absf(slip_ratio) + absf(slip_angle)
	var next_wear := wear + delta * rate * rate_mult * load * (0.5 + slip_mag * slip_weight)
	return clampf(next_wear, 0.0, 1.0)


## Grip multiplier from wear: fresh tires 1.0, fully worn tires lose up to
## tires.wear_grip_loss_max of friction (arcade-friendly cap).
static func wear_grip_factor(wear: float, tires: Dictionary) -> float:
	return 1.0 - clampf(wear, 0.0, 1.0) * float(tires.get("wear_grip_loss_max", 0.10))


# ---------------------------------------------------------------- nitro


## Full tank in seconds of boost (from vehicle.json "nitro").
func nitro_capacity() -> float:
	return float(_nitro_cfg.get("capacity_s", 3.0))


## Tank charge fraction 0..1 (HUD gauge / nitro pitch read it).
func nitro_frac() -> float:
	return clampf(nitro_left / maxf(nitro_capacity(), 0.001), 0.0, 1.0)


## Mean tire wear 0..1 across the four wheels (HUD / trace read it).
func tire_wear_avg() -> float:
	var total := 0.0
	for w in _wear:
		total += w
	return total / maxf(_wear.size(), 1)


## Pure tank step (unit-testable): drain while boosting, refill while idle.
static func nitro_tank_step(left: float, active: bool, delta: float, cfg: Dictionary) -> float:
	var capacity := float(cfg.get("capacity_s", 3.0))
	if capacity <= 0.0:
		return 0.0
	if active:
		return maxf(left - delta, 0.0)
	return minf(left + float(cfg.get("regen_per_s", 0.4)) * delta, capacity)


## Boost thrust while nitro is held and the tank has charge. AI cars never
## request nitro, so this is a pure player tool (and the RaceAudio nitro
## loop keys off nitro_active).
func _apply_nitro(input: Dictionary, delta: float) -> void:
	var capacity := nitro_capacity()
	if capacity <= 0.0:
		nitro_active = false
		return
	var speed := linear_velocity.length()
	var pressed := bool(input.get("nitro", false))
	nitro_active = pressed and nitro_left > 0.0 and speed >= _nitro_min_speed
	nitro_left = nitro_tank_step(nitro_left, nitro_active, delta, _nitro_cfg)
	if nitro_active:
		apply_central_force(-global_transform.basis.z * _nitro_thrust)


# ---------------------------------------------------------------- aero


## Auto Corner/Straight Mode. Straight needs a sustained full-throttle,
## straight-ahead run: switching on a single frame would flap the wing at
## every steering correction on a long straight.
func _update_aero_mode(input: Dictionary, delta: float) -> void:
	if not aero_auto:
		return
	var speed := linear_velocity.length()
	var throttle := float(input.get("throttle", 0.0))
	var brake := float(input.get("brake", 0.0))
	var steer := absf(float(input.get("steer", 0.0)))
	var want_straight := throttle > 0.75 and brake < 0.1 and steer < 0.18 and speed > 28.0
	if want_straight:
		_aero_straight_time += delta
	else:
		_aero_straight_time = 0.0
	if _aero_straight_time > 0.25:
		aero_mode = "straight"
	elif not want_straight:
		# Corner Mode is the safe default: restore downforce the moment the
		# driver brakes or turns.
		aero_mode = "corner"


## Overtake Mode (0.12.1): spend the 0.5 MJ battery as extra thrust whenever
## the driver asks and the car is fast enough. The race engineer no longer
## gates the player on a one-second gap; braking recharges the MGU-K.
func _apply_overtake(input: Dictionary, delta: float) -> void:
	var speed := linear_velocity.length()
	var enough_charge := overtake_active or overtake_left_mj > _overtake_restart_mj
	var can_boost := overtake_requested and enough_charge and speed >= _overtake_min_speed
	overtake_active = can_boost
	if can_boost:
		apply_central_force(-global_transform.basis.z * _overtake_thrust)
		overtake_left_mj = maxf(
			overtake_left_mj - _overtake_thrust * speed / 1_000_000.0 * delta, 0.0
		)
	else:
		# Brake pressure drives the MGU-K harvest; light throttle/coasting
		# only trickles. An empty battery must recover the re-arm threshold
		# before the boost fires again, so holding the button does not
		# produce a stuttering micro-boost.
		var brake := clampf(float(input.get("brake", 0.0)), 0.0, 1.0)
		var regen := lerpf(_overtake_regen_coast, _overtake_regen_brake, brake)
		overtake_left_mj = minf(overtake_left_mj + regen * delta, _overtake_capacity_mj)


## True when the battery and speed allow a boost (HUD/button feedback).
func overtake_ready() -> bool:
	return (
		overtake_left_mj > _overtake_restart_mj and linear_velocity.length() >= _overtake_min_speed
	)


## Battery charge fraction 0..1 (HUD bar).
func overtake_frac() -> float:
	return clampf(overtake_left_mj / maxf(_overtake_capacity_mj, 0.0001), 0.0, 1.0)


func _apply_aero() -> void:
	var velocity := linear_velocity
	var speed := velocity.length()
	if speed < 0.1:
		return

	var straight := aero_mode == "straight" or drs_active
	var mode: Dictionary = _aero_modes.get("straight" if straight else "corner", {})
	var mode_front := float(mode.get("front", 1.0))
	var mode_rear := float(mode.get("rear", 1.0))
	var mode_drag := float(mode.get("drag", 1.0))
	# Slipstream (long-range wake) cuts drag; the active wing adds its mode
	# multiplier on top (Straight Mode sheds both downforce and drag).
	var drag_mult := (
		(1.0 - clampf(aero_wake_drag, 0.0, 1.0) * _wake_drag_cut) * mode_drag * _dmg_drag
	)
	var drag_force := _drag_coeff * drag_mult * speed * speed
	apply_central_force(-velocity.normalized() * drag_force)
	# Wing balance: per-axle downforce applied at the wheel attach points.
	# Dirty air hits the front wing first (front loss >= rear -> understeer,
	# which is stability-friendly); 2026-spec loss is ~10-12% total.
	var dirty_front := clampf(aero_wake_df, 0.0, 1.0) * _wake_df_loss
	var dirty_rear := dirty_front * _wake_dirty_rear
	var front_cf := _front_wing_cf * mode_front * (1.0 - dirty_front) * _dmg_front_df
	var rear_cf := _rear_wing_cf * mode_rear * (1.0 - dirty_rear) * _dmg_rear_df

	var q := speed * speed
	# local axle offsets from the body origin (wheel attach plane)
	var front_offset := (
		Vector3(0.0, 0.0, _wheel_local_pos[0].z)
		if _wheel_local_pos.size() == 4
		else Vector3(0.0, 0.0, -1.4)
	)
	var rear_offset := (
		Vector3(0.0, 0.0, _wheel_local_pos[2].z)
		if _wheel_local_pos.size() == 4
		else Vector3(0.0, 0.0, 1.7)
	)
	apply_force(-Vector3.UP * front_cf * q, front_offset)
	apply_force(-Vector3.UP * rear_cf * q, rear_offset)


func _apply_assists(_input: Dictionary) -> void:
	if not bool(assists_on.get("stability_control", false)):
		return
	var yaw_rate := angular_velocity.y
	var torque := 0.0
	# Yaw damper (0.10.5): the high-speed slide came from the rear axle
	# running past its peak slip while the front still had grip, i.e. the car
	# rotated faster than the tires could hold. A strong damper keeps the
	# yaw rate under what the tires can sustain; it fades in above ~10 m/s so
	# hairpins and parking still have full steering. A yaw-target controller
	# was tried first: it over-rotated once the rear passed peak slip.
	var speed := linear_velocity.length()
	var damper := _stability_yaw_gain * _mass * 0.01
	if bool(assists_on.get("steering_assist", false)):
		damper = _stability_damper_gain * clampf((speed - 10.0) / 20.0, 0.0, 1.0)
	torque = -yaw_rate * damper
	torque = clampf(torque, -_stability_torque_max, _stability_torque_max)
	apply_torque(Vector3.UP * torque)


# ---------------------------------------------------------------- visual


func _update_visual_wheels(delta: float) -> void:
	var container := get_node_or_null("Visuals")
	if container == null:
		return
	var rest_length := _susp_rest
	# 40-50 ms exponential smoothing: keeps the tire planted on the road but
	# filters single-tick raycast spikes at 60 Hz (the old code copied the
	# raw compression every tick, so wheels shivered on kerbs and bumps).
	var comp_alpha := 1.0 - exp(-delta / 0.045)
	var steer_alpha := 1.0 - exp(-delta / 0.035)
	_visual_steer = lerpf(_visual_steer, steering_angle, steer_alpha)
	for i in range(4):
		var holder := container.get_node_or_null("WheelHolder%d" % i) as Node3D
		if holder == null:
			continue
		var target_compression := clampf(
			rest_length + _wheel_radius() - _ray_dist[i], 0.0, rest_length
		)
		_visual_compression[i] = lerpf(_visual_compression[i], target_compression, comp_alpha)
		var compression := _visual_compression[i]
		holder.position = _wheel_local_pos[i] - Vector3(0, rest_length - compression, 0)
		if _front_mask[i]:
			holder.rotation.y = -_visual_steer
		var axle := holder.get_node_or_null("Axle") as Node3D
		if axle != null:
			axle.rotation.x = wrapf(axle.rotation.x - wheel_spin[i] * delta, -PI, PI)


func _wheel_radius() -> float:
	return _wheel_radius_m


## Reset car to a transform and zero all state (R key / out of track).
## Waking matters: a body that fell asleep during a long hold keeps its old
## physics-server transform, so a teleport would only move the visual node
## (cars then crawled through invisible ghosts for the whole race).
func reset_to(transform: Transform3D) -> void:
	global_transform = transform
	sleeping = false
	linear_velocity = Vector3.ZERO
	angular_velocity = Vector3.ZERO
	steering_angle = 0.0
	_visual_steer = 0.0
	sim_time = 0.0
	if powertrain != null:
		powertrain.reset()
	nitro_left = nitro_capacity()
	nitro_active = false
	overtake_left_mj = _overtake_capacity_mj
	overtake_active = false
	overtake_requested = false
	drs_active = false
	aero_mode = "corner"
	_aero_straight_time = 0.0
	for i in range(4):
		wheel_spin[i] = 0.0
		_slip_lon_state[i] = 0.0
		_slip_lat_state[i] = 0.0
		_visual_compression[i] = 0.0
		_ray_dist[i] = _susp_rest + _wheel_radius()
		_surf_grips[i] = 1.0
		_surf_names[i] = "asphalt"
	kerb_level = 0.0
	_tc_cut = 0.0


## Toggle reverse (0.10.5, widened in 0.11.0): allowed while the car is
## slow, not only at a dead stop. A 5 m/s threshold covers the usual
## "rolled a little past the barrier" case; the touch button used to feel
## dead because the car was still creeping at 3-4 m/s. Returns false when
## the request was refused so the HUD can explain why.
## Auto gearbox stays out of the way while gear == 0 (Powertrain.auto_shift).
func toggle_reverse() -> bool:
	if powertrain == null:
		return false
	var forward_speed := linear_velocity.dot(-global_transform.basis.z)
	if absf(forward_speed) > 5.0:
		return false
	powertrain.toggle_reverse(sim_time)
	return true
