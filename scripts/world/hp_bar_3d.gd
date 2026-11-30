class_name HpBar3D
extends Node3D
## 머리 위 체력바 (적·건물 공용). 깎였을 때만 보이고, 매 프레임 카메라를 향하게 돌린다.
## 남은 비율에 따라 초록 → 노랑 → 빨강.

var _fill: MeshInstance3D
var _width := 0.5


func setup(width: float, thickness: float, height: float) -> void:
	_width = width
	add_child(_quad(Vector2(width + 0.03, thickness + 0.03), Color(0, 0, 0, 0.7), 0.0))
	_fill = _quad(Vector2(width, thickness), Color(0.4, 1.0, 0.4), 0.002)
	add_child(_fill)
	position.y = height
	visible = false


func update(ratio: float, camera: Camera3D, force_hidden := false) -> void:
	ratio = clampf(ratio, 0.0, 1.0)
	visible = ratio < 1.0 and not force_hidden
	if not visible:
		return
	global_basis = camera.global_basis
	_fill.scale.x = maxf(ratio, 0.001)
	_fill.position.x = -_width * (1.0 - ratio) * 0.5
	var col := Color(0.4, 1.0, 0.4) if ratio > 0.5 else (Color(1.0, 0.85, 0.3) if ratio > 0.25 else Color(1.0, 0.35, 0.3))
	((_fill.mesh as QuadMesh).material as StandardMaterial3D).albedo_color = col


func _quad(size: Vector2, color: Color, z: float) -> MeshInstance3D:
	var q := QuadMesh.new()
	q.size = size
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.no_depth_test = true
	mat.render_priority = 1
	mat.albedo_color = color
	q.material = mat
	var mi := MeshInstance3D.new()
	mi.mesh = q
	mi.position.z = z
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return mi
