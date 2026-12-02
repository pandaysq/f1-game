class_name VehicleFactory
extends RefCounted
## Builds the playable car node. Physics stays procedural (vehicle.json);
## the body visual is the Sketchfab low-poly F1 glb (CC-BY 4.0, ASSETS.md),
## with per-car livery tint and a dynamic AABB calibration so the imported
## model matches our wheelbase no matter how the asset is re-exported.
## The glb's own tire meshes are reused as the steering/spinning wheels.

const RED_LIVERY := Color(0.88, 0.09, 0.09)
const DARK_LIVERY := Color(0.10, 0.10, 0.12)
const TIRE_COLOR := Color(0.08, 0.08, 0.08)

const BODY_MODEL_PATH := "res://assets/models/car/low_poly_f1.glb"
## glb wheelbase is 7.313 m (front axle +Z, rear axle -Z); ours is 3.1 m.
const BODY_MODEL_SCALE := 0.4239
## Car origin sits at the wheel-attach plane; the imported body must end up
## with its bottom at the collision-box bottom (10 cm road clearance) and
## its axle midpoint at the physics axle midpoint.
const BODY_BOTTOM_Y := -0.47
## vehicle.json: wheelbase 3.1, front load 0.45 -> axle midpoint z below.
const BODY_MID_Z := -0.155
## glb tire subtrees: extracted from the body and driven by the suspension.
const BODY_TIRE_NODES := ["FR_Tire", "FL_Tire", "RR_Tire", "RL_Tire"]

## Merged body ArrayMesh per livery color (0.10.2): an 8-car grid shares
## 8 cached meshes instead of drawing ~24 small meshes per car.
static var _body_mesh_cache: Dictionary = {}


## Creates a Car (RigidBody3D) with collision shape and visual meshes.
## livery: optional override of the red accents (AI field colors).
## Layer 2 = cars, mask 1|2 = track + other cars (phase-2 collisions).
static func build(livery: Color = RED_LIVERY, name: String = "PlayerCar") -> Car:
	var car := Car.new()
	car.name = name
	car.collision_layer = 2
	car.collision_mask = 1 | 2

	_build_collision(car)
	_build_visuals(car, livery)
	return car


static func _build_collision(car: Car) -> void:
	var text := FileAccess.get_file_as_string("res://assets/data/vehicle.json")
	var data := JSON.parse_string(text) as Dictionary
	var box: Dictionary = data.get("collision_box_m", {})
	var shape := BoxShape3D.new()
	shape.size = Vector3(
		float(box.get("width", 1.4)), float(box.get("height", 0.55)), float(box.get("length", 4.3))
	)
	var collision := CollisionShape3D.new()
	collision.name = "Collision"
	collision.shape = shape
	# box centered at CG height below origin (origin = wheel attach plane)
	# box bottom sits ~10 cm above the road at rest: clears the 6 cm kerbs,
	# so a hard kerb strike cannot jam the underfloor into a zero-thickness
	# ribbon and tunnel the car through the road (phase-2 lesson)
	collision.position = Vector3(
		0.0, -(float(data.get("center_of_mass_height_m", 0.30)) - 0.09), 0.0
	)
	car.add_child(collision)


static func _build_visuals(car: Car, livery: Color) -> void:
	var visuals := Node3D.new()
	visuals.name = "Visuals"
	car.add_child(visuals)

	# wheels: FL FR RL RR (positions mirror the raycast attachments)
	var data := _vehicle_data()
	var positions := _wheel_positions(data)
	for i in range(4):
		_build_wheel_holder(visuals, i, positions[i])

	# the glb's own tires become the steering/spinning wheels; procedural
	# cylinders are only a fallback when the asset or its tire nodes vanish
	if not _build_body(visuals, livery, data):
		for i in range(4):
			_build_procedural_wheel(visuals, i, data)


## Instantiates the glb body, pulls its four tire subtrees out as the visual
## wheels, tints the red accents to the requested livery, and calibrates
## scale/offset against the physics. Returns true when glb wheels were used.
static func _build_body(visuals: Node3D, livery: Color, data: Dictionary) -> bool:
	var packed: PackedScene = load(BODY_MODEL_PATH)
	if packed == null:
		push_warning("vehicle_factory: body model missing, falling back to boxes")
		_build_box_fallback(visuals, livery)
		return false

	var body: Node3D = packed.instantiate()
	body.name = "BodySource"
	body.scale = Vector3.ONE * BODY_MODEL_SCALE
	body.rotation.y = PI  # model faces +Z, car forward is -Z

	var tires := _collect_tires(body)
	if not _tires_are_complete(tires):
		for t in tires:
			(t["node"] as Node).free()
		body.free()
		push_warning("vehicle_factory: glb tire nodes missing, falling back to boxes")
		_build_box_fallback(visuals, livery)
		return false

	for t in tires:
		_detach(t["node"] as Node)

	# calibrate on the body alone: bottom on the collision-box bottom and the
	# axle midpoint (from the tire centers, not the whole-body AABB) on ours
	var body_aabb := _local_aabb(body)
	var basis := Basis(Vector3.UP, PI) * Basis.from_scale(Vector3.ONE * BODY_MODEL_SCALE)
	var axle_z := 0.0
	for t in tires:
		var center: Vector3 = t["center"]
		axle_z += (basis * center).z
	axle_z /= float(tires.size())
	var offset := Vector3(
		-body_aabb.get_center().x, BODY_BOTTOM_Y - body_aabb.position.y, BODY_MID_Z - axle_z
	)
	var merged := _merged_body(body, livery, offset)
	# calibration output for the audit test (AABB centre is not the axle line)
	merged.set_meta("axle_mid_z", axle_z + offset.z)
	visuals.add_child(merged)
	body.free()

	for t in tires:
		_attach_tire(visuals, t, basis, livery, data)
	return true


## Finds the four glb tire subtrees and measures each one in body-root space.
static func _collect_tires(body: Node3D) -> Array:
	var result: Array = []
	var stack: Array = [body]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		if n is Node3D and BODY_TIRE_NODES.has(String(n.name)):
			var rel := _relative_transform(body, n as Node3D)
			var aabb := _subtree_aabb(n as Node3D, rel)
			(
				result
				. append(
					{
						"node": n,
						"rel": rel,
						"center": aabb.get_center(),
						"size": aabb.size,
					}
				)
			)
			continue
		for c in n.get_children():
			stack.append(c)
	return result


## True when all four corners are present and map to distinct holders.
static func _tires_are_complete(tires: Array) -> bool:
	if tires.size() != 4:
		return false
	var seen := {}
	for t in tires:
		var center: Vector3 = t["center"]
		var index := _tire_index(center)
		if seen.has(index):
			return false
		seen[index] = true
	return seen.size() == 4


## Model space -> holder index: +X is left, +Z is front before the yaw flip.
static func _tire_index(center: Vector3) -> int:
	var right := center.x < 0.0
	var front := center.z > 0.0
	return (1 if right else 0) + (0 if front else 2)


## Attaches one glb tire to its wheel holder. The tire is centered on the
## holder (so steering pivots through the contact patch) and lifted by the
## difference between the model tire radius and the physics radius, keeping
## its bottom on the same ground plane the raycast suspension uses.
static func _attach_tire(
	visuals: Node3D, tire: Dictionary, body_basis: Basis, livery: Color, data: Dictionary
) -> void:
	var node := tire["node"] as Node3D
	var center: Vector3 = tire["center"]
	var size: Vector3 = tire["size"]
	var holder := visuals.get_node_or_null("WheelHolder%d" % _tire_index(center)) as Node3D
	if holder == null:
		node.free()
		return
	var axle := holder.get_node_or_null("Axle") as Node3D
	if axle == null:
		node.free()
		return

	var radius := maxf(size.y, size.z) * 0.5 * BODY_MODEL_SCALE
	var wheel_radius := float(data.get("wheel", {}).get("radius_m", 0.33))
	axle.position = Vector3(0.0, radius - wheel_radius, 0.0)

	_tint_livery(node, livery)
	node.transform = (
		Transform3D(body_basis, Vector3.ZERO)
		* Transform3D(Basis.IDENTITY, -center)
		* (tire["rel"] as Transform3D)
	)
	axle.add_child(node)


## Transform of node relative to root (root's own transform excluded).
static func _relative_transform(root: Node3D, node: Node3D) -> Transform3D:
	var xf := Transform3D.IDENTITY
	var n: Node = node
	while n != null and n != root:
		if n is Node3D:
			xf = (n as Node3D).transform * xf
		n = n.get_parent()
	return xf


## AABB of visible meshes below root in root's parent space; root_xf is the
## already-known transform of root relative to that space.
static func _subtree_aabb(root: Node3D, root_xf: Transform3D) -> AABB:
	var aabb := AABB()
	var first := true
	var stack: Array = [[root, root_xf, true]]
	while not stack.is_empty():
		var entry: Array = stack.pop_back()
		var n: Node = entry[0]
		var xf: Transform3D = entry[1]
		var visible: bool = entry[2]
		if n is Node3D:
			if n != root:
				xf = xf * (n as Node3D).transform
			visible = visible and (n as Node3D).visible
		if not visible:
			continue
		var mi := n as MeshInstance3D
		if mi != null and mi.mesh != null:
			var box := xf * mi.mesh.get_aabb()
			if first:
				aabb = box
				first = false
			else:
				aabb = aabb.merge(box)
		for c in n.get_children():
			stack.append([c, xf, visible])
	return aabb


## Removes a subtree from its scene and clears ownership so freeing the
## source body cannot take the extracted wheels with it.
static func _detach(node: Node) -> void:
	var parent := node.get_parent()
	if parent != null:
		parent.remove_child(node)
	var stack: Array = [node]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		n.owner = null
		for c in n.get_children():
			stack.append(c)


static func _vehicle_data() -> Dictionary:
	return (
		JSON.parse_string(FileAccess.get_file_as_string("res://assets/data/vehicle.json"))
		as Dictionary
	)


static func _wheel_positions(data: Dictionary) -> Array:
	var wheelbase := float(data.get("wheelbase_m", 3.1))
	var half_front := wheelbase * (1.0 - float(data.get("weight_distribution_front", 0.45)))
	var half_rear := wheelbase - half_front
	var track_width := float(data.get("track_width_m", 1.9)) * 0.5
	return [
		Vector3(-track_width, 0, -half_front),
		Vector3(track_width, 0, -half_front),
		Vector3(-track_width, 0, half_rear),
		Vector3(track_width, 0, half_rear),
	]


## Livery: duplicate the imported (shared) materials per car and recolor the
## two red accent materials to the team color.
static func _tint_livery(body: Node, livery: Color) -> void:
	var stack: Array = [body]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		if n is MeshInstance3D:
			var mi := n as MeshInstance3D
			for s in range(mi.mesh.get_surface_count()):
				var mat := mi.mesh.surface_get_material(s)
				if mat is StandardMaterial3D and _is_red_accent(mat as StandardMaterial3D):
					var tinted := (mat as StandardMaterial3D).duplicate() as StandardMaterial3D
					tinted.albedo_color = livery
					mi.set_surface_override_material(s, tinted)
		for c in n.get_children():
			stack.append(c)


static func _is_red_accent(mat: StandardMaterial3D) -> bool:
	var lname := mat.resource_name.to_lower()
	if lname.contains("bloody red") or lname.contains("3rdcolor"):
		return true
	var c := mat.albedo_color
	return c.r > 0.5 and c.g < 0.3 and c.b < 0.3


## Draw-call merge (0.10.2): rebuilds the imported body as ONE
## MeshInstance with one surface per unique material (red accents
## collapse into a single livery-colored material). Same pixels, a
## fraction of the draw calls; cached per livery color.
static func _merged_body(source: Node3D, livery: Color, offset: Vector3) -> MeshInstance3D:
	var mesh: ArrayMesh = _body_mesh_cache.get(livery)
	if mesh == null:
		mesh = _bake_body_mesh(source, livery)
		_body_mesh_cache[livery] = mesh
	var mi := MeshInstance3D.new()
	mi.name = "Body"
	mi.mesh = mesh
	var basis := Basis(Vector3.UP, PI) * Basis.from_scale(Vector3.ONE * BODY_MODEL_SCALE)
	mi.transform = Transform3D(basis, offset)
	return mi


## Bakes all visible source surfaces into one ArrayMesh. Transforms are
## folded relative to the source root; the root's own scale/rotation
## stays on the merged node (see _merged_body).
static func _bake_body_mesh(source: Node3D, livery: Color) -> ArrayMesh:
	var entries: Array = []  # [mesh, surface_index, Transform3D]
	var stack: Array = [[source, Transform3D(), true]]
	while not stack.is_empty():
		var entry: Array = stack.pop_back()
		var n: Node = entry[0]
		var xf: Transform3D = entry[1]
		var visible: bool = entry[2]
		if n is Node3D:
			if n != source:
				xf = xf * (n as Node3D).transform
			visible = visible and (n as Node3D).visible
		if not visible:
			continue
		var mi := n as MeshInstance3D
		if mi != null and mi.mesh != null:
			for s in range(mi.mesh.get_surface_count()):
				entries.append([mi.mesh, s, xf])
		for c in n.get_children():
			stack.append([c, xf, visible])
	var groups: Dictionary = {}  # material key -> {st: SurfaceTool, mat: Material}
	var order: Array = []  # group keys in first-seen order
	for e in entries:
		var mesh: Mesh = e[0]
		var s: int = e[1]
		var mat := mesh.surface_get_material(s)
		var key := "__livery__"
		if not (mat is StandardMaterial3D and _is_red_accent(mat as StandardMaterial3D)):
			key = str(mat.get_instance_id() if mat != null else 0)
		if not groups.has(key):
			var st := SurfaceTool.new()
			st.begin(Mesh.PRIMITIVE_TRIANGLES)
			var gmat: Material = mat
			if key == "__livery__":
				gmat = _livery_material(mat, livery)
			elif gmat == null:
				# some imported primitives carry no material; never feed the
				# renderer a null surface material
				gmat = StandardMaterial3D.new()
			groups[key] = {"st": st, "mat": gmat}
			order.append(key)
		(groups[key]["st"] as SurfaceTool).append_from(mesh, s, e[2])
	var out := ArrayMesh.new()
	var index := 0
	for key in order:
		var g: Dictionary = groups[key]
		var committed: ArrayMesh = (g["st"] as SurfaceTool).commit()
		if committed == null:
			continue
		out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, committed.surface_get_arrays(0))
		out.surface_set_material(index, g["mat"])
		index += 1
	return out


## Fresh tinted material for the collapsed red-accent surfaces.
static func _livery_material(base: Material, livery: Color) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	if base is StandardMaterial3D:
		var src := base as StandardMaterial3D
		m.roughness = src.roughness
		m.metallic = src.metallic
	m.albedo_color = livery
	return m


## AABB of visible meshes below root, in root's PARENT space (root transform
## included, so scale/rotation set before the call are respected).
static func _local_aabb(root: Node3D) -> AABB:
	var aabb := AABB()
	var first := true
	var stack: Array = [[root, root.transform, true]]
	while not stack.is_empty():
		var entry: Array = stack.pop_back()
		var n: Node = entry[0]
		var xf: Transform3D = entry[1]
		var visible: bool = entry[2]
		if n is Node3D:
			if n != root:
				xf = xf * (n as Node3D).transform
			visible = visible and (n as Node3D).visible
		if not visible:
			continue
		var mi := n as MeshInstance3D
		if mi != null and mi.mesh != null:
			var box := xf * mi.mesh.get_aabb()
			if first:
				aabb = box
				first = false
			else:
				aabb = aabb.merge(box)
		for c in n.get_children():
			stack.append([c, xf, visible])
	return aabb


static func _build_wheel_holder(visuals: Node3D, index: int, position: Vector3) -> void:
	var holder := Node3D.new()
	holder.name = "WheelHolder%d" % index
	holder.position = position
	visuals.add_child(holder)
	var axle := Node3D.new()
	axle.name = "Axle"
	holder.add_child(axle)


## Fallback wheel (glb missing): simple cylinder + rim on the same holder.
static func _build_procedural_wheel(visuals: Node3D, index: int, data: Dictionary) -> void:
	var holder := visuals.get_node_or_null("WheelHolder%d" % index) as Node3D
	if holder == null:
		return
	var axle := holder.get_node_or_null("Axle") as Node3D
	if axle == null:
		return

	var wheel_radius := float(data.get("wheel", {}).get("radius_m", 0.33))
	var wheel_width := float(data.get("wheel", {}).get("width_m", 0.35))
	var wheel := MeshInstance3D.new()
	wheel.name = "Mesh"
	var cylinder := CylinderMesh.new()
	cylinder.top_radius = wheel_radius
	cylinder.bottom_radius = wheel_radius
	cylinder.height = wheel_width
	cylinder.radial_segments = 16
	wheel.mesh = cylinder
	# cylinder axis is Y; rotate so it rolls around X (axle)
	wheel.rotation.z = PI * 0.5
	var wheel_mat := StandardMaterial3D.new()
	wheel_mat.albedo_color = TIRE_COLOR
	wheel_mat.roughness = 0.95
	wheel.material_override = wheel_mat
	axle.add_child(wheel)

	# rim so wheel rotation is visible
	var rim := MeshInstance3D.new()
	rim.name = "Rim"
	var rim_mesh := CylinderMesh.new()
	rim_mesh.top_radius = wheel_radius * 0.55
	rim_mesh.bottom_radius = rim_mesh.top_radius
	rim_mesh.height = wheel_width + 0.02
	rim_mesh.radial_segments = 8
	rim.mesh = rim_mesh
	var rim_mat := StandardMaterial3D.new()
	rim_mat.albedo_color = Color(0.75, 0.75, 0.8)
	rim_mat.metallic = 0.6
	rim_mat.roughness = 0.35
	rim.material_override = rim_mat
	rim.rotation.z = PI * 0.5
	axle.add_child(rim)


## Procedural fallback if the glb is missing (keeps tests green everywhere).
static func _build_box_fallback(visuals: Node3D, livery: Color) -> void:
	var data := (
		JSON.parse_string(FileAccess.get_file_as_string("res://assets/data/vehicle.json"))
		as Dictionary
	)
	var cg := float(data.get("center_of_mass_height_m", 0.30))
	_add_box(visuals, "Tub", Vector3(0.75, 0.45, 1.6), Vector3(0, -cg + 0.28, -0.4), DARK_LIVERY)
	_add_box(visuals, "Nose", Vector3(0.4, 0.22, 1.9), Vector3(0, -cg + 0.18, -2.0), livery)
	_add_box(
		visuals, "RearWing", Vector3(1.5, 0.05, 0.45), Vector3(0, -cg + 0.65, 1.9), DARK_LIVERY
	)


static func _add_box(
	parent: Node3D, node_name: String, size: Vector3, position: Vector3, color: Color
) -> void:
	var mesh_instance := MeshInstance3D.new()
	mesh_instance.name = node_name
	var box := BoxMesh.new()
	box.size = size
	mesh_instance.mesh = box
	mesh_instance.position = position
	var mat := StandardMaterial3D.new()
	mat.albedo_color = color
	mat.roughness = 0.5
	mesh_instance.material_override = mat
	parent.add_child(mesh_instance)
