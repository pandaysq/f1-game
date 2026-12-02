class_name TouchControls
extends CanvasLayer
## On-screen controls (0.4.0; responsive layout 0.11.1): F1-styled round
## buttons composed from Kenney Mobile Controls (CC0) + game-icons.net NOS
## bottle (CC BY 3.0), textures in assets/ui/controls. Steering arrows
## bottom-left, brake + throttle pedals and the nitro bottle bottom-right,
## pause top-right. TouchScreenButtons map to InputMap actions so the car
## reads them exactly like keyboard input. Visible on touch devices;
## APEX_TOUCH=1 forces them on for desktop QA screenshots.
##
## 0.11.1: the layout is computed from the visible viewport instead of a
## fixed 1280x720 grid. Buttons scale with the short screen side, stay off
## the edges, respect the display safe area (notches/gesture bars), and the
## centre gap is reserved for REV/RESET so nothing overlaps on 16:9, 20:9
## or 4:3 screens. Settings.touch_scale adds a player preference on top.
## 0.12.0: the OT (Overtake Mode) button sits above the nitro bottle.

signal pause_pressed
## 0.10.5 driving helpers: return the car to the track and toggle reverse.
signal reset_pressed
signal reverse_pressed
## 0.12.0 Overtake Mode: hold to spend the battery while the race director
## allows an attack (the HUD shows when it is armed).
signal overtake_pressed
signal overtake_released

const BTN_SIZE := 256.0  # source texture size

# texture paths per action: [normal, pressed]
const TEXTURES := {
	"steer_left":
	["res://assets/ui/controls/btn_left.png", "res://assets/ui/controls/btn_left_p.png"],
	"steer_right":
	["res://assets/ui/controls/btn_right.png", "res://assets/ui/controls/btn_right_p.png"],
	"throttle": ["res://assets/ui/controls/btn_gas.png", "res://assets/ui/controls/btn_gas_p.png"],
	"brake": ["res://assets/ui/controls/btn_brake.png", "res://assets/ui/controls/btn_brake_p.png"],
	"nitro": ["res://assets/ui/controls/btn_nitro.png", "res://assets/ui/controls/btn_nitro_p.png"],
}

## Layout targets. All sizes are derived from the short side of the safe
## area, not from a fixed pixel grid: 720 -> ~194 px main buttons, a 20:9
## phone gets ~155 px, a tablet is capped at 235 px.
const BUTTON_FRACTION := 0.27
## Keep this much free between the steering and pedal groups so the centre
## HUD (speed/gear) stays clear on narrow landscape screens.
const MIN_CENTER_GAP := 160.0
const MAX_BUTTON := 235.0
const MIN_BUTTON := 44.0

var _buttons: Dictionary = {}
var _pause_button: TextureButton
var _reset_button: Button
var _reverse_button: Button
var _overtake_button: Button
var _overtake_enabled := true
var _layout_next_ms := 0  # layout gate (0.10.2): recompute on resize only
var _last_rect := Vector2.ZERO
var _last_safe := Rect2()


func _ready() -> void:
	var is_touch := DisplayServer.is_touchscreen_available()
	visible = is_touch or OS.get_environment("APEX_TOUCH") == "1"

	for action in TEXTURES:
		var paths: Array = TEXTURES[action]
		var b := TouchScreenButton.new()
		b.action = action
		b.texture_normal = load(paths[0])
		b.texture_pressed = load(paths[1])
		b.modulate = Color(1, 1, 1)
		b.shape_centered = false
		add_child(b)
		_buttons[action] = b

	_pause_button = TextureButton.new()
	_pause_button.texture_normal = load("res://assets/ui/controls/btn_pause.png")
	_pause_button.texture_pressed = load("res://assets/ui/controls/btn_pause_p.png")
	_pause_button.ignore_texture_size = true
	_pause_button.stretch_mode = TextureButton.STRETCH_KEEP_ASPECT_CENTERED
	_pause_button.custom_minimum_size = Vector2(56, 56)
	_pause_button.size = Vector2(56, 56)
	_pause_button.modulate = Color(1, 1, 1, 0.8)
	_pause_button.pressed.connect(func() -> void: pause_pressed.emit())
	add_child(_pause_button)

	_reverse_button = _action_button("REV", 17)
	_reverse_button.z_index = 10
	_reverse_button.pressed.connect(func() -> void: reverse_pressed.emit())
	add_child(_reverse_button)
	_reset_button = _action_button("RESET", 16)
	_reset_button.z_index = 10
	_reset_button.pressed.connect(func() -> void: reset_pressed.emit())
	add_child(_reset_button)
	# Hold-to-boost: button_down/up mirror a held key, so releasing the
	# finger stops the battery drain immediately.
	_overtake_button = _action_button("OT", 17)
	_overtake_button.z_index = 10
	_overtake_button.button_down.connect(
		func() -> void:
			if _overtake_enabled:
				overtake_pressed.emit()
	)
	_overtake_button.button_up.connect(func() -> void: overtake_released.emit())
	add_child(_overtake_button)

	_layout_now()
	get_viewport().size_changed.connect(_layout_now)


## Race mode enables Overtake; solo Time Trial hides the button and releases
## any held press so the car cannot keep boosting after a mode switch.
func set_overtake_enabled(enabled: bool) -> void:
	if _overtake_enabled == enabled:
		return
	_overtake_enabled = enabled
	if _overtake_button != null:
		_overtake_button.visible = enabled
	if not enabled:
		overtake_released.emit()


func _process(_delta: float) -> void:
	var now_ms := Time.get_ticks_msec()
	if now_ms < _layout_next_ms:
		return
	_layout_next_ms = now_ms + 250
	_layout_now()


## Recompute every control from the current viewport rect. Cheap: only runs
## when the rect or the safe area actually changes (plus the 4 Hz poll, which
## catches Android insets that change without a viewport resize).
func _layout_now() -> void:
	var rect := _visible_rect()
	if rect.x <= 1.0 or rect.y <= 1.0:
		return
	var safe := _safe_rect(rect)
	if rect.is_equal_approx(_last_rect) and safe.is_equal_approx(_last_safe):
		return
	_last_rect = rect
	_last_safe = safe

	var short := minf(safe.size.x, safe.size.y)
	var user_scale := _user_scale()
	var margin := clampf(short * 0.028, 8.0, 26.0)
	var gap := clampf(short * 0.018, 6.0, 16.0)
	# Keep the middle of the bottom strip clear for the speed/gear HUD. If
	# a narrow screen cannot fit that plus two thumbs on each side, shrink
	# the round buttons instead of letting the groups overlap. The reserve
	# stays fixed: scaling it with the preference made LARGE buttons
	# smaller than NORMAL on a width-limited 4:3 screen.
	var max_d := (safe.size.x - 2.0 * margin - 2.0 * gap - MIN_CENTER_GAP) / 4.0
	var d := minf(short * BUTTON_FRACTION * user_scale, max_d)
	d = clampf(d, MIN_BUTTON, MAX_BUTTON)

	var steer_y := safe.end.y - margin - d * 0.5
	var left_x := safe.position.x + margin + d * 0.5
	var right_x := left_x + d + gap
	_place_round("steer_left", Vector2(left_x, steer_y), d)
	_place_round("steer_right", Vector2(right_x, steer_y), d)

	var pedal_y := safe.end.y - margin - d * 0.5
	var throttle_x := safe.end.x - margin - d * 0.5
	var brake_x := throttle_x - d - gap
	_place_round("throttle", Vector2(throttle_x, pedal_y), d)
	_place_round("brake", Vector2(brake_x, pedal_y), d)

	var nitro_d := clampf(d * 0.72, 48.0, 170.0)
	var nitro_y := pedal_y - d * 0.5 - gap - nitro_d * 0.5
	_place_round("nitro", Vector2(throttle_x, nitro_y), nitro_d)

	_layout_action_buttons(safe, short, margin, gap, brake_x, d, user_scale)
	_layout_overtake(short, throttle_x, nitro_y - nitro_d * 0.5, gap, user_scale)
	_layout_pause(safe, short, margin)


func _place_round(action: String, center: Vector2, diameter: float) -> void:
	var b: TouchScreenButton = _buttons[action]
	var s := diameter / BTN_SIZE
	b.scale = Vector2(s, s)
	b.position = center - Vector2(diameter, diameter) * 0.5


## REV / RESET stack above the brake pedal, where the right thumb already
## lives. The previous centre placement covered the speed/gear HUD on a
## phone; keeping the centre clear also leaves the race view unobstructed.
func _layout_action_buttons(
	safe: Rect2,
	short: float,
	margin: float,
	gap: float,
	brake_x: float,
	d: float,
	user_scale: float
) -> void:
	if _reverse_button == null or _reset_button == null:
		return
	var action_h := clampf(short * 0.078 * user_scale, 44.0, 62.0)
	var action_w := clampf(d * 0.95, 92.0, 150.0)
	var action_gap := clampf(short * 0.014, 6.0, 14.0)
	var font_size := int(round(clampf(action_h * 0.32, 14.0, 20.0)))
	# Bottom edge sits one gap above the brake pedal; RESET goes above REV.
	var stack_bottom := safe.end.y - margin - d - gap
	var rev_y := stack_bottom - action_h * 0.5
	var reset_y := rev_y - action_h - action_gap
	_place_action(_reverse_button, Vector2(brake_x, rev_y), Vector2(action_w, action_h), font_size)
	_place_action(_reset_button, Vector2(brake_x, reset_y), Vector2(action_w, action_h), font_size)


## OT pill directly above the nitro bottle, right under the thumb that
## already works the throttle. Hidden outside race mode (Time Trial).
func _layout_overtake(
	short: float, center_x: float, nitro_top: float, gap: float, user_scale: float
) -> void:
	if _overtake_button == null:
		return
	var action_h := clampf(short * 0.078 * user_scale, 44.0, 62.0)
	var action_w := clampf(short * 0.34 * user_scale, 92.0, 150.0)
	var font_size := int(round(clampf(action_h * 0.32, 14.0, 20.0)))
	var center_y := nitro_top - gap - action_h * 0.5
	_place_action(
		_overtake_button, Vector2(center_x, center_y), Vector2(action_w, action_h), font_size
	)
	_overtake_button.visible = _overtake_enabled


func _place_action(b: Button, center: Vector2, size: Vector2, font_size: int) -> void:
	b.scale = Vector2.ONE
	b.add_theme_font_size_override("font_size", font_size)
	# Set the minimum before the size: the factory starts with a larger
	# placeholder minimum, and assigning `size` first would clamp it there.
	b.custom_minimum_size = size
	b.size = size
	b.position = center - b.size * 0.5


## Small F1-styled text button for touch-only actions (REV / RESET).
func _action_button(label: String, font_size: int) -> Button:
	var b := F1Theme.button(label, font_size, Vector2.ONE)
	b.size = Vector2(82, 54)
	b.alignment = HORIZONTAL_ALIGNMENT_CENTER
	b.focus_mode = Control.FOCUS_NONE
	b.clip_text = true
	b.modulate = Color(1, 1, 1, 0.86)
	return b


func _layout_pause(safe: Rect2, short: float, margin: float) -> void:
	var pause_d := clampf(short * 0.082 * _user_scale(), 44.0, 76.0)
	_pause_button.scale = Vector2.ONE
	# Minimum first: the previous size is a floor until it is replaced.
	_pause_button.custom_minimum_size = Vector2(pause_d, pause_d)
	_pause_button.size = Vector2(pause_d, pause_d)
	_pause_button.position = Vector2(safe.end.x - margin - pause_d, safe.position.y + margin)


func _visible_rect() -> Vector2:
	return get_viewport().get_visible_rect().size


## Safe drawing area, in viewport coordinates. On phones this keeps buttons
## out of notches and gesture bars; on desktop it is simply the full rect.
## Insets are capped at 8% so a broken/zero safe-area report cannot collapse
## the controls into the middle of the screen.
func _safe_rect(rect: Vector2) -> Rect2:
	var out := Rect2(Vector2.ZERO, rect)
	if not (OS.has_feature("mobile") or DisplayServer.is_touchscreen_available()):
		return out
	var screen := DisplayServer.screen_get_size()
	if screen.x <= 0 or screen.y <= 0:
		return out
	var safe := DisplayServer.get_display_safe_area()
	if safe.size.x <= 0 or safe.size.y <= 0:
		return out
	var l := clampf(float(safe.position.x) / float(screen.x), 0.0, 0.08)
	var t := clampf(float(safe.position.y) / float(screen.y), 0.0, 0.08)
	var r := clampf(float(screen.x - safe.end.x) / float(screen.x), 0.0, 0.08)
	var b := clampf(float(screen.y - safe.end.y) / float(screen.y), 0.0, 0.08)
	return Rect2(
		Vector2(l * rect.x, t * rect.y), Vector2((1.0 - l - r) * rect.x, (1.0 - t - b) * rect.y)
	)


## Player preference from Settings (0.11.1), read through the scene tree so
## this script still compiles standalone in --check-only (no autoload).
func _user_scale() -> float:
	var loop := Engine.get_main_loop() as SceneTree
	if loop == null:
		return 1.0
	var settings := loop.root.get_node_or_null("Settings")
	if settings == null:
		return 1.0
	var value: Variant = settings.get("touch_scale")
	if typeof(value) == TYPE_FLOAT or typeof(value) == TYPE_INT:
		return clampf(float(value), 0.8, 1.25)
	return 1.0
