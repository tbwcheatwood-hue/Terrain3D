// Copyright © 2023-2026 Cory Petkovsek, Roope Palmroos, and Contributors.

#include "terrain_3d_io.h"

#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <cstring>
#include <condition_variable>
#include <deque>
#include <filesystem>
#include <fstream>
#include <mutex>
#include <thread>
#include <unordered_map>

#if defined(LINUX_ENABLED) && __has_include(<zlib.h>)
#define TERRAIN3D_USE_ZLIB 1
#include <zlib.h>
#else
#define TERRAIN3D_USE_ZLIB 0
#include <godot_cpp/classes/file_access.hpp>
#endif

#include <godot_cpp/classes/project_settings.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>

#include "logger.h"

namespace {

constexpr uint8_t PNG_SIGNATURE[8] = { 0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A };
constexpr uint8_t EXR_MAGIC[4] = { 0x76, 0x2F, 0x31, 0x01 };

thread_local Error g_last_io_error = OK;
thread_local String g_last_io_error_message;

void set_last_io_error(const Error p_err, const String &p_msg) {
	g_last_io_error = p_err;
	g_last_io_error_message = p_msg;
}

inline uint32_t read_u32_be(const uint8_t *p_ptr) {
	return (uint32_t(p_ptr[0]) << 24) |
			(uint32_t(p_ptr[1]) << 16) |
			(uint32_t(p_ptr[2]) << 8) |
			uint32_t(p_ptr[3]);
}

inline void write_u32_be(std::vector<uint8_t> &p_out, const uint32_t p_val) {
	p_out.push_back(uint8_t((p_val >> 24) & 0xFF));
	p_out.push_back(uint8_t((p_val >> 16) & 0xFF));
	p_out.push_back(uint8_t((p_val >> 8) & 0xFF));
	p_out.push_back(uint8_t(p_val & 0xFF));
}

inline uint8_t paeth_predictor(const int p_a, const int p_b, const int p_c) {
	const int p = p_a + p_b - p_c;
	const int pa = std::abs(p - p_a);
	const int pb = std::abs(p - p_b);
	const int pc = std::abs(p - p_c);
	if (pa <= pb && pa <= pc) {
		return static_cast<uint8_t>(p_a);
	}
	if (pb <= pc) {
		return static_cast<uint8_t>(p_b);
	}
	return static_cast<uint8_t>(p_c);
}

const std::array<uint32_t, 256> &get_crc32_table() {
	static const std::array<uint32_t, 256> table = []() {
		std::array<uint32_t, 256> t{};
		for (uint32_t i = 0; i < 256; ++i) {
			uint32_t c = i;
			for (int k = 0; k < 8; ++k) {
				if (c & 1U) {
					c = 0xEDB88320U ^ (c >> 1);
				} else {
					c >>= 1;
				}
			}
			t[i] = c;
		}
		return t;
	}();
	return table;
}

std::string to_std_string(const String &p_str) {
	const CharString utf8 = p_str.utf8();
	return std::string(utf8.get_data(), static_cast<size_t>(utf8.length()));
}

String to_godot_string(const std::string &p_str) {
	return String::utf8(p_str.c_str(), static_cast<int64_t>(p_str.size()));
}

bool read_file_bytes(const std::string &p_os_path, std::vector<uint8_t> &r_bytes, Error &r_err, std::string &r_msg) {
	if (p_os_path.empty()) {
		r_err = ERR_INVALID_PARAMETER;
		r_msg = "Empty file path";
		return false;
	}

	std::error_code fs_ec;
	if (!std::filesystem::exists(p_os_path, fs_ec)) {
		r_err = ERR_FILE_NOT_FOUND;
		r_msg = "File not found: " + p_os_path;
		return false;
	}
	if (!std::filesystem::is_regular_file(p_os_path, fs_ec)) {
		r_err = ERR_FILE_CANT_OPEN;
		r_msg = "Path is not a regular file: " + p_os_path;
		return false;
	}

	const uint64_t file_size = std::filesystem::file_size(p_os_path, fs_ec);
	if (fs_ec) {
		r_err = ERR_FILE_CANT_READ;
		r_msg = "Failed to stat file: " + p_os_path;
		return false;
	}
	if (file_size == 0) {
		r_err = ERR_FILE_CORRUPT;
		r_msg = "File is empty: " + p_os_path;
		return false;
	}
	if (file_size > Terrain3DIO::MAX_FILE_BYTES) {
		r_err = ERR_FILE_CANT_READ;
		r_msg = "File exceeds maximum allowed size: " + p_os_path;
		return false;
	}

	std::ifstream ifs(p_os_path, std::ios::binary);
	if (!ifs.is_open()) {
		r_err = ERR_FILE_CANT_OPEN;
		r_msg = "Cannot open file for reading: " + p_os_path;
		return false;
	}

	r_bytes.resize(static_cast<size_t>(file_size));
	if (!ifs.read(reinterpret_cast<char *>(r_bytes.data()), static_cast<std::streamsize>(file_size))) {
		r_bytes.clear();
		r_err = ERR_FILE_CANT_READ;
		r_msg = "Failed to read complete file: " + p_os_path;
		return false;
	}

	r_err = OK;
	r_msg.clear();
	return true;
}

bool write_file_bytes(const std::string &p_os_path, const uint8_t *p_data, const size_t p_size, Error &r_err, std::string &r_msg) {
	if (p_os_path.empty()) {
		r_err = ERR_INVALID_PARAMETER;
		r_msg = "Empty file path";
		return false;
	}
	std::ofstream ofs(p_os_path, std::ios::binary | std::ios::trunc);
	if (!ofs.is_open()) {
		r_err = ERR_CANT_CREATE;
		r_msg = "Cannot open file for writing: " + p_os_path;
		return false;
	}
	if (p_size > 0 && !ofs.write(reinterpret_cast<const char *>(p_data), static_cast<std::streamsize>(p_size))) {
		r_err = ERR_FILE_CANT_WRITE;
		r_msg = "Failed writing file: " + p_os_path;
		return false;
	}
	ofs.flush();
	if (!ofs.good()) {
		r_err = ERR_FILE_CANT_WRITE;
		r_msg = "Failed flushing file: " + p_os_path;
		return false;
	}
	r_err = OK;
	r_msg.clear();
	return true;
}

bool zlib_compress_bytes(const std::vector<uint8_t> &p_raw, std::vector<uint8_t> &r_compressed, std::string &r_msg) {
#if TERRAIN3D_USE_ZLIB
	uLongf bound = compressBound(static_cast<uLong>(p_raw.size()));
	r_compressed.resize(static_cast<size_t>(bound));
	int rc = compress2(r_compressed.data(), &bound, p_raw.data(), static_cast<uLong>(p_raw.size()), Z_DEFAULT_COMPRESSION);
	if (rc != Z_OK) {
		r_compressed.clear();
		r_msg = "zlib compress2 failed";
		return false;
	}
	r_compressed.resize(static_cast<size_t>(bound));
	return true;
#else
	PackedByteArray src;
	src.resize(static_cast<int64_t>(p_raw.size()));
	if (!p_raw.empty()) {
		std::memcpy(src.ptrw(), p_raw.data(), p_raw.size());
	}
	PackedByteArray dst = src.compress(FileAccess::COMPRESSION_DEFLATE);
	if (dst.is_empty() && !p_raw.empty()) {
		r_msg = "Godot deflate compression failed";
		return false;
	}
	r_compressed.assign(dst.ptr(), dst.ptr() + dst.size());
	return true;
#endif
}

bool zlib_decompress_exact(const std::vector<uint8_t> &p_compressed, const size_t p_expected_size, std::vector<uint8_t> &r_raw, std::string &r_msg) {
	if (p_compressed.empty()) {
		r_msg = "Empty compressed IDAT stream";
		return false;
	}
#if TERRAIN3D_USE_ZLIB
	r_raw.resize(p_expected_size);
	z_stream strm{};
	if (inflateInit(&strm) != Z_OK) {
		r_raw.clear();
		r_msg = "zlib inflateInit failed";
		return false;
	}
	strm.next_in = const_cast<Bytef *>(p_compressed.data());
	strm.avail_in = static_cast<uInt>(p_compressed.size());
	strm.next_out = r_raw.data();
	strm.avail_out = static_cast<uInt>(p_expected_size);

	int rc = inflate(&strm, Z_FINISH);
	const uLong total_out = strm.total_out;
	const uInt avail_in = strm.avail_in;
	inflateEnd(&strm);

	if (rc != Z_STREAM_END || total_out != p_expected_size || avail_in != 0) {
		r_raw.clear();
		r_msg = "Corrupt or truncated zlib stream in PNG IDAT";
		return false;
	}
	return true;
#else
	PackedByteArray src;
	src.resize(static_cast<int64_t>(p_compressed.size()));
	std::memcpy(src.ptrw(), p_compressed.data(), p_compressed.size());
	PackedByteArray dst = src.decompress(static_cast<int64_t>(p_expected_size), FileAccess::COMPRESSION_DEFLATE);
	if (static_cast<size_t>(dst.size()) != p_expected_size) {
		r_raw.clear();
		r_msg = "Corrupt or truncated zlib stream in PNG IDAT";
		return false;
	}
	r_raw.assign(dst.ptr(), dst.ptr() + dst.size());
	return true;
#endif
}

void append_png_chunk(std::vector<uint8_t> &p_out, const char p_type[4], const uint8_t *p_data, const uint32_t p_len) {
	write_u32_be(p_out, p_len);
	const size_t type_offset = p_out.size();
	p_out.insert(p_out.end(), p_type, p_type + 4);
	if (p_len > 0 && p_data != nullptr) {
		p_out.insert(p_out.end(), p_data, p_data + p_len);
	}
	const uint32_t crc = Terrain3DIO::crc32(p_out.data() + type_offset, 4 + size_t(p_len));
	write_u32_be(p_out, crc);
}

bool encode_16bit_png_bytes(const Terrain3DIO::HeightmapBuffer &p_buf, const Vector2 &p_height_range, std::vector<uint8_t> &r_png, Error &r_err, std::string &r_msg) {
	if (!Terrain3DIO::is_valid_dimensions(p_buf.width, p_buf.height, false)) {
		r_err = ERR_INVALID_PARAMETER;
		r_msg = "Invalid image dimensions for PNG export";
		return false;
	}
	const size_t pixel_count = size_t(p_buf.width) * size_t(p_buf.height);
	if (p_buf.pixels.size() != pixel_count) {
		r_err = ERR_INVALID_DATA;
		r_msg = "Pixel buffer size mismatch";
		return false;
	}
	if (!std::isfinite(p_height_range.x) || !std::isfinite(p_height_range.y) || p_height_range.y < p_height_range.x) {
		r_err = ERR_INVALID_PARAMETER;
		r_msg = "Invalid height range for PNG export";
		return false;
	}

	double min_h = 0.0;
	double max_h = 1.0;
	if (p_height_range.y > p_height_range.x) {
		min_h = double(p_height_range.x);
		max_h = double(p_height_range.y);
	} else {
		float img_min = 0.0f;
		float img_max = 0.0f;
		bool found_finite = false;
		for (size_t i = 0; i < pixel_count; ++i) {
			const float v = p_buf.pixels[i];
			if (!std::isfinite(v)) {
				continue;
			}
			if (!found_finite) {
				img_min = v;
				img_max = v;
				found_finite = true;
			} else {
				img_min = std::min(img_min, v);
				img_max = std::max(img_max, v);
			}
		}
		if (img_min >= 0.0f && img_max <= 1.0f) {
			min_h = 0.0;
			max_h = 1.0;
		} else if (img_max > img_min) {
			min_h = double(img_min);
			max_h = double(img_max);
		} else {
			min_h = double(img_min);
			max_h = double(img_min) + 1.0;
		}
	}

	const double inv_span = (max_h > min_h) ? (1.0 / (max_h - min_h)) : 0.0;
	const size_t row_bytes = 1 + size_t(p_buf.width) * 2;
	std::vector<uint8_t> raw(size_t(p_buf.height) * row_bytes);

	for (int32_t y = 0; y < p_buf.height; ++y) {
		uint8_t *row_ptr = raw.data() + size_t(y) * row_bytes;
		row_ptr[0] = 0; // Filter type 0 (None)
		const float *src_row = p_buf.pixels.data() + size_t(y) * size_t(p_buf.width);
		for (int32_t x = 0; x < p_buf.width; ++x) {
			const float h = std::isfinite(src_row[x]) ? src_row[x] : 0.0f;
			double t = (double(h) - min_h) * inv_span;
			t = std::clamp(t, 0.0, 1.0);
			const uint16_t u16 = static_cast<uint16_t>(std::lround(t * 65535.0));
			row_ptr[1 + size_t(x) * 2] = uint8_t((u16 >> 8) & 0xFF);
			row_ptr[2 + size_t(x) * 2] = uint8_t(u16 & 0xFF);
		}
	}

	std::vector<uint8_t> compressed;
	if (!zlib_compress_bytes(raw, compressed, r_msg)) {
		r_err = ERR_CANT_CREATE;
		return false;
	}

	r_png.clear();
	r_png.reserve(8 + 25 + 12 + compressed.size() + 12);
	r_png.insert(r_png.end(), PNG_SIGNATURE, PNG_SIGNATURE + 8);

	std::vector<uint8_t> ihdr;
	ihdr.reserve(13);
	write_u32_be(ihdr, static_cast<uint32_t>(p_buf.width));
	write_u32_be(ihdr, static_cast<uint32_t>(p_buf.height));
	ihdr.push_back(16); // bit depth
	ihdr.push_back(0);  // color type 0 = grayscale
	ihdr.push_back(0);  // compression method 0
	ihdr.push_back(0);  // filter method 0
	ihdr.push_back(0);  // interlace method 0
	append_png_chunk(r_png, "IHDR", ihdr.data(), 13);

	append_png_chunk(r_png, "IDAT", compressed.data(), static_cast<uint32_t>(compressed.size()));
	append_png_chunk(r_png, "IEND", nullptr, 0);

	r_err = OK;
	r_msg.clear();
	return true;
}

bool decode_16bit_png_bytes(const std::vector<uint8_t> &p_png, const Vector2 &p_height_range, Terrain3DIO::HeightmapBuffer &r_out, Error &r_err, std::string &r_msg) {
	if (!std::isfinite(p_height_range.x) || !std::isfinite(p_height_range.y) || p_height_range.y < p_height_range.x) {
		r_err = ERR_INVALID_PARAMETER;
		r_msg = "Invalid height range for PNG import";
		return false;
	}

	// Minimum PNG: 8 sig + 25 IHDR + 12 IDAT + 12 IEND = 57 bytes
	if (p_png.size() < 57) {
		r_err = ERR_FILE_CORRUPT;
		r_msg = "Truncated PNG file (too small)";
		return false;
	}
	if (std::memcmp(p_png.data(), PNG_SIGNATURE, 8) != 0) {
		r_err = ERR_FILE_UNRECOGNIZED;
		r_msg = "Invalid PNG magic signature";
		return false;
	}

	size_t offset = 8;
	bool saw_ihdr = false;
	bool saw_iend = false;
	int32_t width = 0;
	int32_t height = 0;
	std::vector<uint8_t> idat_stream;

	while (offset < p_png.size()) {
		if (p_png.size() - offset < 12) {
			r_err = ERR_FILE_CORRUPT;
			r_msg = "Truncated PNG chunk header";
			return false;
		}
		const uint32_t chunk_len = read_u32_be(p_png.data() + offset);
		if (chunk_len > 0x7FFFFFFFU || uint64_t(chunk_len) > uint64_t(p_png.size() - offset - 12)) {
			r_err = ERR_FILE_CORRUPT;
			r_msg = "Truncated PNG chunk payload";
			return false;
		}

		const uint8_t *type_ptr = p_png.data() + offset + 4;
		const uint8_t *data_ptr = p_png.data() + offset + 8;
		const uint32_t expected_crc = read_u32_be(data_ptr + chunk_len);
		const uint32_t actual_crc = Terrain3DIO::crc32(type_ptr, 4 + size_t(chunk_len));
		if (actual_crc != expected_crc) {
			r_err = ERR_FILE_CORRUPT;
			r_msg = "PNG chunk CRC32 mismatch";
			return false;
		}

		const bool is_ihdr = (std::memcmp(type_ptr, "IHDR", 4) == 0);
		const bool is_idat = (std::memcmp(type_ptr, "IDAT", 4) == 0);
		const bool is_iend = (std::memcmp(type_ptr, "IEND", 4) == 0);

		if (!saw_ihdr) {
			if (!is_ihdr || chunk_len != 13) {
				r_err = ERR_FILE_CORRUPT;
				r_msg = "PNG missing valid leading IHDR chunk";
				return false;
			}
			const uint32_t w_u32 = read_u32_be(data_ptr);
			const uint32_t h_u32 = read_u32_be(data_ptr + 4);
			if (w_u32 == 0 || h_u32 == 0 ||
					w_u32 > uint32_t(Terrain3DIO::MAX_IMAGE_DIM) ||
					h_u32 > uint32_t(Terrain3DIO::MAX_IMAGE_DIM)) {
				r_err = ERR_INVALID_DATA;
				r_msg = "PNG dimensions out of valid range";
				return false;
			}
			width = static_cast<int32_t>(w_u32);
			height = static_cast<int32_t>(h_u32);

			const uint8_t bit_depth = data_ptr[8];
			const uint8_t color_type = data_ptr[9];
			const uint8_t compression = data_ptr[10];
			const uint8_t filter = data_ptr[11];
			const uint8_t interlace = data_ptr[12];
			if (bit_depth != 16 || color_type != 0 || compression != 0 || filter != 0 || interlace != 0) {
				r_err = ERR_INVALID_DATA;
				r_msg = "PNG must be 16-bit non-interlaced grayscale (color_type=0, bit_depth=16)";
				return false;
			}
			saw_ihdr = true;
		} else {
			if (is_ihdr) {
				r_err = ERR_FILE_CORRUPT;
				r_msg = "Duplicate PNG IHDR chunk";
				return false;
			}
			if (saw_iend) {
				r_err = ERR_FILE_CORRUPT;
				r_msg = "Unexpected PNG chunk after IEND";
				return false;
			}
			if (is_idat) {
				idat_stream.insert(idat_stream.end(), data_ptr, data_ptr + chunk_len);
			} else if (is_iend) {
				if (chunk_len != 0) {
					r_err = ERR_FILE_CORRUPT;
					r_msg = "Non-empty PNG IEND chunk";
					return false;
				}
				saw_iend = true;
			}
		}

		offset += 12 + size_t(chunk_len);
	}

	if (!saw_ihdr || !saw_iend || idat_stream.empty()) {
		r_err = ERR_FILE_CORRUPT;
		r_msg = "Incomplete PNG stream (missing IDAT or IEND)";
		return false;
	}

	const uint64_t stride = uint64_t(width) * 2ULL;
	const uint64_t expected_raw_size_u64 = uint64_t(height) * (1ULL + stride);
	constexpr uint64_t MAX_PNG_RAW_BYTES =
			uint64_t(Terrain3DIO::MAX_IMAGE_DIM) * (1ULL + uint64_t(Terrain3DIO::MAX_IMAGE_DIM) * 2ULL);
	if (expected_raw_size_u64 > MAX_PNG_RAW_BYTES) {
		r_err = ERR_INVALID_DATA;
		r_msg = "Decoded PNG scanline size exceeds safety limit";
		return false;
	}
	const size_t expected_raw_size = static_cast<size_t>(expected_raw_size_u64);

	std::vector<uint8_t> raw;
	if (!zlib_decompress_exact(idat_stream, expected_raw_size, raw, r_msg)) {
		r_err = ERR_FILE_CORRUPT;
		return false;
	}

	const size_t row_bytes = static_cast<size_t>(stride);
	constexpr size_t bpp = 2;
	std::vector<uint8_t> prev_row(row_bytes, 0);
	std::vector<uint8_t> curr_row(row_bytes, 0);

	r_out.width = width;
	r_out.height = height;
	r_out.pixels.resize(size_t(width) * size_t(height));
	r_out.sanitized_count = 0;

	const double min_h = double(p_height_range.x);
	const double span = double(p_height_range.y) - min_h;

	for (int32_t y = 0; y < height; ++y) {
		const uint8_t *src = raw.data() + size_t(y) * (1 + row_bytes);
		const uint8_t filter_type = src[0];
		if (filter_type > 4) {
			r_out.pixels.clear();
			r_err = ERR_FILE_CORRUPT;
			r_msg = "Invalid PNG scanline filter type";
			return false;
		}
		const uint8_t *filtered = src + 1;

		for (size_t i = 0; i < row_bytes; ++i) {
			const uint8_t x_val = filtered[i];
			const uint8_t a = (i >= bpp) ? curr_row[i - bpp] : 0;
			const uint8_t b = prev_row[i];
			const uint8_t c = (i >= bpp) ? prev_row[i - bpp] : 0;

			uint8_t recon = x_val;
			switch (filter_type) {
				case 0:
					recon = x_val;
					break;
				case 1:
					recon = static_cast<uint8_t>(x_val + a);
					break;
				case 2:
					recon = static_cast<uint8_t>(x_val + b);
					break;
				case 3:
					recon = static_cast<uint8_t>(x_val + ((int(a) + int(b)) >> 1));
					break;
				case 4:
					recon = static_cast<uint8_t>(x_val + paeth_predictor(int(a), int(b), int(c)));
					break;
				default:
					break;
			}
			curr_row[i] = recon;
		}

		float *dst_row = r_out.pixels.data() + size_t(y) * size_t(width);
		for (int32_t x = 0; x < width; ++x) {
			const uint16_t u16 = (uint16_t(curr_row[size_t(x) * 2]) << 8) |
					uint16_t(curr_row[size_t(x) * 2 + 1]);
			float val = static_cast<float>((double(u16) / 65535.0) * span + min_h);
			if (!std::isfinite(val)) {
				val = 0.0f;
				r_out.sanitized_count++;
			}
			dst_row[x] = val;
		}
		std::swap(prev_row, curr_row);
	}

	r_err = OK;
	r_msg.clear();
	return true;
}

bool encode_r16_bytes(const Terrain3DIO::HeightmapBuffer &p_buf, const Vector2 &p_height_range, const bool p_big_endian, std::vector<uint8_t> &r_raw, Error &r_err, std::string &r_msg) {
	if (!Terrain3DIO::is_valid_dimensions(p_buf.width, p_buf.height, true)) {
		r_err = ERR_INVALID_PARAMETER;
		r_msg = "R16 dimensions must be powers of two within [1, 16384]";
		return false;
	}
	if (!std::isfinite(p_height_range.x) || !std::isfinite(p_height_range.y) || p_height_range.y < p_height_range.x) {
		r_err = ERR_INVALID_PARAMETER;
		r_msg = "Invalid height range for R16 export";
		return false;
	}
	const size_t pixel_count = size_t(p_buf.width) * size_t(p_buf.height);
	if (p_buf.pixels.size() != pixel_count) {
		r_err = ERR_INVALID_DATA;
		r_msg = "Pixel buffer size mismatch";
		return false;
	}

	const double min_h = double(p_height_range.x);
	const double max_h = double(p_height_range.y);
	const double inv_span = (max_h > min_h) ? (1.0 / (max_h - min_h)) : 0.0;

	r_raw.resize(pixel_count * 2);
	for (size_t i = 0; i < pixel_count; ++i) {
		const float h = std::isfinite(p_buf.pixels[i]) ? p_buf.pixels[i] : 0.0f;
		double t = (double(h) - min_h) * inv_span;
		t = std::clamp(t, 0.0, 1.0);
		const uint16_t u16 = static_cast<uint16_t>(std::lround(t * 65535.0));
		if (p_big_endian) {
			r_raw[i * 2] = uint8_t((u16 >> 8) & 0xFF);
			r_raw[i * 2 + 1] = uint8_t(u16 & 0xFF);
		} else {
			r_raw[i * 2] = uint8_t(u16 & 0xFF);
			r_raw[i * 2 + 1] = uint8_t((u16 >> 8) & 0xFF);
		}
	}

	r_err = OK;
	r_msg.clear();
	return true;
}

bool decode_r16_bytes(const std::vector<uint8_t> &p_bytes, const Vector2i &p_size, const Vector2 &p_height_range, const bool p_big_endian, const bool p_require_pow2, Terrain3DIO::HeightmapBuffer &r_out, Error &r_err, std::string &r_msg) {
	if (!std::isfinite(p_height_range.x) || !std::isfinite(p_height_range.y) || p_height_range.y < p_height_range.x) {
		r_err = ERR_INVALID_PARAMETER;
		r_msg = "Invalid height range for R16 import";
		return false;
	}
	if (p_bytes.size() < 2 || (p_bytes.size() % 2) != 0) {
		r_err = ERR_FILE_CORRUPT;
		r_msg = "R16 file size must be a positive even byte count";
		return false;
	}

	int32_t width = p_size.x;
	int32_t height = p_size.y;
	if (p_size == V2I_ZERO) {
		const uint64_t pixels = uint64_t(p_bytes.size()) / 2ULL;
		const int64_t side = static_cast<int64_t>(std::llround(std::sqrt(double(pixels))));
		if (side <= 0 || uint64_t(side) * uint64_t(side) * 2ULL != uint64_t(p_bytes.size())) {
			r_err = ERR_INVALID_DATA;
			r_msg = "Cannot auto-detect square R16 dimensions from byte size";
			return false;
		}
		if (side > Terrain3DIO::MAX_IMAGE_DIM) {
			r_err = ERR_INVALID_DATA;
			r_msg = "Auto-detected R16 dimensions exceed maximum limit";
			return false;
		}
		width = static_cast<int32_t>(side);
		height = static_cast<int32_t>(side);
	}

	if (!Terrain3DIO::is_valid_dimensions(width, height, p_require_pow2)) {
		r_err = ERR_INVALID_PARAMETER;
		r_msg = p_require_pow2
				? "R16 dimensions must be powers of two within [1, 16384]"
				: "R16 dimensions out of bounds [1, 16384]";
		return false;
	}

	const uint64_t expected_bytes = uint64_t(width) * uint64_t(height) * 2ULL;
	if (expected_bytes != uint64_t(p_bytes.size())) {
		r_err = ERR_FILE_CORRUPT;
		r_msg = "R16 byte-size mismatch (expected width * height * 2 bytes)";
		return false;
	}

	const size_t pixel_count = size_t(width) * size_t(height);
	r_out.width = width;
	r_out.height = height;
	r_out.pixels.resize(pixel_count);
	r_out.sanitized_count = 0;

	const double min_h = double(p_height_range.x);
	const double span = double(p_height_range.y) - min_h;

	for (size_t i = 0; i < pixel_count; ++i) {
		const uint16_t u16 = p_big_endian
				? ((uint16_t(p_bytes[i * 2]) << 8) | uint16_t(p_bytes[i * 2 + 1]))
				: ((uint16_t(p_bytes[i * 2 + 1]) << 8) | uint16_t(p_bytes[i * 2]));
		float h = static_cast<float>((double(u16) / 65535.0) * span + min_h);
		if (!std::isfinite(h)) {
			h = 0.0f;
			r_out.sanitized_count++;
		}
		r_out.pixels[i] = h;
	}

	r_err = OK;
	r_msg.clear();
	return true;
}

bool validate_exr_header_file(const std::string &p_os_path, Error &r_err, std::string &r_msg) {
	if (p_os_path.empty()) {
		r_err = ERR_INVALID_PARAMETER;
		r_msg = "Empty file path";
		return false;
	}
	std::error_code fs_ec;
	if (!std::filesystem::exists(p_os_path, fs_ec)) {
		r_err = ERR_FILE_NOT_FOUND;
		r_msg = "File not found: " + p_os_path;
		return false;
	}
	if (!std::filesystem::is_regular_file(p_os_path, fs_ec)) {
		r_err = ERR_FILE_CANT_OPEN;
		r_msg = "Path is not a regular file: " + p_os_path;
		return false;
	}
	const uint64_t file_size = std::filesystem::file_size(p_os_path, fs_ec);
	if (fs_ec) {
		r_err = ERR_FILE_CANT_READ;
		r_msg = "Failed to stat file: " + p_os_path;
		return false;
	}
	if (file_size < 16) {
		r_err = ERR_FILE_CORRUPT;
		r_msg = "Truncated EXR file";
		return false;
	}
	if (file_size > Terrain3DIO::MAX_FILE_BYTES) {
		r_err = ERR_FILE_CANT_READ;
		r_msg = "EXR file exceeds maximum allowed size: " + p_os_path;
		return false;
	}

	std::ifstream ifs(p_os_path, std::ios::binary);
	if (!ifs.is_open()) {
		r_err = ERR_FILE_CANT_OPEN;
		r_msg = "Cannot open EXR file: " + p_os_path;
		return false;
	}

	const size_t header_cap = static_cast<size_t>(std::min<uint64_t>(file_size, 65536ULL));
	std::vector<uint8_t> bytes(header_cap);
	if (!ifs.read(reinterpret_cast<char *>(bytes.data()), static_cast<std::streamsize>(header_cap))) {
		r_err = ERR_FILE_CANT_READ;
		r_msg = "Failed to read EXR header: " + p_os_path;
		return false;
	}
	if (std::memcmp(bytes.data(), EXR_MAGIC, 4) != 0) {
		r_err = ERR_FILE_UNRECOGNIZED;
		r_msg = "Invalid EXR magic bytes";
		return false;
	}
	if (bytes[4] != 2) {
		r_err = ERR_FILE_UNRECOGNIZED;
		r_msg = "Unsupported EXR version";
		return false;
	}

	// Parse OpenEXR header attributes to validate dataWindow bounds before decoding
	size_t off = 8;
	auto read_cstr = [&](std::string &r_str) -> bool {
		const size_t start = off;
		while (off < bytes.size() && bytes[off] != 0) {
			++off;
		}
		if (off >= bytes.size()) {
			return false;
		}
		r_str.assign(reinterpret_cast<const char *>(bytes.data() + start), off - start);
		++off;
		return true;
	};
	auto read_i32_le = [&](const size_t p_at) -> int32_t {
		uint32_t u = uint32_t(bytes[p_at]) |
				(uint32_t(bytes[p_at + 1]) << 8) |
				(uint32_t(bytes[p_at + 2]) << 16) |
				(uint32_t(bytes[p_at + 3]) << 24);
		int32_t s = 0;
		std::memcpy(&s, &u, sizeof(s));
		return s;
	};
	auto read_u32_le = [&](const size_t p_at) -> uint32_t {
		return uint32_t(bytes[p_at]) |
				(uint32_t(bytes[p_at + 1]) << 8) |
				(uint32_t(bytes[p_at + 2]) << 16) |
				(uint32_t(bytes[p_at + 3]) << 24);
	};

	bool saw_data_window = false;
	while (off < bytes.size()) {
		if (bytes[off] == 0) {
			break;
		}
		std::string attr_name;
		std::string attr_type;
		if (!read_cstr(attr_name) || !read_cstr(attr_type)) {
			break;
		}
		if (off + 4 > bytes.size()) {
			r_err = ERR_FILE_CORRUPT;
			r_msg = "Truncated EXR attribute header";
			return false;
		}
		const uint32_t attr_size = read_u32_le(off);
		off += 4;
		if (uint64_t(off) + uint64_t(attr_size) > uint64_t(bytes.size())) {
			// Attribute payload exceeds 64 KiB prefix; if beyond file_size it is corrupt.
			if (uint64_t(off) + uint64_t(attr_size) > file_size) {
				r_err = ERR_FILE_CORRUPT;
				r_msg = "Truncated EXR attribute payload";
				return false;
			}
			break;
		}
		if (attr_name == "dataWindow" && attr_type == "box2i" && attr_size == 16) {
			const int32_t x_min = read_i32_le(off);
			const int32_t y_min = read_i32_le(off + 4);
			const int32_t x_max = read_i32_le(off + 8);
			const int32_t y_max = read_i32_le(off + 12);
			const int64_t w = int64_t(x_max) - int64_t(x_min) + 1;
			const int64_t h = int64_t(y_max) - int64_t(y_min) + 1;
			if (w < 1 || h < 1 || w > Terrain3DIO::MAX_IMAGE_DIM || h > Terrain3DIO::MAX_IMAGE_DIM) {
				r_err = ERR_INVALID_DATA;
				r_msg = "EXR dataWindow dimensions out of bounds";
				return false;
			}
			saw_data_window = true;
			break;
		}
		off += size_t(attr_size);
	}
	(void)saw_data_window;

	r_err = OK;
	r_msg.clear();
	return true;
}

enum class IOJobKind : uint8_t {
	IMPORT = 0,
	EXPORT = 1,
};

struct IOJobRecord {
	Terrain3DAsyncJobPtr handle;
	IOJobKind kind = IOJobKind::IMPORT;
	String original_path;
	std::string os_path;
	std::string ext;
	Vector2i r16_size = V2I_ZERO;
	Vector2 height_range = Vector2(0.f, 1.f);
	bool big_endian = false;

	Terrain3DIO::HeightmapBuffer buffer;
	Error error = OK;
	std::string message;
};

class AsyncIOQueue {
private:
	std::mutex _mutex;
	std::condition_variable _cv;
	std::deque<uint64_t> _pending_queue;
	std::deque<uint64_t> _completed_order;
	std::unordered_map<uint64_t, std::shared_ptr<IOJobRecord>> _jobs;
	uint64_t _next_job_id = 1;
	bool _stopping = false;
	std::thread _worker;

	void ensure_worker_started_locked() {
		if (!_worker.joinable() && !_stopping) {
			_worker = std::thread(&AsyncIOQueue::worker_loop, this);
		}
	}

	void prune_history_locked() {
		constexpr size_t MAX_RETAINED_BUFFER_BYTES = 128ULL * 1024ULL * 1024ULL;
		size_t retained_bytes = 0;
		for (const uint64_t id : _completed_order) {
			auto it = _jobs.find(id);
			if (it != _jobs.end()) {
				retained_bytes += it->second->buffer.pixels.size() * sizeof(float);
			}
		}
		while (_completed_order.size() > Terrain3DIO::MAX_JOB_HISTORY ||
				(retained_bytes > MAX_RETAINED_BUFFER_BYTES && _completed_order.size() > 1)) {
			const uint64_t old_id = _completed_order.front();
			_completed_order.pop_front();
			auto it = _jobs.find(old_id);
			if (it != _jobs.end() && it->second->handle->is_done()) {
				retained_bytes -= it->second->buffer.pixels.size() * sizeof(float);
				_jobs.erase(it);
			}
		}
	}

	void execute_job(const std::shared_ptr<IOJobRecord> &p_job) {
		const auto t0 = std::chrono::steady_clock::now();

		if (p_job->handle->cancel_requested.load(std::memory_order_acquire)) {
			p_job->error = ERR_SKIP;
			p_job->message = "Cancelled before execution";
			p_job->handle->state.store(Terrain3DAsyncJobHandle::CANCELLED, std::memory_order_release);
			return;
		}

		p_job->handle->state.store(Terrain3DAsyncJobHandle::RUNNING, std::memory_order_release);

		Error err = OK;
		std::string msg;
		bool ok = false;

		if (p_job->kind == IOJobKind::IMPORT) {
			if (p_job->ext == "png") {
				std::vector<uint8_t> bytes;
				if (read_file_bytes(p_job->os_path, bytes, err, msg)) {
					ok = decode_16bit_png_bytes(bytes, p_job->height_range, p_job->buffer, err, msg);
				}
			} else if (p_job->ext == "r16" || p_job->ext == "raw") {
				std::vector<uint8_t> bytes;
				if (read_file_bytes(p_job->os_path, bytes, err, msg)) {
					ok = decode_r16_bytes(bytes, p_job->r16_size, p_job->height_range, p_job->big_endian, true, p_job->buffer, err, msg);
				}
			} else if (p_job->ext == "exr") {
				if (validate_exr_header_file(p_job->os_path, err, msg)) {
					Ref<Image> img = Image::load_from_file(to_godot_string(p_job->os_path));
					if (img.is_null() || img->is_empty()) {
						err = ERR_FILE_CORRUPT;
						msg = "Failed to decode EXR image: " + p_job->os_path;
					} else {
						err = Terrain3DIO::extract_height_buffer(img, p_job->buffer);
						if (err == OK) {
							ok = true;
						} else {
							msg = "Invalid EXR image dimensions or format";
						}
					}
				}
			} else {
				err = ERR_INVALID_PARAMETER;
				msg = "Unsupported async import extension: " + p_job->ext;
			}
		} else {
			if (p_job->ext == "png") {
				std::vector<uint8_t> encoded;
				if (encode_16bit_png_bytes(p_job->buffer, p_job->height_range, encoded, err, msg)) {
					ok = write_file_bytes(p_job->os_path, encoded.data(), encoded.size(), err, msg);
				}
			} else if (p_job->ext == "r16" || p_job->ext == "raw") {
				std::vector<uint8_t> encoded;
				if (encode_r16_bytes(p_job->buffer, p_job->height_range, p_job->big_endian, encoded, err, msg)) {
					ok = write_file_bytes(p_job->os_path, encoded.data(), encoded.size(), err, msg);
				}
			} else if (p_job->ext == "exr") {
				Ref<Image> img = Terrain3DIO::buffer_to_image(p_job->buffer);
				if (img.is_null() || img->is_empty()) {
					err = ERR_INVALID_DATA;
					msg = "Failed to construct EXR export image";
				} else {
					err = img->save_exr(to_godot_string(p_job->os_path), true);
					ok = (err == OK);
					if (!ok) {
						msg = "Godot Image::save_exr failed";
					}
				}
			} else {
				err = ERR_INVALID_PARAMETER;
				msg = "Unsupported async export extension: " + p_job->ext;
			}
		}

		const auto t1 = std::chrono::steady_clock::now();
		const uint64_t us = static_cast<uint64_t>(
				std::chrono::duration_cast<std::chrono::microseconds>(t1 - t0).count());
		p_job->handle->latency_us.store(us, std::memory_order_release);

		p_job->error = ok ? OK : err;
		p_job->message = msg;

		if (p_job->kind == IOJobKind::EXPORT) {
			std::vector<float>().swap(p_job->buffer.pixels);
		}

		if (p_job->handle->cancel_requested.load(std::memory_order_acquire)) {
			p_job->handle->state.store(Terrain3DAsyncJobHandle::CANCELLED, std::memory_order_release);
		} else {
			p_job->handle->state.store(
					ok ? Terrain3DAsyncJobHandle::COMPLETED : Terrain3DAsyncJobHandle::FAILED,
					std::memory_order_release);
		}
	}

	void worker_loop() {
		for (;;) {
			std::shared_ptr<IOJobRecord> job;
			{
				std::unique_lock<std::mutex> lock(_mutex);
				_cv.wait(lock, [this]() { return _stopping || !_pending_queue.empty(); });
				if (_stopping) {
					while (!_pending_queue.empty()) {
						const uint64_t rem_id = _pending_queue.front();
						_pending_queue.pop_front();
						auto rem_it = _jobs.find(rem_id);
						if (rem_it != _jobs.end()) {
							rem_it->second->error = ERR_SKIP;
							rem_it->second->message = "Cancelled during shutdown";
							rem_it->second->handle->state.store(Terrain3DAsyncJobHandle::CANCELLED, std::memory_order_release);
						}
					}
					return;
				}
				const uint64_t job_id = _pending_queue.front();
				_pending_queue.pop_front();
				auto it = _jobs.find(job_id);
				if (it != _jobs.end()) {
					job = it->second;
				}
			}
			if (job) {
				execute_job(job);
				std::lock_guard<std::mutex> lock(_mutex);
				_completed_order.push_back(job->handle->id);
				prune_history_locked();
			}
		}
	}

public:
	void shutdown() {
		{
			std::lock_guard<std::mutex> lock(_mutex);
			_stopping = true;
		}
		_cv.notify_all();
		if (_worker.joinable()) {
			_worker.join();
		}
	}

	~AsyncIOQueue() {
		shutdown();
	}

	uint64_t enqueue(std::shared_ptr<IOJobRecord> p_job) {
		std::lock_guard<std::mutex> lock(_mutex);
		if (_stopping) {
			return 0;
		}
		ensure_worker_started_locked();
		const uint64_t id = _next_job_id++;
		p_job->handle = std::make_shared<Terrain3DAsyncJobHandle>();
		p_job->handle->id = id;
		p_job->handle->state.store(Terrain3DAsyncJobHandle::PENDING, std::memory_order_release);
		_jobs[id] = std::move(p_job);
		_pending_queue.push_back(id);
		_cv.notify_one();
		return id;
	}

	bool is_done(const uint64_t p_job_id) {
		if (p_job_id == 0) {
			return false;
		}
		std::lock_guard<std::mutex> lock(_mutex);
		auto it = _jobs.find(p_job_id);
		if (it == _jobs.end()) {
			return false;
		}
		return it->second->handle->is_done();
	}

	bool cancel(const uint64_t p_job_id) {
		if (p_job_id == 0) {
			return false;
		}
		std::lock_guard<std::mutex> lock(_mutex);
		auto it = _jobs.find(p_job_id);
		if (it == _jobs.end()) {
			return false;
		}
		if (it->second->handle->is_done()) {
			return false;
		}
		it->second->handle->request_cancel();
		return true;
	}

	Dictionary get_result(const uint64_t p_job_id) {
		Dictionary out;
		out["job_id"] = p_job_id;
		out["found"] = false;
		out["done"] = false;
		out["ok"] = false;
		out["error"] = static_cast<int>(ERR_DOES_NOT_EXIST);
		out["state"] = static_cast<int>(Terrain3DAsyncJobHandle::FAILED);
		out["latency_us"] = uint64_t(0);
		out["sanitized_count"] = uint64_t(0);

		if (p_job_id == 0) {
			out["message"] = "Invalid job id 0";
			return out;
		}

		std::shared_ptr<IOJobRecord> job;
		{
			std::lock_guard<std::mutex> lock(_mutex);
			auto it = _jobs.find(p_job_id);
			if (it == _jobs.end()) {
				out["message"] = "Unknown or evicted job id";
				return out;
			}
			job = it->second;
		}

		const Terrain3DAsyncJobHandle::State st = job->handle->get_state();
		const bool done = (st == Terrain3DAsyncJobHandle::COMPLETED ||
				st == Terrain3DAsyncJobHandle::CANCELLED ||
				st == Terrain3DAsyncJobHandle::FAILED);

		out["found"] = true;
		out["done"] = done;
		out["state"] = static_cast<int>(st);
		out["path"] = job->original_path;
		out["kind"] = (job->kind == IOJobKind::IMPORT) ? "import" : "export";
		out["latency_us"] = job->handle->latency_us.load(std::memory_order_acquire);

		if (!done) {
			out["error"] = static_cast<int>(ERR_BUSY);
			out["message"] = "Job still pending or running";
			return out;
		}

		out["error"] = static_cast<int>(job->error);
		out["ok"] = (st == Terrain3DAsyncJobHandle::COMPLETED && job->error == OK);
		out["message"] = to_godot_string(job->message);
		out["sanitized_count"] = job->buffer.sanitized_count;

		if (job->kind == IOJobKind::IMPORT && st == Terrain3DAsyncJobHandle::COMPLETED && job->error == OK) {
			out["image"] = Terrain3DIO::buffer_to_image(job->buffer);
		} else {
			out["image"] = Ref<Image>();
		}
		return out;
	}
};

AsyncIOQueue &get_async_io_queue() {
	static AsyncIOQueue queue;
	return queue;
}

} // namespace

String Terrain3DIO::resolve_os_path(const String &p_path) {
	if (p_path.is_empty()) {
		return String();
	}
	if (p_path.begins_with("res://") || p_path.begins_with("user://")) {
		ProjectSettings *ps = ProjectSettings::get_singleton();
		if (ps) {
			return ps->globalize_path(p_path);
		}
	}
	return p_path;
}

uint32_t Terrain3DIO::crc32(const uint8_t *p_data, const size_t p_len) {
	const auto &table = get_crc32_table();
	uint32_t crc = 0xFFFFFFFFU;
	for (size_t i = 0; i < p_len; ++i) {
		crc = table[(crc ^ p_data[i]) & 0xFFU] ^ (crc >> 8);
	}
	return crc ^ 0xFFFFFFFFU;
}

bool Terrain3DIO::is_valid_dimensions(const int32_t p_width, const int32_t p_height, const bool p_require_pow2) {
	if (p_width <= 0 || p_height <= 0 || p_width > MAX_IMAGE_DIM || p_height > MAX_IMAGE_DIM) {
		return false;
	}
	if (p_require_pow2 && (!Math::is_power_of_2(p_width) || !Math::is_power_of_2(p_height))) {
		return false;
	}
	return true;
}

Error Terrain3DIO::extract_height_buffer(const Ref<Image> &p_image, HeightmapBuffer &r_out) {
	if (p_image.is_null() || p_image->is_empty()) {
		return ERR_INVALID_PARAMETER;
	}
	const int32_t w = p_image->get_width();
	const int32_t h = p_image->get_height();
	if (!is_valid_dimensions(w, h, false)) {
		return ERR_INVALID_PARAMETER;
	}

	Ref<Image> work = p_image;
	if (work->is_compressed()) {
		work = p_image->duplicate();
		if (work.is_null() || work->decompress() != OK) {
			return ERR_INVALID_DATA;
		}
	}

	const size_t count = size_t(w) * size_t(h);
	r_out.width = w;
	r_out.height = h;
	r_out.pixels.resize(count);
	r_out.sanitized_count = 0;

	if (work->get_format() == Image::FORMAT_RF) {
		const PackedByteArray bytes = work->get_data();
		if (size_t(bytes.size()) < count * sizeof(float)) {
			r_out.pixels.clear();
			return ERR_INVALID_DATA;
		}
		const float *src = reinterpret_cast<const float *>(bytes.ptr());
		for (size_t i = 0; i < count; ++i) {
			float v = src[i];
			if (!std::isfinite(v)) {
				v = 0.0f;
				r_out.sanitized_count++;
			}
			r_out.pixels[i] = v;
		}
	} else {
		for (int32_t y = 0; y < h; ++y) {
			for (int32_t x = 0; x < w; ++x) {
				float v = work->get_pixel(x, y).r;
				if (!std::isfinite(v)) {
					v = 0.0f;
					r_out.sanitized_count++;
				}
				r_out.pixels[size_t(y) * size_t(w) + size_t(x)] = v;
			}
		}
	}
	return OK;
}

Ref<Image> Terrain3DIO::buffer_to_image(const HeightmapBuffer &p_buf) {
	if (!is_valid_dimensions(p_buf.width, p_buf.height, false)) {
		return Ref<Image>();
	}
	const size_t count = size_t(p_buf.width) * size_t(p_buf.height);
	if (p_buf.pixels.size() != count) {
		return Ref<Image>();
	}
	PackedByteArray data;
	data.resize(static_cast<int64_t>(count * sizeof(float)));
	std::memcpy(data.ptrw(), p_buf.pixels.data(), count * sizeof(float));
	return Image::create_from_data(p_buf.width, p_buf.height, false, Image::FORMAT_RF, data);
}

Ref<Image> Terrain3DIO::sanitize_heightmap_image(const Ref<Image> &p_image, uint64_t *r_sanitized_count) {
	HeightmapBuffer buf;
	if (extract_height_buffer(p_image, buf) != OK) {
		return Ref<Image>();
	}
	if (r_sanitized_count) {
		*r_sanitized_count = buf.sanitized_count;
	}
	return buffer_to_image(buf);
}

Error Terrain3DIO::save_heightmap_16bit_png(const String &p_path, const Ref<Image> &p_image, const Vector2 &p_height_range) {
	if (p_path.is_empty() || p_image.is_null() || p_image->is_empty()) {
		set_last_io_error(ERR_INVALID_PARAMETER, "Invalid path or image for 16-bit PNG save");
		return ERR_INVALID_PARAMETER;
	}

	HeightmapBuffer buf;
	Error err = extract_height_buffer(p_image, buf);
	if (err != OK) {
		set_last_io_error(err, "Failed extracting heightmap image for 16-bit PNG save");
		return err;
	}
	if (buf.sanitized_count > 0) {
		LOG(WARN, "Sanitized ", buf.sanitized_count, " non-finite pixel(s) before saving 16-bit PNG: ", p_path);
	}

	std::vector<uint8_t> png_bytes;
	std::string msg;
	if (!encode_16bit_png_bytes(buf, p_height_range, png_bytes, err, msg)) {
		const String gmsg = to_godot_string(msg);
		set_last_io_error(err, gmsg);
		LOG(ERROR, gmsg);
		return err;
	}

	const std::string os_path = to_std_string(resolve_os_path(p_path));
	if (!write_file_bytes(os_path, png_bytes.data(), png_bytes.size(), err, msg)) {
		const String gmsg = to_godot_string(msg);
		set_last_io_error(err, gmsg);
		LOG(ERROR, gmsg);
		return err;
	}

	set_last_io_error(OK, String());
	return OK;
}

Terrain3DIO::IOResult Terrain3DIO::load_heightmap_16bit_png_ex(const String &p_path, const Vector2 &p_height_range) {
	IOResult res;
	if (p_path.is_empty()) {
		res.error = ERR_INVALID_PARAMETER;
		res.message = "Empty path for 16-bit PNG load";
		set_last_io_error(res.error, res.message);
		return res;
	}

	const std::string os_path = to_std_string(resolve_os_path(p_path));
	std::vector<uint8_t> bytes;
	std::string msg;
	if (!read_file_bytes(os_path, bytes, res.error, msg)) {
		res.message = to_godot_string(msg);
		set_last_io_error(res.error, res.message);
		LOG(ERROR, res.message);
		return res;
	}

	HeightmapBuffer buf;
	if (!decode_16bit_png_bytes(bytes, p_height_range, buf, res.error, msg)) {
		res.message = to_godot_string(msg);
		set_last_io_error(res.error, res.message);
		LOG(ERROR, res.message);
		return res;
	}

	res.sanitized_count = buf.sanitized_count;
	res.image = buffer_to_image(buf);
	if (res.image.is_null() || res.image->is_empty()) {
		res.error = ERR_CANT_CREATE;
		res.message = "Failed creating Godot Image from decoded 16-bit PNG";
		set_last_io_error(res.error, res.message);
		return res;
	}

	res.error = OK;
	set_last_io_error(OK, String());
	return res;
}

Ref<Image> Terrain3DIO::load_heightmap_16bit_png(const String &p_path, const Vector2 &p_height_range) {
	return load_heightmap_16bit_png_ex(p_path, p_height_range).image;
}

Error Terrain3DIO::save_heightmap_exr(const String &p_path, const Ref<Image> &p_image) {
	if (p_path.is_empty() || p_image.is_null() || p_image->is_empty()) {
		set_last_io_error(ERR_INVALID_PARAMETER, "Invalid path or image for EXR save");
		return ERR_INVALID_PARAMETER;
	}

	uint64_t sanitized = 0;
	Ref<Image> clean = sanitize_heightmap_image(p_image, &sanitized);
	if (clean.is_null() || clean->is_empty()) {
		set_last_io_error(ERR_INVALID_DATA, "Failed to sanitize image for EXR save");
		return ERR_INVALID_DATA;
	}
	if (sanitized > 0) {
		LOG(WARN, "Sanitized ", sanitized, " non-finite pixel(s) before saving EXR: ", p_path);
	}

	const String os_path = resolve_os_path(p_path);
	const Error err = clean->save_exr(os_path, true);
	if (err != OK) {
		set_last_io_error(err, "Failed saving EXR file: " + os_path);
		LOG(ERROR, "Failed saving EXR file: ", os_path, " error=", err);
		return err;
	}
	set_last_io_error(OK, String());
	return OK;
}

Terrain3DIO::IOResult Terrain3DIO::load_heightmap_exr_ex(const String &p_path) {
	IOResult res;
	if (p_path.is_empty()) {
		res.error = ERR_INVALID_PARAMETER;
		res.message = "Empty path for EXR load";
		set_last_io_error(res.error, res.message);
		return res;
	}

	const String os_path = resolve_os_path(p_path);
	const std::string os_path_std = to_std_string(os_path);
	std::string msg;
	if (!validate_exr_header_file(os_path_std, res.error, msg)) {
		res.message = to_godot_string(msg);
		set_last_io_error(res.error, res.message);
		LOG(ERROR, res.message);
		return res;
	}

	Ref<Image> raw_img = Image::load_from_file(os_path);
	if (raw_img.is_null() || raw_img->is_empty()) {
		res.error = ERR_FILE_CORRUPT;
		res.message = "Corrupt or unreadable EXR file: " + os_path;
		set_last_io_error(res.error, res.message);
		LOG(ERROR, res.message);
		return res;
	}

	HeightmapBuffer buf;
	res.error = extract_height_buffer(raw_img, buf);
	if (res.error != OK) {
		res.message = "Invalid EXR image dimensions or data: " + os_path;
		set_last_io_error(res.error, res.message);
		return res;
	}
	if (buf.sanitized_count > 0) {
		LOG(WARN, "Sanitized ", buf.sanitized_count, " non-finite pixel(s) loaded from EXR: ", p_path);
	}

	res.sanitized_count = buf.sanitized_count;
	res.image = buffer_to_image(buf);
	if (res.image.is_null() || res.image->is_empty()) {
		res.error = ERR_CANT_CREATE;
		res.message = "Failed creating Godot Image from EXR";
		set_last_io_error(res.error, res.message);
		return res;
	}

	res.error = OK;
	set_last_io_error(OK, String());
	return res;
}

Ref<Image> Terrain3DIO::load_heightmap_exr(const String &p_path) {
	return load_heightmap_exr_ex(p_path).image;
}

Error Terrain3DIO::save_heightmap_r16(const String &p_path, const Ref<Image> &p_image, const Vector2 &p_height_range, const bool p_big_endian) {
	if (p_path.is_empty() || p_image.is_null() || p_image->is_empty()) {
		set_last_io_error(ERR_INVALID_PARAMETER, "Invalid path or image for R16 save");
		return ERR_INVALID_PARAMETER;
	}

	HeightmapBuffer buf;
	Error err = extract_height_buffer(p_image, buf);
	if (err != OK) {
		set_last_io_error(err, "Failed extracting heightmap image for R16 save");
		return err;
	}
	if (buf.sanitized_count > 0) {
		LOG(WARN, "Sanitized ", buf.sanitized_count, " non-finite pixel(s) before saving R16: ", p_path);
	}

	std::vector<uint8_t> raw_bytes;
	std::string msg;
	if (!encode_r16_bytes(buf, p_height_range, p_big_endian, raw_bytes, err, msg)) {
		const String gmsg = to_godot_string(msg);
		set_last_io_error(err, gmsg);
		LOG(ERROR, gmsg);
		return err;
	}

	const std::string os_path = to_std_string(resolve_os_path(p_path));
	if (!write_file_bytes(os_path, raw_bytes.data(), raw_bytes.size(), err, msg)) {
		const String gmsg = to_godot_string(msg);
		set_last_io_error(err, gmsg);
		LOG(ERROR, gmsg);
		return err;
	}

	set_last_io_error(OK, String());
	return OK;
}

Terrain3DIO::IOResult Terrain3DIO::load_heightmap_r16_ex(const String &p_path, const Vector2i &p_size,
		const Vector2 &p_height_range, const bool p_big_endian, const bool p_require_pow2) {
	IOResult res;
	if (p_path.is_empty()) {
		res.error = ERR_INVALID_PARAMETER;
		res.message = "Empty path for R16 load";
		set_last_io_error(res.error, res.message);
		return res;
	}

	const std::string os_path = to_std_string(resolve_os_path(p_path));
	std::vector<uint8_t> bytes;
	std::string msg;
	if (!read_file_bytes(os_path, bytes, res.error, msg)) {
		res.message = to_godot_string(msg);
		set_last_io_error(res.error, res.message);
		LOG(ERROR, res.message);
		return res;
	}

	HeightmapBuffer buf;
	if (!decode_r16_bytes(bytes, p_size, p_height_range, p_big_endian, p_require_pow2, buf, res.error, msg)) {
		res.message = to_godot_string(msg);
		set_last_io_error(res.error, res.message);
		LOG(ERROR, res.message);
		return res;
	}

	res.sanitized_count = buf.sanitized_count;
	res.image = buffer_to_image(buf);
	if (res.image.is_null() || res.image->is_empty()) {
		res.error = ERR_CANT_CREATE;
		res.message = "Failed creating Godot Image from R16";
		set_last_io_error(res.error, res.message);
		return res;
	}

	res.error = OK;
	set_last_io_error(OK, String());
	return res;
}

Ref<Image> Terrain3DIO::load_heightmap_r16(const String &p_path, const Vector2i &p_size,
		const Vector2 &p_height_range, const bool p_big_endian, const bool p_require_pow2) {
	return load_heightmap_r16_ex(p_path, p_size, p_height_range, p_big_endian, p_require_pow2).image;
}

uint64_t Terrain3DIO::import_heightmap_async(const String &p_path, const Vector2i &p_size,
		const Vector2 &p_height_range, const bool p_big_endian) {
	if (p_path.is_empty()) {
		set_last_io_error(ERR_INVALID_PARAMETER, "Empty path for async heightmap import");
		return 0;
	}
	auto job = std::make_shared<IOJobRecord>();
	job->kind = IOJobKind::IMPORT;
	job->original_path = p_path;
	job->os_path = to_std_string(resolve_os_path(p_path));
	job->ext = to_std_string(p_path.get_extension().to_lower());
	job->r16_size = p_size;
	job->height_range = p_height_range;
	job->big_endian = p_big_endian;
	return get_async_io_queue().enqueue(std::move(job));
}

uint64_t Terrain3DIO::export_heightmap_async(const String &p_path, const Ref<Image> &p_image,
		const Vector2 &p_height_range, const bool p_big_endian) {
	if (p_path.is_empty() || p_image.is_null() || p_image->is_empty()) {
		set_last_io_error(ERR_INVALID_PARAMETER, "Invalid path or image for async heightmap export");
		return 0;
	}
	auto job = std::make_shared<IOJobRecord>();
	job->kind = IOJobKind::EXPORT;
	job->original_path = p_path;
	job->os_path = to_std_string(resolve_os_path(p_path));
	job->ext = to_std_string(p_path.get_extension().to_lower());
	job->height_range = p_height_range;
	job->big_endian = p_big_endian;

	const Error err = extract_height_buffer(p_image, job->buffer);
	if (err != OK) {
		set_last_io_error(err, "Invalid image for async heightmap export");
		return 0;
	}
	return get_async_io_queue().enqueue(std::move(job));
}

bool Terrain3DIO::is_io_job_done(const uint64_t p_job_id) {
	return get_async_io_queue().is_done(p_job_id);
}

Dictionary Terrain3DIO::get_io_job_result(const uint64_t p_job_id) {
	return get_async_io_queue().get_result(p_job_id);
}

bool Terrain3DIO::cancel_io_job(const uint64_t p_job_id) {
	return get_async_io_queue().cancel(p_job_id);
}

void Terrain3DIO::shutdown_async_io() {
	get_async_io_queue().shutdown();
}

Error Terrain3DIO::get_last_error() {
	return g_last_io_error;
}

String Terrain3DIO::get_last_error_message() {
	return g_last_io_error_message;
}
