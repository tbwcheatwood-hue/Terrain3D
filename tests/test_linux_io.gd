extends SceneTree

var _tmp_files: Array[String] = []
var _failed := false

func _init() -> void:
	call_deferred("_run")

func _check(p_cond: bool, p_msg: String) -> bool:
	if not p_cond:
		printerr("FAIL: ", p_msg)
		_failed = true
		return false
	return true

func _cleanup() -> void:
	for path in _tmp_files:
		if FileAccess.file_exists(path):
			DirAccess.remove_absolute(path)

func _tmp_path(p_name: String) -> String:
	var p := "/tmp/terrain3d_linux_io_%d_%s" % [OS.get_process_id(), p_name]
	_tmp_files.append(p)
	return p

func _make_gradient_heightmap(p_w: int, p_h: int, p_min: float, p_max: float) -> Image:
	var img := Image.create_empty(p_w, p_h, false, Image.FORMAT_RF)
	var denom := float(max(1, p_w * p_h - 1))
	for y in range(p_h):
		for x in range(p_w):
			var t := float(y * p_w + x) / denom
			var v := lerpf(p_min, p_max, t)
			img.set_pixel(x, y, Color(v, 0.0, 0.0))
	return img

func _read_all_bytes(p_path: String) -> PackedByteArray:
	var f := FileAccess.open(p_path, FileAccess.READ)
	if f == null:
		return PackedByteArray()
	var bytes := f.get_buffer(f.get_length())
	f.close()
	return bytes

func _write_all_bytes(p_path: String, p_bytes: PackedByteArray) -> void:
	var f := FileAccess.open(p_path, FileAccess.WRITE)
	_check(f != null, "Failed opening temp file for write: %s" % p_path)
	if f != null:
		f.store_buffer(p_bytes)
		f.close()

func _wait_for_jobs(p_job_ids: Array[int], p_max_frames: int = 600) -> bool:
	for _frame in range(p_max_frames):
		var all_done := true
		for jid in p_job_ids:
			if not Terrain3DUtil.is_io_job_done(jid):
				all_done = false
				break
		if all_done:
			return true
		await process_frame
	return false

func _run() -> void:
	_check(ClassDB.class_exists(&"Terrain3DUtil"), "Terrain3DUtil class missing")
	for method_name in [
		&"save_heightmap_16bit_png",
		&"load_heightmap_16bit_png",
		&"save_heightmap_exr",
		&"load_heightmap_exr",
		&"save_heightmap_r16",
		&"load_heightmap_r16",
		&"import_heightmap_async",
		&"export_heightmap_async",
		&"is_io_job_done",
		&"get_io_job_result",
	]:
		_check(ClassDB.class_has_method(&"Terrain3DUtil", method_name), "Missing Terrain3DUtil method: %s" % method_name)

	if _failed:
		_cleanup()
		quit(1)
		return

	# 1. 16-bit grayscale PNG round-trip & IHDR verification
	var png_path := _tmp_path("height_16bit.png")
	var png_src := _make_gradient_heightmap(32, 32, 0.0, 500.0)
	var err := Terrain3DUtil.save_heightmap_16bit_png(png_path, png_src, Vector2(0.0, 500.0))
	_check(err == OK, "save_heightmap_16bit_png failed: %d" % err)

	var png_bytes := _read_all_bytes(png_path)
	_check(png_bytes.size() > 57, "Saved PNG too small")
	_check(png_bytes[0] == 0x89 and png_bytes[1] == 0x50 and png_bytes[2] == 0x4E and png_bytes[3] == 0x47, "PNG magic mismatch")
	_check(png_bytes[24] == 16, "Expected 16-bit depth in PNG IHDR, got %d" % png_bytes[24])
	_check(png_bytes[25] == 0, "Expected grayscale color_type=0 in PNG IHDR, got %d" % png_bytes[25])

	var png_loaded: Image = Terrain3DUtil.load_heightmap_16bit_png(png_path, Vector2(0.0, 500.0))
	_check(png_loaded != null and not png_loaded.is_empty(), "load_heightmap_16bit_png returned null/empty")
	if png_loaded != null:
		_check(png_loaded.get_format() == Image.FORMAT_RF, "Loaded 16-bit PNG must be FORMAT_RF")
		_check(png_loaded.get_width() == 32 and png_loaded.get_height() == 32, "Loaded 16-bit PNG size mismatch")
		var max_png_err := 0.0
		for y in range(32):
			for x in range(32):
				var diff := absf(png_loaded.get_pixel(x, y).r - png_src.get_pixel(x, y).r)
				if diff > max_png_err:
					max_png_err = diff
		# 16-bit step over 500.0 is ~0.0076 (far tighter than 8-bit ~1.96)
		_check(max_png_err < 0.02, "16-bit PNG precision error too large: %f" % max_png_err)

	# 2-arg normalized 16-bit PNG round-trip
	var png_norm_path := _tmp_path("height_norm_16bit.png")
	var png_norm_src := _make_gradient_heightmap(16, 16, 0.0, 1.0)
	_check(Terrain3DUtil.save_heightmap_16bit_png(png_norm_path, png_norm_src) == OK, "2-arg save_heightmap_16bit_png failed")
	var png_norm_loaded: Image = Terrain3DUtil.load_heightmap_16bit_png(png_norm_path, Vector2(0.0, 1.0))
	_check(png_norm_loaded != null and absf(png_norm_loaded.get_pixel(7, 7).r - png_norm_src.get_pixel(7, 7).r) < 1e-4, "2-arg 16-bit PNG round-trip mismatch")

	# 2. 32-bit float EXR round-trip
	var exr_path := _tmp_path("height_32f.exr")
	var exr_src := _make_gradient_heightmap(16, 16, -125.5, 4321.75)
	_check(Terrain3DUtil.save_heightmap_exr(exr_path, exr_src) == OK, "save_heightmap_exr failed")
	var exr_loaded: Image = Terrain3DUtil.load_heightmap_exr(exr_path)
	_check(exr_loaded != null and not exr_loaded.is_empty(), "load_heightmap_exr failed")
	if exr_loaded != null:
		_check(exr_loaded.get_format() == Image.FORMAT_RF, "Loaded EXR must be FORMAT_RF")
		var max_exr_err := 0.0
		for y in range(16):
			for x in range(16):
				var diff := absf(exr_loaded.get_pixel(x, y).r - exr_src.get_pixel(x, y).r)
				if diff > max_exr_err:
					max_exr_err = diff
		_check(max_exr_err < 1e-3, "EXR float precision error too large: %f" % max_exr_err)

	# 3. 16-bit R16/RAW round-trip (little-endian and big-endian + auto-detect square)
	var r16_le_path := _tmp_path("height_le.r16")
	var r16_be_path := _tmp_path("height_be.r16")
	var r16_src := _make_gradient_heightmap(32, 32, -50.0, 200.0)
	_check(Terrain3DUtil.save_heightmap_r16(r16_le_path, r16_src, Vector2(-50.0, 200.0), false) == OK, "save_heightmap_r16 LE failed")
	_check(Terrain3DUtil.save_heightmap_r16(r16_be_path, r16_src, Vector2(-50.0, 200.0), true) == OK, "save_heightmap_r16 BE failed")

	var r16_le_bytes := _read_all_bytes(r16_le_path)
	var r16_be_bytes := _read_all_bytes(r16_be_path)
	_check(r16_le_bytes.size() == 32 * 32 * 2, "R16 LE byte size mismatch")
	_check(r16_be_bytes.size() == 32 * 32 * 2, "R16 BE byte size mismatch")
	# Pixel (1,0) is non-zero; LE and BE byte order must be swapped
	_check(r16_le_bytes[2] == r16_be_bytes[3] and r16_le_bytes[3] == r16_be_bytes[2], "R16 LE vs BE endianness mismatch")

	var r16_le_loaded: Image = Terrain3DUtil.load_heightmap_r16(r16_le_path, Vector2i(32, 32), Vector2(-50.0, 200.0), false)
	var r16_be_loaded: Image = Terrain3DUtil.load_heightmap_r16(r16_be_path, Vector2i(0, 0), Vector2(-50.0, 200.0), true)
	_check(r16_le_loaded != null and r16_be_loaded != null, "load_heightmap_r16 failed")
	if r16_le_loaded != null and r16_be_loaded != null:
		_check(absf(r16_le_loaded.get_pixel(15, 10).r - r16_src.get_pixel(15, 10).r) < 0.01, "R16 LE round-trip mismatch")
		_check(absf(r16_be_loaded.get_pixel(15, 10).r - r16_src.get_pixel(15, 10).r) < 0.01, "R16 BE round-trip mismatch")

	# 4. Malformed / truncated / mismatched file rejection
	var trunc_png_path := _tmp_path("trunc.png")
	_write_all_bytes(trunc_png_path, png_bytes.slice(0, 30))
	_check(Terrain3DUtil.load_heightmap_16bit_png(trunc_png_path, Vector2(0.0, 1.0)) == null, "Truncated PNG must be rejected")
	_check(Terrain3DUtil.get_last_io_error() != OK, "Truncated PNG must set non-OK error")

	var crc_png_path := _tmp_path("bad_crc.png")
	var bad_crc_bytes := png_bytes.duplicate()
	bad_crc_bytes[20] = bad_crc_bytes[20] ^ 0xFF
	_write_all_bytes(crc_png_path, bad_crc_bytes)
	_check(Terrain3DUtil.load_heightmap_16bit_png(crc_png_path, Vector2(0.0, 1.0)) == null, "CRC-corrupt PNG must be rejected")
	_check(Terrain3DUtil.get_last_io_error() == ERR_FILE_CORRUPT, "CRC-corrupt PNG should report ERR_FILE_CORRUPT")

	var rgb8_png_path := _tmp_path("rgb8.png")
	var rgb8 := Image.create_empty(8, 8, false, Image.FORMAT_RGB8)
	rgb8.save_png(rgb8_png_path)
	_check(Terrain3DUtil.load_heightmap_16bit_png(rgb8_png_path, Vector2(0.0, 1.0)) == null, "8-bit RGB PNG must be rejected by 16-bit grayscale loader")

	var bad_exr_path := _tmp_path("bad.exr")
	_write_all_bytes(bad_exr_path, PackedByteArray([0x76, 0x2F, 0x31, 0x01, 0x02, 0x00, 0x00, 0x00, 0x01, 0x02]))
	_check(Terrain3DUtil.load_heightmap_exr(bad_exr_path) == null, "Truncated EXR must be rejected")
	_check(Terrain3DUtil.get_last_io_error() != OK, "Truncated EXR must set non-OK error")

	var trunc_r16_path := _tmp_path("trunc.r16")
	_write_all_bytes(trunc_r16_path, r16_le_bytes.slice(0, r16_le_bytes.size() - 2))
	_check(Terrain3DUtil.load_heightmap_r16(trunc_r16_path, Vector2i(32, 32), Vector2(-50.0, 200.0), false) == null, "Truncated R16 must be rejected")
	_check(Terrain3DUtil.load_heightmap_r16(r16_le_path, Vector2i(64, 64), Vector2(-50.0, 200.0), false) == null, "Mismatched R16 dimensions must be rejected")

	var non_pow2_r16_path := _tmp_path("nonpow2.r16")
	var non_pow2_bytes := PackedByteArray()
	non_pow2_bytes.resize(30 * 30 * 2)
	_write_all_bytes(non_pow2_r16_path, non_pow2_bytes)
	_check(Terrain3DUtil.load_heightmap_r16(non_pow2_r16_path, Vector2i(30, 30), Vector2(0.0, 1.0), false) == null, "Non-power-of-two R16 must be rejected")

	_check(Terrain3DUtil.load_heightmap_16bit_png(_tmp_path("does_not_exist.png"), Vector2(0.0, 1.0)) == null, "Missing PNG must return null")

	# 5. NaN / Inf sanitization (save-side and load-side)
	var dirty_img := Image.create_empty(16, 16, false, Image.FORMAT_RF)
	dirty_img.fill(Color(12.5, 0.0, 0.0))
	dirty_img.set_pixel(0, 0, Color(NAN, 0.0, 0.0))
	dirty_img.set_pixel(1, 0, Color(INF, 0.0, 0.0))
	dirty_img.set_pixel(2, 0, Color(-INF, 0.0, 0.0))
	dirty_img.set_pixel(3, 0, Color(42.5, 0.0, 0.0))

	var san_png := _tmp_path("sanitized.png")
	var san_exr := _tmp_path("sanitized.exr")
	var san_r16 := _tmp_path("sanitized.r16")
	_check(Terrain3DUtil.save_heightmap_16bit_png(san_png, dirty_img, Vector2(0.0, 50.0)) == OK, "Sanitized PNG save failed")
	_check(Terrain3DUtil.save_heightmap_exr(san_exr, dirty_img) == OK, "Sanitized EXR save failed")
	_check(Terrain3DUtil.save_heightmap_r16(san_r16, dirty_img, Vector2(0.0, 50.0), false) == OK, "Sanitized R16 save failed")

	# Also write an unsanitized EXR directly to test load-side NaN/Inf sanitization
	var raw_dirty_exr := _tmp_path("raw_dirty.exr")
	_check(dirty_img.save_exr(raw_dirty_exr, true) == OK, "Direct Image.save_exr failed")

	for pair in [
		["san_png", Terrain3DUtil.load_heightmap_16bit_png(san_png, Vector2(0.0, 50.0))],
		["san_exr", Terrain3DUtil.load_heightmap_exr(san_exr)],
		["san_r16", Terrain3DUtil.load_heightmap_r16(san_r16, Vector2i(16, 16), Vector2(0.0, 50.0), false)],
		["raw_dirty_exr", Terrain3DUtil.load_heightmap_exr(raw_dirty_exr)],
	]:
		var label: String = pair[0]
		var loaded_img: Image = pair[1]
		_check(loaded_img != null and not loaded_img.is_empty(), "%s failed to load" % label)
		if loaded_img != null:
			for y in range(16):
				for x in range(16):
					_check(is_finite(loaded_img.get_pixel(x, y).r), "%s contains non-finite pixel at (%d,%d)" % [label, x, y])
			_check(is_zero_approx(loaded_img.get_pixel(0, 0).r), "%s NaN pixel should sanitize to 0.0" % label)
			_check(absf(loaded_img.get_pixel(3, 0).r - 42.5) < 0.01, "%s valid neighbor pixel corrupted" % label)

	# 6. Async I/O export & import completion
	var async_png := _tmp_path("async.png")
	var async_exr := _tmp_path("async.exr")
	var async_r16 := _tmp_path("async.r16")
	var async_src := _make_gradient_heightmap(32, 32, 0.0, 100.0)

	var export_jobs: Array[int] = [
		Terrain3DUtil.export_heightmap_async(async_png, async_src, Vector2(0.0, 100.0), false),
		Terrain3DUtil.export_heightmap_async(async_exr, async_src),
		Terrain3DUtil.export_heightmap_async(async_r16, async_src, Vector2(0.0, 100.0), true),
	]
	for jid in export_jobs:
		_check(jid > 0, "export_heightmap_async returned invalid job id 0")

	_check(await _wait_for_jobs(export_jobs), "Timed out waiting for async export jobs")
	for jid in export_jobs:
		var res: Dictionary = Terrain3DUtil.get_io_job_result(jid)
		_check(res.get("done", false) == true, "Export job %d not marked done" % jid)
		_check(res.get("ok", false) == true, "Export job %d failed: %s" % [jid, res.get("message", "")])
		_check(res.get("error", -1) == OK, "Export job %d non-OK error" % jid)

	var missing_async := _tmp_path("async_missing.png")
	var import_jobs: Array[int] = [
		Terrain3DUtil.import_heightmap_async(async_png, Vector2i(32, 32), Vector2(0.0, 100.0), false),
		Terrain3DUtil.import_heightmap_async(async_exr),
		Terrain3DUtil.import_heightmap_async(async_r16, Vector2i(32, 32), Vector2(0.0, 100.0), true),
		Terrain3DUtil.import_heightmap_async(missing_async, Vector2i(32, 32), Vector2(0.0, 100.0), false),
	]
	for jid in import_jobs:
		_check(jid > 0, "import_heightmap_async returned invalid job id 0")

	_check(await _wait_for_jobs(import_jobs), "Timed out waiting for async import jobs")

	for i in range(3):
		var jid := import_jobs[i]
		var res: Dictionary = Terrain3DUtil.get_io_job_result(jid)
		_check(res.get("done", false) == true and res.get("ok", false) == true, "Async import job %d failed: %s" % [jid, res.get("message", "")])
		var img: Image = res.get("image", null)
		_check(img != null and not img.is_empty(), "Async import job %d returned null image" % jid)
		if img != null:
			_check(absf(img.get_pixel(16, 16).r - async_src.get_pixel(16, 16).r) < 0.02, "Async import job %d pixel mismatch" % jid)

	var err_res: Dictionary = Terrain3DUtil.get_io_job_result(import_jobs[3])
	_check(err_res.get("done", false) == true, "Missing-file async job should be done")
	_check(err_res.get("ok", true) == false, "Missing-file async job must report ok=false")
	_check(err_res.get("error", OK) != OK, "Missing-file async job must report non-OK error")
	_check(err_res.get("image", null) == null, "Missing-file async job must return null image")

	_cleanup()
	if _failed:
		quit(1)
		return

	print("LINUX_IO_PASS tests=6_groups_ok")
	quit(0)
