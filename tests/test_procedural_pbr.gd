extends SceneTree

const PBR := preload("res://addons/terrain_3d/utils/procedural_pbr.gd")

const TEST_SIZE := 256


func _init() -> void:
	call_deferred("_run")


func _channel_range(data: PackedByteArray, channels: int, channel: int) -> Vector2i:
	var lo := 255
	var hi := 0
	var i := channel
	while i < data.size():
		var v := data[i]
		if v < lo:
			lo = v
		if v > hi:
			hi = v
		i += channels
	return Vector2i(lo, hi)


func _mean_abs_diff(a: PackedByteArray, a_offset: int, b: PackedByteArray, b_offset: int, pixels: int, stride: int) -> float:
	var total := 0.0
	for i in range(pixels):
		total += absf(float(a[a_offset + i * stride]) - float(b[b_offset + i * stride]))
	return total / float(max(pixels, 1))


func _run() -> void:
	var t0 := Time.get_ticks_msec()
	var atlas: Dictionary = PBR.build_atlas(TEST_SIZE, 1234)
	var build_ms := Time.get_ticks_msec() - t0

	var names: PackedStringArray = atlas["names"]
	var albedo_list: Array = atlas["albedo"]
	var normal_list: Array = atlas["normal"]
	var params: Array = atlas["params"]

	assert(names.size() == 5, "Expected 5 layers, got %d" % names.size())
	assert(names[0] == "Grass" and names[1] == "Dirt" and names[2] == "Rock", "Unexpected layer order: %s" % str(names))
	assert(names[3] == "Sand" and names[4] == "Snow", "Unexpected layer order: %s" % str(names))
	assert(albedo_list.size() == 5, "Expected 5 albedo images")
	assert(normal_list.size() == 5, "Expected 5 normal images")
	assert(int(atlas["size"]) == TEST_SIZE, "Unexpected atlas size")

	var albedo_data: Array[PackedByteArray] = []
	for i in range(5):
		var alb: Image = albedo_list[i]
		var nrm: Image = normal_list[i]
		assert(alb != null and nrm != null, "Layer %d image missing" % i)
		assert(alb.get_width() == TEST_SIZE and alb.get_height() == TEST_SIZE, "Layer %d albedo size wrong" % i)
		assert(nrm.get_width() == TEST_SIZE and nrm.get_height() == TEST_SIZE, "Layer %d normal size wrong" % i)
		assert(alb.get_format() == Image.FORMAT_RGBA8, "Layer %d albedo not RGBA8" % i)
		assert(nrm.get_format() == Image.FORMAT_RGBA8, "Layer %d normal not RGBA8" % i)
		assert(alb.has_mipmaps(), "Layer %d albedo missing mipmaps" % i)
		assert(nrm.has_mipmaps(), "Layer %d normal missing mipmaps" % i)

		# get_data() includes the mip chain; the base level is the first slice.
		var base_bytes := TEST_SIZE * TEST_SIZE * 4
		var adata := alb.get_data().slice(0, base_bytes)
		var ndata := nrm.get_data().slice(0, base_bytes)
		assert(adata.size() == base_bytes, "Layer %d albedo data size wrong" % i)
		assert(ndata.size() == base_bytes, "Layer %d normal data size wrong" % i)
		albedo_data.push_back(adata)

		# Height (alpha) must carry real variation, not a constant.
		var height_range := _channel_range(adata, 4, 3)
		assert(height_range.y - height_range.x > 32,
			"Layer %s height channel is flat: %s" % [names[i], str(height_range)])

		# Albedo must not be a single colour.
		var r_range := _channel_range(adata, 4, 0)
		assert(r_range.y - r_range.x > 6, "Layer %s albedo red is flat" % names[i])

		# Normal map: R/G must vary (surface detail) and B must stay mostly up.
		var nx_range := _channel_range(ndata, 4, 0)
		var ny_range := _channel_range(ndata, 4, 1)
		var nz_range := _channel_range(ndata, 4, 2)
		assert(nx_range.y - nx_range.x > 8, "Layer %s normal X is flat: %s" % [names[i], str(nx_range)])
		assert(ny_range.y - ny_range.x > 8, "Layer %s normal Y is flat: %s" % [names[i], str(ny_range)])
		assert(nz_range.x > 96, "Layer %s normal Z points sideways" % names[i])

		# Roughness lives in alpha and must sit in a sane range.
		var rough_range := _channel_range(ndata, 4, 3)
		assert(rough_range.x > 0 and rough_range.y < 255, "Layer %s roughness out of range: %s" % [names[i], str(rough_range)])

		var p: Dictionary = params[i]
		assert(p.has("name") and p.has("normal_depth") and p.has("uv_scale"), "Layer %s params incomplete" % names[i])
		assert(float(p["uv_scale"]) > 0.0, "Layer %s uv_scale invalid" % names[i])
		assert(float(p["normal_depth"]) > 0.0, "Layer %s normal_depth invalid" % names[i])

	# Layers must be visually distinct from each other.
	var grass: PackedByteArray = albedo_data[0]
	var rock: PackedByteArray = albedo_data[2]
	var diff := _mean_abs_diff(grass, 0, rock, 0, TEST_SIZE * TEST_SIZE, 4)
	assert(diff > 12.0, "Grass and Rock albedo are too similar (mean diff %f)" % diff)

	# Seamless: the wrap edge must be closer than the tile interior.
	var wrap_diff := _mean_abs_diff(grass, 0, grass, (TEST_SIZE - 1) * 4, TEST_SIZE, 4)
	var interior_diff := _mean_abs_diff(grass, 0, grass, (TEST_SIZE / 2) * 4, TEST_SIZE, 4)
	assert(wrap_diff < interior_diff, "Grass height is not tileable (wrap %f vs interior %f)" % [wrap_diff, interior_diff])

	# Installation into a fresh asset list.
	var assets := Terrain3DAssets.new()
	assert(not PBR.has_external_textures(assets), "Empty assets should report no external textures")
	var installed: int = PBR.install_into_assets(assets, TEST_SIZE, 1234)
	assert(installed == 5, "Expected 5 installed textures, got %d" % installed)
	assert(assets.get_texture_count() == 5, "Expected 5 texture assets, got %d" % assets.get_texture_count())
	for i in range(5):
		var asset: Terrain3DTextureAsset = assets.get_texture_asset(i)
		assert(asset != null, "Installed asset %d missing" % i)
		assert(asset.get_asset_name() == names[i], "Installed asset %d has wrong name: %s" % [i, asset.get_asset_name()])
		assert(asset.get_albedo_texture() != null, "Installed asset %s has no albedo texture" % names[i])
		assert(asset.get_normal_texture() != null, "Installed asset %s has no normal texture" % names[i])
		assert(asset.get_albedo_texture().get_width() == TEST_SIZE, "Installed asset %s size wrong" % names[i])
	assert(PBR.has_external_textures(assets), "Installed assets should report external textures")

	# Format matching: when the existing set is VRAM compressed, generated
	# layers must adopt the same format or the texture array rejects the list.
	var compressed_src := Image.create_empty(64, 64, true, Image.FORMAT_RGBA8)
	compressed_src.fill(Color(0.5, 0.5, 0.5, 0.5))
	compressed_src.generate_mipmaps()
	compressed_src.compress(Image.COMPRESS_BPTC)
	var mixed := Terrain3DAssets.new()
	var seed_asset := Terrain3DTextureAsset.new()
	seed_asset.set_asset_name("External")
	seed_asset.set_albedo_texture(ImageTexture.create_from_image(compressed_src))
	seed_asset.set_normal_texture(ImageTexture.create_from_image(compressed_src))
	mixed.set_texture_asset(0, seed_asset)
	var target_format: int = mixed.get_texture_asset(0).get_albedo_texture().get_image().get_format()
	var added: int = PBR.install_into_assets(mixed, 128, 99)
	assert(added == 5, "Expected 5 format-matched textures, got %d" % added)
	for i in range(1, mixed.get_texture_count()):
		var img: Image = mixed.get_texture_asset(i).get_albedo_texture().get_image()
		assert(img.get_format() == target_format,
			"Layer %d format %d does not match existing %d" % [i, img.get_format(), target_format])

	print("PROCEDURAL_PBR_PASS layers=5 size=%d build_ms=%d wrap_diff=%.2f interior_diff=%.2f grass_rock_diff=%.2f" % [
		TEST_SIZE, build_ms, wrap_diff, interior_diff, diff])
	quit(0)
