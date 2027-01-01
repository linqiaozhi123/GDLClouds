@tool
extends EditorExportPlugin
## Bake dependencies into the pack even when only selected scenes are exported.

const BASE := "res://addons/volumetric_clouds/"


func _get_name() -> String:
	return "VolumetricCloudsData"


func _export_begin(_features: PackedStringArray, _debug: bool, _path: String, _flags: int) -> void:
	for file in ["luna", "borealis"]:
		var path := BASE + "celestial/" + str(file)
		add_file(path + ".cloudpng", FileAccess.get_file_as_bytes(path + ".png"), false)
	for noise in ["shape", "detail", "weather", "regions", "hero", "hero_v2", "hero_detail",
			"hero_v3_model", "hero_v4_model", "hero_v4_group"]:
		var path := BASE + "noise/" + str(noise) + ".bin"
		var bytes := FileAccess.get_file_as_bytes(path)
		if bytes.is_empty():
			push_error("体积云缺少数据文件 " + path)
			continue
		add_file(path, bytes, false)
	for stage in preload("res://addons/volumetric_clouds/cloud_effect.gd").STAGES:
		var path := BASE + str(stage)
		var imported := load(path + ".glsl") as RDShaderFile
		if not imported or not imported.base_error.is_empty():
			push_error("请先在 Forward+ 编辑器中重新导入 " + path + ".glsl")
			continue
		var code := imported.get_spirv()
		if not code or code.bytecode_compute.is_empty():
			push_error("体积云计算着色器编译失败 " + path + ".glsl")
			continue
		add_file(path + ".spv", code.bytecode_compute, false)


func _export_file(path: String, _type: String, _features: PackedStringArray) -> void:
	if path.begins_with(BASE + "editor/") or path == BASE + "plugin.gd":
		skip()
