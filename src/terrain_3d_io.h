// Copyright © 2023-2026 Cory Petkovsek, Roope Palmroos, and Contributors.

#ifndef TERRAIN3D_IO_H
#define TERRAIN3D_IO_H

#include <cstdint>
#include <string>
#include <vector>

#include <godot_cpp/classes/image.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector2i.hpp>

#include "constants.h"
#include "terrain_3d_interfaces.h"

class Terrain3DIO {
	CLASS_NAME_STATIC("Terrain3DIO");

public:
	static constexpr int32_t MAX_IMAGE_DIM = 16384;
	static constexpr uint64_t MAX_FILE_BYTES = 512ULL * 1024ULL * 1024ULL;
	static constexpr size_t MAX_JOB_HISTORY = 256;

	struct HeightmapBuffer {
		int32_t width = 0;
		int32_t height = 0;
		std::vector<float> pixels;
		uint64_t sanitized_count = 0;
	};

	struct IOResult {
		Error error = OK;
		String message;
		Ref<Image> image;
		uint64_t sanitized_count = 0;
	};

	// Path & validation helpers
	static String resolve_os_path(const String &p_path);
	static uint32_t crc32(const uint8_t *p_data, size_t p_len);
	static bool is_valid_dimensions(const int32_t p_width, const int32_t p_height, const bool p_require_pow2);
	static Error extract_height_buffer(const Ref<Image> &p_image, HeightmapBuffer &r_out);
	static Ref<Image> buffer_to_image(const HeightmapBuffer &p_buf);
	static Ref<Image> sanitize_heightmap_image(const Ref<Image> &p_image, uint64_t *r_sanitized_count = nullptr);

	// 16-bit grayscale PNG
	static Error save_heightmap_16bit_png(const String &p_path, const Ref<Image> &p_image,
			const Vector2 &p_height_range = Vector2(0.f, 0.f));
	static Ref<Image> load_heightmap_16bit_png(const String &p_path,
			const Vector2 &p_height_range = Vector2(0.f, 1.f));
	static IOResult load_heightmap_16bit_png_ex(const String &p_path, const Vector2 &p_height_range);

	// 32-bit float EXR
	static Error save_heightmap_exr(const String &p_path, const Ref<Image> &p_image);
	static Ref<Image> load_heightmap_exr(const String &p_path);
	static IOResult load_heightmap_exr_ex(const String &p_path);

	// 16-bit RAW / R16
	static Error save_heightmap_r16(const String &p_path, const Ref<Image> &p_image,
			const Vector2 &p_height_range = Vector2(0.f, 255.f), const bool p_big_endian = false);
	static Ref<Image> load_heightmap_r16(const String &p_path, const Vector2i &p_size,
			const Vector2 &p_height_range = Vector2(0.f, 255.f), const bool p_big_endian = false,
			const bool p_require_pow2 = true);
	static IOResult load_heightmap_r16_ex(const String &p_path, const Vector2i &p_size,
			const Vector2 &p_height_range, const bool p_big_endian, const bool p_require_pow2 = true);

	// Non-blocking async I/O queue (std::thread + Terrain3DAsyncJobHandle)
	static uint64_t import_heightmap_async(const String &p_path, const Vector2i &p_size = V2I_ZERO,
			const Vector2 &p_height_range = Vector2(0.f, 1.f), const bool p_big_endian = false);
	static uint64_t export_heightmap_async(const String &p_path, const Ref<Image> &p_image,
			const Vector2 &p_height_range = Vector2(0.f, 0.f), const bool p_big_endian = false);
	static bool is_io_job_done(const uint64_t p_job_id);
	static Dictionary get_io_job_result(const uint64_t p_job_id);
	static bool cancel_io_job(const uint64_t p_job_id);
	static void shutdown_async_io();
	static Error get_last_error();
	static String get_last_error_message();
};

#endif // TERRAIN3D_IO_H
