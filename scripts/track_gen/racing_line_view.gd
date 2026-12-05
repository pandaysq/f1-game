class_name RacingLineView
extends MeshInstance3D
## Racing-line assist overlay (0.14.3): a thin translucent ribbon along the
## AI racing line, lifted slightly above the asphalt so it does not z-fight
## the road mesh. Built once per track; visibility follows
## Settings.assists.racing_line. The line is pure visual data - it never
## touches physics or the AI itself.

const LIFT_M := 0.06
const WIDTH_M := 0.45
const LINE_COLOR := Color(1.0, 0.82, 0.2, 0.62)


## Build the ribbon from line points (same order as RacingLine.points).
func build(points: Array[Vector3], width: float = WIDTH_M, lift: float = LIFT_M) -> void:
	var n := points.size()
	if n < 3:
		return
	var verts := PackedVector3Array()
	verts.resize(n * 2)
	for i in range(n):
		var prev := points[(i - 1 + n) % n]
		var next := points[(i + 1) % n]
		var tangent := next - prev
		tangent.y = 0.0
		if tangent.length_squared() < 0.000001:
			tangent = Vector3.FORWARD
		var side := Vector3(-tangent.z, 0.0, tangent.x).normalized()
		var p := points[i] + Vector3(0.0, lift, 0.0)
		verts[i * 2] = p - side * (width * 0.5)
		verts[i * 2 + 1] = p + side * (width * 0.5)
	var indices := PackedInt32Array()
	indices.resize(n * 6)
	for i in range(n):
		var j := (i + 1) % n
		var a := i * 2
		var b := j * 2
		var k := i * 6
		indices[k] = a
		indices[k + 1] = b
		indices[k + 2] = a + 1
		indices[k + 3] = a + 1
		indices[k + 4] = b
		indices[k + 5] = b + 1
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_INDEX] = indices
	var ribbon := ArrayMesh.new()
	ribbon.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh = ribbon
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.albedo_color = LINE_COLOR
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	material.disable_receive_shadows = true
	material_override = material
	cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
