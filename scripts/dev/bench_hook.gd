class_name ApexBenchHook
extends RefCounted
## Dev perf hook (QA only): APEX_BENCH=<seconds> samples frame wall time and
## script time, prints avg/p50/p95/max, then a scene census — draw-call
## (visible surfaces), shadow (casters), vertex and light/particle/static
## pressure plus a per-top-level-group surface breakdown. Optional
## APEX_TICKS=<n> overrides Engine.physics_ticks_per_second so one binary
## A/Bs tick rates. Split out of main.gd (0.12.2 audit): the race scene
## stays under the gdlint max-file-lines budget.

var main: Node
var left_s := 0.0
var last_usec := 0
var phys_start := 0
var samples: Array[float] = []
var phys_samples: Array[float] = []
var proc_samples: Array[float] = []


func _init(p_main: Node) -> void:
	main = p_main
	var bench := OS.get_environment("APEX_BENCH")
	if bench.is_empty():
		return
	left_s = maxf(bench.to_float(), 1.0)
	phys_start = Engine.get_physics_frames()
	var ticks := OS.get_environment("APEX_TICKS")
	if not ticks.is_empty() and ticks.is_valid_int():
		Engine.physics_ticks_per_second = maxi(ticks.to_int(), 30)
	print("[bench] start: %ss, ticks/s=%d" % [bench, Engine.physics_ticks_per_second])


func active() -> bool:
	return left_s > 0.0


func tick(delta: float) -> void:
	var now := Time.get_ticks_usec()
	if last_usec > 0:
		samples.append(float(now - last_usec) / 1000.0)
		phys_samples.append(Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0)
		proc_samples.append(Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0)
	last_usec = now
	left_s -= delta
	if left_s <= 0.0:
		_report()
		_census()
		main.get_tree().quit()


func _report() -> void:
	if samples.is_empty():
		return
	var wall := samples.duplicate()
	wall.sort()
	var phys := phys_samples.duplicate()
	phys.sort()
	var proc := proc_samples.duplicate()
	proc.sort()
	var frames := wall.size()
	var ticks_done := Engine.get_physics_frames() - phys_start
	print(
		(
			"[bench] frames=%d wall_ms avg=%.2f p50=%.2f p95=%.2f max=%.2f"
			% [frames, _avg(samples), _pct(wall, 0.5), _pct(wall, 0.95), wall[frames - 1]]
		)
	)
	print(
		(
			"[bench] script_ms phys avg=%.2f p95=%.2f | proc avg=%.2f p95=%.2f | physics_frames=%d"
			% [
				_avg(phys_samples),
				_pct(phys, 0.95),
				_avg(proc_samples),
				_pct(proc, 0.95),
				ticks_done
			]
		)
	)


func _avg(samples_arr: Array[float]) -> float:
	var total := 0.0
	for s in samples_arr:
		total += s
	return total / maxf(float(samples_arr.size()), 1.0)


func _pct(sorted_samples: Array[float], p: float) -> float:
	var idx := clampi(int(float(sorted_samples.size()) * p), 0, sorted_samples.size() - 1)
	return sorted_samples[idx]


## Scene census: worst-case draw-call pressure (visible surfaces), shadow
## pass load (casters), vertex load, light/particle/static-body counts and a
## per-top-level-group surface breakdown. Printed once at bench end.
func _census() -> void:
	var stack: Array[Node] = [main]
	var nodes := 0
	var mi_total := 0
	var surfaces := 0
	var tris := 0
	var casters := 0
	var lights := 0
	var shadow_lights := 0
	var particle_amount := 0
	var static_bodies := 0
	var concave_shapes := 0
	var groups := {}
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		nodes += 1
		if n is MeshInstance3D:
			var mi := n as MeshInstance3D
			if mi.mesh != null and mi.visible:
				mi_total += 1
				var sc := mi.mesh.get_surface_count()
				surfaces += sc
				for s in range(sc):
					var arrays := mi.mesh.surface_get_arrays(s)
					if arrays[Mesh.ARRAY_VERTEX] != null:
						tris += (arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array).size() / 3
				if mi.cast_shadow != GeometryInstance3D.SHADOW_CASTING_SETTING_OFF:
					casters += 1
				var key := _group_key(mi)
				groups[key] = int(groups.get(key, 0)) + sc
		elif n is Light3D:
			lights += 1
			if (n as Light3D).shadow_enabled:
				shadow_lights += 1
		elif n is GPUParticles3D:
			particle_amount += (n as GPUParticles3D).amount
		elif n is StaticBody3D:
			static_bodies += 1
			for child in n.get_children():
				var shape := child as CollisionShape3D
				if shape != null and shape.shape is ConcavePolygonShape3D:
					concave_shapes += 1
		for child in n.get_children():
			stack.append(child)
	print(
		(
			"[census] nodes=%d mesh_instances=%d surfaces=%d casters=%d tris=%d"
			% [nodes, mi_total, surfaces, casters, tris]
		)
	)
	print(
		(
			"[census] lights=%d shadow_lights=%d particles=%d static_bodies=%d concave=%d"
			% [lights, shadow_lights, particle_amount, static_bodies, concave_shapes]
		)
	)
	for key in groups.keys():
		print("[census] group %s surfaces=%d" % [key, groups[key]])


## Name of the top-level ancestor under the main scene (car / scenery / track).
func _group_key(node: Node) -> String:
	var cur := node
	while cur.get_parent() != null and cur.get_parent() != main:
		cur = cur.get_parent()
	return cur.name
