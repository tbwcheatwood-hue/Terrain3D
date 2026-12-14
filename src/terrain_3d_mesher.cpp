// Copyright © 2023-2026 Cory Petkovsek, Roope Palmroos, and Contributors.

#include "terrain_3d_mesher.h"
#include "godot_compat.h"

#include <algorithm>
#include <cmath>

#include <godot_cpp/classes/camera3d.hpp>
#include <godot_cpp/classes/rendering_server.hpp>
#include <godot_cpp/classes/viewport.hpp>
#include <godot_cpp/classes/world3d.hpp>
#include <godot_cpp/core/version.hpp>

#include "logger.h"
#include "terrain_3d.h"
#include "terrain_3d_data.h"
#include "terrain_3d_interfaces.h"
#include "terrain_3d_material.h"
#include "terrain_3d_region.h"

namespace {

constexpr real_t SKIRT_DEPTH = 0.25f;
constexpr int SUBWATER_SAMPLE_RES = 5;

struct ActiveRegionBounds {
	Rect2 xz_rect;
	Vector2 height_range = V2_ZERO;
	bool range_uninitialized = false;
};

static inline bool _aabb_in_frustum(const AABB &p_aabb, const Plane *p_planes, const int p_plane_count) {
	const Vector3 half_extents = p_aabb.size * 0.5f;
	const Vector3 center = p_aabb.position + half_extents;
	for (int i = 0; i < p_plane_count; ++i) {
		const Plane &p = p_planes[i];
		const Vector3 neg_vertex(
				(p.normal.x > 0.0f) ? -half_extents.x : half_extents.x,
				(p.normal.y > 0.0f) ? -half_extents.y : half_extents.y,
				(p.normal.z > 0.0f) ? -half_extents.z : half_extents.z);
		if (p.is_point_over(center + neg_vertex)) {
			return false;
		}
	}
	return true;
}

static inline bool _rect_overlaps_xz(const Rect2 &p_rect, const real_t p_min_x, const real_t p_max_x,
		const real_t p_min_z, const real_t p_max_z) {
	return p_min_x <= (p_rect.position.x + p_rect.size.x) &&
			p_max_x >= p_rect.position.x &&
			p_min_z <= (p_rect.position.y + p_rect.size.y) &&
			p_max_z >= p_rect.position.y;
}

} // namespace

///////////////////////////
// Private Functions
///////////////////////////

bool Terrain3DMesher::_is_ocean_mesher() const {
	return _terrain != nullptr && _terrain->get_ocean_mesher() == this;
}

Vector2i Terrain3DMesher::_get_mesh_grid_size(const MeshType p_type) const {
	switch (p_type) {
		case TILE:
		case STANDARD_TILE:
			return V2I(_mesh_size);
		case EDGE_A:
		case STANDARD_EDGE_A:
			return Vector2i(2, _mesh_size * 4 + 8);
		case EDGE_B:
		case STANDARD_EDGE_B:
			return Vector2i(_mesh_size * 4 + 4, 2);
		case FILL_A:
			return Vector2i(4, _mesh_size);
		case FILL_B:
			return Vector2i(_mesh_size, 4);
		case STANDARD_TRIM_A:
			return Vector2i(2, _mesh_size * 4 + 2);
		case STANDARD_TRIM_B:
			return Vector2i(_mesh_size * 4 + 2, 2);
		default:
			return V2I(_mesh_size);
	}
}

void Terrain3DMesher::_generate_mesh_types() {
	_clear_mesh_types();
	LOG(INFO, "Generating all Mesh segments for clipmap of size ", _mesh_size);
	// Create initial set of Mesh blocks to build the clipmap
	// # 0 TILE - mesh_size x mesh_size tiles
	_mesh_rids.push_back(_generate_mesh(V2I(_mesh_size)));
	// # 1 EDGE_A - 2 by (mesh_size * 4 + 8) strips to bridge LOD transitions along +-Z axis
	_mesh_rids.push_back(_generate_mesh(Vector2i(2, _mesh_size * 4 + 8)));
	// # 2 EDGE_B - (mesh_size * 4 + 4) by 2 strips to bridge LOD transitions along +-X axis
	_mesh_rids.push_back(_generate_mesh(Vector2i(_mesh_size * 4 + 4, 2)));
	// # 3 FILL_A - 4 by mesh_size
	_mesh_rids.push_back(_generate_mesh(Vector2i(4, _mesh_size)));
	// # 4 FILL_B - mesh_size by 4
	_mesh_rids.push_back(_generate_mesh(Vector2i(_mesh_size, 4)));
	// # 5 STANDARD_TRIM_A - 2 by (mesh_size * 4 + 2) strips for LOD0 +-Z axis edge
	_mesh_rids.push_back(_generate_mesh(Vector2i(2, _mesh_size * 4 + 2), true));
	// # 6 STANDARD_TRIM_B - (mesh_size * 4 + 2) by 2 strips for LOD0 +-X axis edge
	_mesh_rids.push_back(_generate_mesh(Vector2i(_mesh_size * 4 + 2, 2), true));
	// # 7 STANDARD_TILE - mesh_size x mesh_size tiles
	_mesh_rids.push_back(_generate_mesh(Vector2i(_mesh_size, _mesh_size), true));
	// # 8 STANDARD_EDGE_A - 2 by (mesh_size * 4 + 8) strips to bridge LOD transitions along +-Z axis
	_mesh_rids.push_back(_generate_mesh(Vector2i(2, _mesh_size * 4 + 8), true));
	// # 9 STANDARD_EDGE_B - (mesh_size * 4 + 4) by 2 strips to bridge LOD transitions along +-X axis
	_mesh_rids.push_back(_generate_mesh(Vector2i(_mesh_size * 4 + 4, 2), true));
}

RID Terrain3DMesher::_generate_mesh(const Vector2i &p_size, const bool p_standard_grid) {
	PackedVector3Array vertices;
	PackedInt32Array indices;
	PackedColorArray colors;
	AABB aabb = AABB(Vector3(0.f, -SKIRT_DEPTH, 0.f), Vector3(p_size.x, 0.1f + SKIRT_DEPTH, p_size.y));
	LOG(DEBUG, "Generating vertices and indices for a", p_standard_grid ? " symmetric " : " standard ", "grid mesh of width: ", p_size.x, " and height: ", p_size.y);

	const int w = p_size.x;
	const int h = p_size.y;
	const real_t morph_band = CLAMP(_lod_morph_range, 0.01f, 0.5f);

	const int surface_vert_count = (w + 1) * (h + 1);
	const int skirt_vert_count = 2 * (w + 1) + 2 * (h + 1);
	vertices.resize(surface_vert_count + skirt_vert_count);
	colors.resize(surface_vert_count + skirt_vert_count);

	Vector3 *v_ptr = vertices.ptrw();
	Color *c_ptr = colors.ptrw();

	// Generate surface vertices with per-vertex LOD boundary morph weights in ARRAY_COLOR:
	// Color(morph_weight, edge_skirt_flag, 0.0, 1.0)
	int v_idx = 0;
	for (int y = 0; y <= h; ++y) {
		const real_t v = (h > 0) ? real_t(y) / real_t(h) : 0.f;
		const real_t dist_v = MIN(v, 1.0f - v);
		for (int x = 0; x <= w; ++x) {
			const real_t u = (w > 0) ? real_t(x) / real_t(w) : 0.f;
			const real_t dist_u = MIN(u, 1.0f - u);
			const real_t edge_dist = MIN(dist_u, dist_v);
			const real_t morph_weight = 1.0f - CLAMP(edge_dist / morph_band, 0.0f, 1.0f);
			v_ptr[v_idx] = Vector3(real_t(x), 0.f, real_t(y));
			c_ptr[v_idx] = Color(morph_weight, 0.0f, 0.0f, 1.0f);
			++v_idx;
		}
	}

	// Generate indices for quads with alternating diagonals
	const int surface_index_count = w * h * 6;
	const int skirt_index_count = (2 * w + 2 * h) * 6;
	indices.resize(surface_index_count + skirt_index_count);
	int32_t *i_ptr = indices.ptrw();
	int i_idx = 0;

	for (int y = 0; y < h; ++y) {
		for (int x = 0; x < w; ++x) {
			const int bottom_left = y * (w + 1) + x;
			const int bottom_right = bottom_left + 1;
			const int top_left = (y + 1) * (w + 1) + x;
			const int top_right = top_left + 1;

			if ((x + y) % 2 == 0 || p_standard_grid) {
				i_ptr[i_idx++] = bottom_left;
				i_ptr[i_idx++] = top_right;
				i_ptr[i_idx++] = top_left;

				i_ptr[i_idx++] = bottom_left;
				i_ptr[i_idx++] = bottom_right;
				i_ptr[i_idx++] = top_right;
			} else {
				i_ptr[i_idx++] = bottom_left;
				i_ptr[i_idx++] = bottom_right;
				i_ptr[i_idx++] = top_left;

				i_ptr[i_idx++] = top_left;
				i_ptr[i_idx++] = bottom_right;
				i_ptr[i_idx++] = top_right;
			}
		}
	}

	// Add boundary skirt vertices and stitching triangles along all 4 outer edges
	const Color skirt_color(1.0f, 1.0f, 0.0f, 1.0f);

	// 1. South edge (y = 0, outward normal -Z)
	const int base_south = v_idx;
	for (int x = 0; x <= w; ++x) {
		v_ptr[v_idx] = Vector3(real_t(x), -SKIRT_DEPTH, 0.f);
		c_ptr[v_idx] = skirt_color;
		++v_idx;
	}
	for (int x = 0; x < w; ++x) {
		const int surf0 = x;
		const int surf1 = x + 1;
		const int skirt0 = base_south + x;
		const int skirt1 = base_south + x + 1;
		i_ptr[i_idx++] = surf1;
		i_ptr[i_idx++] = surf0;
		i_ptr[i_idx++] = skirt0;
		i_ptr[i_idx++] = surf1;
		i_ptr[i_idx++] = skirt0;
		i_ptr[i_idx++] = skirt1;
	}

	// 2. North edge (y = h, outward normal +Z)
	const int base_north = v_idx;
	for (int x = 0; x <= w; ++x) {
		v_ptr[v_idx] = Vector3(real_t(x), -SKIRT_DEPTH, real_t(h));
		c_ptr[v_idx] = skirt_color;
		++v_idx;
	}
	for (int x = 0; x < w; ++x) {
		const int surf0 = h * (w + 1) + x;
		const int surf1 = surf0 + 1;
		const int skirt0 = base_north + x;
		const int skirt1 = base_north + x + 1;
		i_ptr[i_idx++] = surf0;
		i_ptr[i_idx++] = surf1;
		i_ptr[i_idx++] = skirt1;
		i_ptr[i_idx++] = surf0;
		i_ptr[i_idx++] = skirt1;
		i_ptr[i_idx++] = skirt0;
	}

	// 3. West edge (x = 0, outward normal -X)
	const int base_west = v_idx;
	for (int y = 0; y <= h; ++y) {
		v_ptr[v_idx] = Vector3(0.f, -SKIRT_DEPTH, real_t(y));
		c_ptr[v_idx] = skirt_color;
		++v_idx;
	}
	for (int y = 0; y < h; ++y) {
		const int surf0 = y * (w + 1);
		const int surf1 = (y + 1) * (w + 1);
		const int skirt0 = base_west + y;
		const int skirt1 = base_west + y + 1;
		i_ptr[i_idx++] = surf0;
		i_ptr[i_idx++] = surf1;
		i_ptr[i_idx++] = skirt1;
		i_ptr[i_idx++] = surf0;
		i_ptr[i_idx++] = skirt1;
		i_ptr[i_idx++] = skirt0;
	}

	// 4. East edge (x = w, outward normal +X)
	const int base_east = v_idx;
	for (int y = 0; y <= h; ++y) {
		v_ptr[v_idx] = Vector3(real_t(w), -SKIRT_DEPTH, real_t(y));
		c_ptr[v_idx] = skirt_color;
		++v_idx;
	}
	for (int y = 0; y < h; ++y) {
		const int surf0 = y * (w + 1) + w;
		const int surf1 = (y + 1) * (w + 1) + w;
		const int skirt0 = base_east + y;
		const int skirt1 = base_east + y + 1;
		i_ptr[i_idx++] = surf1;
		i_ptr[i_idx++] = surf0;
		i_ptr[i_idx++] = skirt0;
		i_ptr[i_idx++] = surf1;
		i_ptr[i_idx++] = skirt0;
		i_ptr[i_idx++] = skirt1;
	}

	return _instantiate_mesh(vertices, indices, colors, aabb);
}

RID Terrain3DMesher::_instantiate_mesh(const PackedVector3Array &p_vertices, const PackedInt32Array &p_indices,
		const PackedColorArray &p_colors, const AABB &p_aabb) {
	Array arrays;
	arrays.resize(RenderingServer::ARRAY_MAX);
	arrays[RenderingServer::ARRAY_VERTEX] = p_vertices;
	arrays[RenderingServer::ARRAY_INDEX] = p_indices;
	arrays[RenderingServer::ARRAY_COLOR] = p_colors;

	PackedVector3Array normals;
	normals.resize(p_vertices.size());
	normals.fill(V3_UP);
	arrays[RenderingServer::ARRAY_NORMAL] = normals;

	PackedFloat32Array tangents;
	tangents.resize(p_vertices.size() * 4);
	tangents.fill(0.0f);
	arrays[RenderingServer::ARRAY_TANGENT] = tangents;

	LOG(DEBUG, "Creating mesh via the Rendering server");
	RID mesh = RS->mesh_create();
	RS->mesh_add_surface_from_arrays(mesh, RenderingServer::PRIMITIVE_TRIANGLES, arrays);

	LOG(DEBUG, "Setting custom aabb: ", p_aabb.position, ", ", p_aabb.size);
	RS->mesh_set_custom_aabb(mesh, p_aabb);
	RS->mesh_surface_set_material(mesh, 0, _material.is_valid() ? _material : RID());

	return mesh;
}

void Terrain3DMesher::_generate_clipmap() {
	_clear_clipmap();
	_generate_mesh_types();
	_generate_offset_data();

	const int total_lods = _lods + _tessellation_level;
	const int higher_lods = MAX(total_lods - 1, 0);
	LOG(DEBUG, "Creating MultiMesh batches for clipmap of size ", _mesh_size, " for ", total_lods, " LODs");

	std::array<int, MESH_TYPE_COUNT> capacities{};
	if (total_lods > 0) {
		capacities[STANDARD_TILE] = 16;
		capacities[STANDARD_EDGE_A] = 2;
		capacities[STANDARD_EDGE_B] = 2;
		capacities[STANDARD_TRIM_A] = 2;
		capacities[STANDARD_TRIM_B] = 2;
		capacities[TILE] = 12 * higher_lods;
		capacities[EDGE_A] = 2 * higher_lods;
		capacities[EDGE_B] = 2 * higher_lods;
		capacities[FILL_A] = 2 * higher_lods;
		capacities[FILL_B] = 2 * higher_lods;
	}

	for (int m = 0; m < MESH_TYPE_COUNT; ++m) {
		MultiMeshBatch &batch = _batches[m];
		batch.capacity = capacities[m];
		batch.visible_count = 0;
		const RID mesh_rid = _mesh_rids[m];
		batch.local_mesh_aabb = RS->mesh_get_custom_aabb(mesh_rid);
		batch.multimesh = RS->multimesh_create();
		if (batch.capacity > 0) {
			RS->multimesh_allocate_data(batch.multimesh, batch.capacity,
					RenderingServer::MULTIMESH_TRANSFORM_3D, false, true, false);
			RS->multimesh_set_mesh(batch.multimesh, mesh_rid);
			RS->multimesh_set_visible_instances(batch.multimesh, 0);
		}
		batch.instance = RS->instance_create2(batch.multimesh, _scenario);
		RS->instance_set_visible(batch.instance, false);
	}

	_segments.clear();
	_lod_ring_aabbs.clear();
	_lod_segment_ranges.clear();
	_lod_ring_aabbs.resize(total_lods);
	_lod_segment_ranges.resize(total_lods);

	for (int level = 0; level < total_lods; ++level) {
		const int seg_start = static_cast<int>(_segments.size());
		const bool is_lod0 = (level == 0);

		const MeshType tile_type = is_lod0 ? STANDARD_TILE : TILE;
		const int tile_amount = is_lod0 ? 16 : 12;
		const Vector2i tile_size = _get_mesh_grid_size(tile_type);
		for (int i = 0; i < tile_amount; ++i) {
			ClipmapSegment seg;
			seg.mesh_type = tile_type;
			seg.lod = level;
			seg.grid_size = tile_size;
			_segments.push_back(seg);
		}

		const MeshType edge_a_type = is_lod0 ? STANDARD_EDGE_A : EDGE_A;
		const Vector2i edge_a_size = _get_mesh_grid_size(edge_a_type);
		for (int i = 0; i < 2; ++i) {
			ClipmapSegment seg;
			seg.mesh_type = edge_a_type;
			seg.lod = level;
			seg.grid_size = edge_a_size;
			_segments.push_back(seg);
		}

		const MeshType edge_b_type = is_lod0 ? STANDARD_EDGE_B : EDGE_B;
		const Vector2i edge_b_size = _get_mesh_grid_size(edge_b_type);
		for (int i = 0; i < 2; ++i) {
			ClipmapSegment seg;
			seg.mesh_type = edge_b_type;
			seg.lod = level;
			seg.grid_size = edge_b_size;
			_segments.push_back(seg);
		}

		const MeshType fill_a_type = is_lod0 ? STANDARD_TRIM_A : FILL_A;
		const Vector2i fill_a_size = _get_mesh_grid_size(fill_a_type);
		for (int i = 0; i < 2; ++i) {
			ClipmapSegment seg;
			seg.mesh_type = fill_a_type;
			seg.lod = level;
			seg.grid_size = fill_a_size;
			_segments.push_back(seg);
		}

		const MeshType fill_b_type = is_lod0 ? STANDARD_TRIM_B : FILL_B;
		const Vector2i fill_b_size = _get_mesh_grid_size(fill_b_type);
		for (int i = 0; i < 2; ++i) {
			ClipmapSegment seg;
			seg.mesh_type = fill_b_type;
			seg.lod = level;
			seg.grid_size = fill_b_size;
			_segments.push_back(seg);
		}

		_lod_segment_ranges[level] = std::make_pair(seg_start, static_cast<int>(_segments.size()));
	}
}

// Precomputes all instance offset data into lookup arrays that match created instances.
// All meshes are created with 0,0 as their origin and grow along +xz. Offsets account for this.
void Terrain3DMesher::_generate_offset_data() {
	LOG(INFO, "Computing all clipmap instance positioning offsets");
	_tile_pos_lod_0.clear();
	_trim_a_pos.clear();
	_trim_b_pos.clear();
	_edge_pos.clear();
	_fill_a_pos.clear();
	_fill_b_pos.clear();
	_tile_pos.clear();

	// LOD0 Tiles: Full 4x4 Grid of mesh size tiles
	_tile_pos_lod_0.push_back(Vector3(0, 0, _mesh_size));
	_tile_pos_lod_0.push_back(Vector3(_mesh_size, 0, _mesh_size));
	_tile_pos_lod_0.push_back(Vector3(_mesh_size, 0, 0));
	_tile_pos_lod_0.push_back(Vector3(_mesh_size, 0, -_mesh_size));
	_tile_pos_lod_0.push_back(Vector3(_mesh_size, 0, -_mesh_size * 2));
	_tile_pos_lod_0.push_back(Vector3(0, 0, -_mesh_size * 2));
	_tile_pos_lod_0.push_back(Vector3(-_mesh_size, 0, -_mesh_size * 2));
	_tile_pos_lod_0.push_back(Vector3(-_mesh_size * 2, 0, -_mesh_size * 2));
	_tile_pos_lod_0.push_back(Vector3(-_mesh_size * 2, 0, -_mesh_size));
	_tile_pos_lod_0.push_back(Vector3(-_mesh_size * 2, 0, 0));
	_tile_pos_lod_0.push_back(Vector3(-_mesh_size * 2, 0, _mesh_size));
	_tile_pos_lod_0.push_back(Vector3(-_mesh_size, 0, _mesh_size));
	// Inner tiles
	_tile_pos_lod_0.push_back(V3_ZERO);
	_tile_pos_lod_0.push_back(Vector3(-_mesh_size, 0, 0));
	_tile_pos_lod_0.push_back(Vector3(0, 0, -_mesh_size));
	_tile_pos_lod_0.push_back(Vector3(-_mesh_size, 0, -_mesh_size));

	// LOD0 Trims: Fixed 2 unit wide ring around LOD0 tiles.
	_trim_a_pos.push_back(Vector3(_mesh_size * 2, 0, -_mesh_size * 2));
	_trim_a_pos.push_back(Vector3(-_mesh_size * 2 - 2, 0, -_mesh_size * 2 - 2));
	_trim_b_pos.push_back(Vector3(-_mesh_size * 2, 0, -_mesh_size * 2 - 2));
	_trim_b_pos.push_back(Vector3(-_mesh_size * 2 - 2, 0, _mesh_size * 2));

	// LOD1+: 4x4 Ring of mesh size tiles, with one 2 unit wide gap on each axis for fill meshes.
	_tile_pos.push_back(Vector3(2, 0, _mesh_size + 2));
	_tile_pos.push_back(Vector3(_mesh_size + 2, 0, _mesh_size + 2));
	_tile_pos.push_back(Vector3(_mesh_size + 2, 0, -2));
	_tile_pos.push_back(Vector3(_mesh_size + 2, 0, -_mesh_size - 2));
	_tile_pos.push_back(Vector3(_mesh_size + 2, 0, -_mesh_size * 2 - 2));
	_tile_pos.push_back(Vector3(-2, 0, -_mesh_size * 2 - 2));
	_tile_pos.push_back(Vector3(-_mesh_size - 2, 0, -_mesh_size * 2 - 2));
	_tile_pos.push_back(Vector3(-_mesh_size * 2 - 2, 0, -_mesh_size * 2 - 2));
	_tile_pos.push_back(Vector3(-_mesh_size * 2 - 2, 0, -_mesh_size + 2));
	_tile_pos.push_back(Vector3(-_mesh_size * 2 - 2, 0, +2));
	_tile_pos.push_back(Vector3(-_mesh_size * 2 - 2, 0, _mesh_size + 2));
	_tile_pos.push_back(Vector3(-_mesh_size + 2, 0, _mesh_size + 2));

	// Edge offsets set edge pair positions to either both before, straddle, or both after
	// Depending on current LOD position within the next LOD, (via test_x or test_z in snap())
	_offset_a = real_t(_mesh_size * 2) + 2.f;
	_offset_b = real_t(_mesh_size * 2) + 4.f;
	_offset_c = real_t(_mesh_size * 2) + 6.f;
	_edge_pos.push_back(Vector3(_offset_a, _offset_a, -_offset_b));
	_edge_pos.push_back(Vector3(_offset_b, -_offset_b, -_offset_c));

	// Fills: Occupies the gaps between tiles for LOD1+ to complete the ring.
	_fill_a_pos.push_back(Vector3(_mesh_size - 2, 0, -_mesh_size * 2 - 2));
	_fill_a_pos.push_back(Vector3(-_mesh_size - 2, 0, _mesh_size + 2));
	_fill_b_pos.push_back(Vector3(_mesh_size + 2, 0, _mesh_size - 2));
	_fill_b_pos.push_back(Vector3(-_mesh_size * 2 - 2, 0, -_mesh_size - 2));
}

void Terrain3DMesher::_rebuild_segment_bounds() {
	const real_t min_y = _vertical_bounds.x;
	const real_t height_y = MAX(_vertical_bounds.y - _vertical_bounds.x, 0.1f);
	for (size_t lod = 0; lod < _lod_segment_ranges.size(); ++lod) {
		const auto &range = _lod_segment_ranges[lod];
		AABB ring_aabb;
		bool has_ring_aabb = false;
		for (int idx = range.first; idx < range.second; ++idx) {
			ClipmapSegment &seg = _segments[idx];
			const Vector3 scale_vec = Vector3(seg.transform.basis.get_column(0).x, 1.0f, seg.transform.basis.get_column(2).z);
			seg.world_aabb = AABB(
					Vector3(seg.transform.origin.x, min_y, seg.transform.origin.z),
					Vector3(real_t(seg.grid_size.x) * scale_vec.x, height_y, real_t(seg.grid_size.y) * scale_vec.z));
			if (!has_ring_aabb) {
				ring_aabb = seg.world_aabb;
				has_ring_aabb = true;
			} else {
				ring_aabb.merge_with(seg.world_aabb);
			}
		}
		_lod_ring_aabbs[lod] = ring_aabb;
	}
}

void Terrain3DMesher::_cull_and_upload_batches() {
	IS_INIT(VOID);
	if (!_terrain->is_inside_world() || _segments.empty()) {
		return;
	}

	const bool is_ocean = _is_ocean_mesher();
	const int total_segments = static_cast<int>(_segments.size());

	if (!_terrain->is_visible_in_tree()) {
		for (int m = 0; m < MESH_TYPE_COUNT; ++m) {
			MultiMeshBatch &batch = _batches[m];
			batch.visible_count = 0;
			if (batch.multimesh.is_valid() && batch.capacity > 0) {
				RS->multimesh_set_visible_instances(batch.multimesh, 0);
			}
			if (batch.instance.is_valid()) {
				RS->instance_set_visible(batch.instance, false);
			}
		}
		_last_batched_draw_calls = 0;
		_last_visible_segments = 0;
		_last_culled_segments = total_segments;
		if (!is_ocean) {
			_terrain->get_telemetry().set_draw_stats(0u, static_cast<uint32_t>(total_segments), 0u, 0u);
		}
		return;
	}

	// Resolve active camera & frustum planes
	Camera3D *cam = _terrain->get_camera();
	if (!cam) {
		cam = Object::cast_to<Camera3D>(_terrain->get_clipmap_target());
	}
	if (!cam && _terrain->is_inside_tree() && _terrain->get_viewport()) {
		cam = _terrain->get_viewport()->get_camera_3d();
	}

	Plane frustum_planes[6];
	int plane_count = 0;
	bool has_camera = false;
	Vector3 cam_pos = V3_ZERO;
	if (cam != nullptr) {
		has_camera = true;
		cam_pos = cam->get_global_position();
		const TypedArray<Plane> frustum = cam->get_frustum();
		plane_count = MIN(static_cast<int>(frustum.size()), 6);
		for (int i = 0; i < plane_count; ++i) {
			frustum_planes[i] = frustum[i];
		}
	}
	const bool has_frustum = (plane_count == 6);

	// Prepare terrain-specific region & ocean occlusion culling context
	Terrain3DData *data = _terrain->get_data();
	std::vector<ActiveRegionBounds> active_regions;
	Terrain3DMaterial::WorldBackground bg_mode = Terrain3DMaterial::FLAT;
	real_t ground_level = 0.0f;
	bool bg_noise_can_exceed_ocean = true;
	bool ocean_culling_active = false;
	const real_t ocean_cull_threshold = _ocean_cull_height - _subwater_cull_margin;
	const real_t region_padding = _vertex_spacing * 2.0f;

	if (!is_ocean) {
		Terrain3DMaterial *mat = _terrain->get_material().ptr();
		if (mat) {
			bg_mode = mat->get_world_background();
			const Variant gl_var = mat->get_shader_param("ground_level");
			if (gl_var.get_type() == Variant::FLOAT || gl_var.get_type() == Variant::INT) {
				ground_level = real_t(gl_var);
			}
			if (bg_mode == Terrain3DMaterial::NOISE) {
				real_t noise_h = 32.0f;
				const Variant nh_var = mat->get_shader_param("world_noise_height");
				if (nh_var.get_type() == Variant::FLOAT || nh_var.get_type() == Variant::INT) {
					noise_h = real_t(nh_var);
				}
				real_t noise_y_ofs = 0.0f;
				const Variant no_var = mat->get_shader_param("world_noise_offset");
				if (no_var.get_type() == Variant::VECTOR3) {
					noise_y_ofs = Vector3(no_var).y;
				}
				const real_t max_noise_y = ground_level + std::abs(noise_h) * 20.0f + noise_y_ofs * 100.0f;
				bg_noise_can_exceed_ocean = (max_noise_y >= ocean_cull_threshold);
			}
		}

		if (data != nullptr) {
			const real_t region_world_size = real_t(_terrain->get_region_size()) * _terrain->get_vertex_spacing();
			const TypedArray<Vector2i> locs = data->get_region_locations();
			active_regions.reserve(locs.size());
			for (int i = 0; i < locs.size(); ++i) {
				const Vector2i loc = locs[i];
				Terrain3DRegion *reg = data->get_region_ptr(loc);
				if (!reg) {
					continue;
				}
				ActiveRegionBounds rb;
				rb.xz_rect = Rect2(
						real_t(loc.x) * region_world_size,
						real_t(loc.y) * region_world_size,
						region_world_size,
						region_world_size);
				rb.height_range = reg->get_height_range();
				rb.range_uninitialized = (rb.height_range.x == 0.0f && rb.height_range.y == 0.0f);
				active_regions.push_back(rb);
			}
		}

		ocean_culling_active = _terrain->is_ocean_enabled() && has_camera &&
				(cam_pos.y > (_ocean_cull_height + _subwater_cull_margin));
	}

	std::array<int, MESH_TYPE_COUNT> batch_counts{};
	std::array<AABB, MESH_TYPE_COUNT> batch_aabbs;
	std::vector<bool> lod_active(_lod_segment_ranges.size(), false);
	int culled_count = 0;
	const real_t terrain_cull_margin = _terrain->get_cull_margin();

	for (size_t lod = 0; lod < _lod_segment_ranges.size(); ++lod) {
		const auto &range = _lod_segment_ranges[lod];
		const int ring_seg_count = range.second - range.first;
		if (ring_seg_count <= 0) {
			continue;
		}

		// Level 1: Hierarchical LOD ring AABB vs frustum planes
		if (has_frustum && !_aabb_in_frustum(_lod_ring_aabbs[lod], frustum_planes, plane_count)) {
			culled_count += ring_seg_count;
			continue;
		}

		// Level 2: Per-segment region / frustum / sub-water occlusion culling
		for (int idx = range.first; idx < range.second; ++idx) {
			const ClipmapSegment &seg = _segments[idx];
			AABB seg_aabb = seg.world_aabb;

			if (!is_ocean) {
				const real_t seg_min_x = seg_aabb.position.x;
				const real_t seg_max_x = seg_aabb.position.x + seg_aabb.size.x;
				const real_t seg_min_z = seg_aabb.position.z;
				const real_t seg_max_z = seg_aabb.position.z + seg_aabb.size.z;

				bool overlaps_region = false;
				bool all_overlaps_have_range = true;
				bool any_region_could_be_submerged = false;
				real_t overlap_min_y = FLT_MAX;
				real_t overlap_max_y = -FLT_MAX;

				for (const ActiveRegionBounds &rb : active_regions) {
					if (_rect_overlaps_xz(rb.xz_rect,
								seg_min_x - region_padding, seg_max_x + region_padding,
								seg_min_z - region_padding, seg_max_z + region_padding)) {
						overlaps_region = true;
						if (rb.range_uninitialized) {
							all_overlaps_have_range = false;
							any_region_could_be_submerged = true;
						} else {
							overlap_min_y = MIN(overlap_min_y, rb.height_range.x);
							overlap_max_y = MAX(overlap_max_y, rb.height_range.y);
							if (rb.height_range.x < ocean_cull_threshold) {
								any_region_could_be_submerged = true;
							}
						}
					}
				}

				// Cull tiles completely outside active regions when WorldBackground == NONE
				if (!overlaps_region && bg_mode == Terrain3DMaterial::NONE) {
					++culled_count;
					continue;
				}

				// Tighten per-tile vertical AABB when bounded by initialized regions
				if (overlaps_region && all_overlaps_have_range && bg_mode == Terrain3DMaterial::NONE) {
					const real_t tight_min_y = overlap_min_y - terrain_cull_margin - SKIRT_DEPTH;
					const real_t tight_max_y = overlap_max_y + terrain_cull_margin;
					seg_aabb.position.y = tight_min_y;
					seg_aabb.size.y = MAX(tight_max_y - tight_min_y, 0.1f);
				}

				// Per-tile frustum test
				if (has_frustum && !_aabb_in_frustum(seg_aabb, frustum_planes, plane_count)) {
					++culled_count;
					continue;
				}

				// Sub-water / ocean occlusion culling
				if (ocean_culling_active) {
					if (!overlaps_region) {
						if (bg_mode == Terrain3DMaterial::FLAT && ground_level < ocean_cull_threshold) {
							++culled_count;
							continue;
						}
						if (bg_mode == Terrain3DMaterial::NOISE && !bg_noise_can_exceed_ocean) {
							++culled_count;
							continue;
						}
					} else if (any_region_could_be_submerged && data != nullptr) {
						bool all_inside_regions = true;
						if (bg_mode != Terrain3DMaterial::NONE) {
							// Check if corners extend beyond any active region
							const Vector2 corners[4] = {
								Vector2(seg_min_x, seg_min_z),
								Vector2(seg_max_x, seg_min_z),
								Vector2(seg_min_x, seg_max_z),
								Vector2(seg_max_x, seg_max_z),
							};
							for (int c = 0; c < 4; ++c) {
								bool covered = false;
								for (const ActiveRegionBounds &rb : active_regions) {
									if (rb.xz_rect.has_point(corners[c])) {
										covered = true;
										break;
									}
								}
								if (!covered) {
									all_inside_regions = false;
									break;
								}
							}
						}

						const bool bg_blocks_subwater_cull = !all_inside_regions &&
								((bg_mode == Terrain3DMaterial::NOISE && bg_noise_can_exceed_ocean) ||
										(bg_mode == Terrain3DMaterial::FLAT && ground_level >= ocean_cull_threshold));

						if (!bg_blocks_subwater_cull) {
							if (all_overlaps_have_range && overlap_max_y < ocean_cull_threshold) {
								++culled_count;
								continue;
							}
							const real_t seg_span = MAX(seg_max_x - seg_min_x, seg_max_z - seg_min_z);
							if (seg_span <= 256.0f * _vertex_spacing) {
								real_t sample_max_y = -FLT_MAX;
								bool any_valid_sample = false;
								for (int sz = 0; sz < SUBWATER_SAMPLE_RES; ++sz) {
									const real_t tz = real_t(sz) / real_t(SUBWATER_SAMPLE_RES - 1);
									const real_t pz = Math::lerp(seg_min_z, seg_max_z, tz);
									for (int sx = 0; sx < SUBWATER_SAMPLE_RES; ++sx) {
										const real_t tx = real_t(sx) / real_t(SUBWATER_SAMPLE_RES - 1);
										const real_t px = Math::lerp(seg_min_x, seg_max_x, tx);
										const real_t h = data->get_height(Vector3(px, 0.f, pz));
										if (std::isfinite(h)) {
											sample_max_y = MAX(sample_max_y, h);
											any_valid_sample = true;
										}
									}
								}
								if (!all_inside_regions && bg_mode == Terrain3DMaterial::FLAT) {
									sample_max_y = MAX(sample_max_y, ground_level);
									any_valid_sample = true;
								}
								if (any_valid_sample && sample_max_y < ocean_cull_threshold) {
									++culled_count;
									continue;
								}
							}
						}
					}
				}
			} else {
				// Ocean mesher: frustum culling only
				if (has_frustum && !_aabb_in_frustum(seg_aabb, frustum_planes, plane_count)) {
					++culled_count;
					continue;
				}
			}

			// Segment passed all culling tests; append to MultiMesh batch
			const int m = static_cast<int>(seg.mesh_type);
			MultiMeshBatch &batch = _batches[m];
			const int slot = batch_counts[m];
			if (batch.multimesh.is_valid() && slot < batch.capacity) {
				RS->multimesh_instance_set_transform(batch.multimesh, slot, seg.transform);
				RS->multimesh_instance_set_custom_data(batch.multimesh, slot, seg.custom_data);
				if (slot == 0) {
					batch_aabbs[m] = seg_aabb;
				} else {
					batch_aabbs[m].merge_with(seg_aabb);
				}
				batch_counts[m] = slot + 1;
				lod_active[seg.lod] = true;
			}
		}
	}

	int batched_draw_calls = 0;
	int visible_segments = 0;
	for (int m = 0; m < MESH_TYPE_COUNT; ++m) {
		MultiMeshBatch &batch = _batches[m];
		const int count = batch_counts[m];
		batch.visible_count = count;
		if (batch.multimesh.is_valid() && batch.capacity > 0) {
			RS->multimesh_set_visible_instances(batch.multimesh, count);
			if (count > 0) {
				RS->multimesh_set_custom_aabb(batch.multimesh, batch_aabbs[m]);
			}
		}
		if (batch.instance.is_valid()) {
			RS->instance_set_visible(batch.instance, count > 0);
		}
		if (count > 0) {
			++batched_draw_calls;
			visible_segments += count;
		}
	}

	int active_lod_count = 0;
	for (const bool active : lod_active) {
		if (active) {
			++active_lod_count;
		}
	}

	_last_batched_draw_calls = batched_draw_calls;
	_last_visible_segments = visible_segments;
	_last_culled_segments = culled_count;

	if (!is_ocean) {
		_terrain->get_telemetry().set_draw_stats(
				static_cast<uint32_t>(batched_draw_calls),
				static_cast<uint32_t>(culled_count),
				static_cast<uint32_t>(active_lod_count),
				static_cast<uint32_t>(visible_segments));
	}
}

// Frees all clipmap MultiMesh and instance RIDs. Mesh RIDs must be freed separately.
void Terrain3DMesher::_clear_clipmap() {
	LOG(INFO, "Freeing all clipmap MultiMesh batches");
	for (MultiMeshBatch &batch : _batches) {
		if (batch.instance.is_valid()) {
			RS->free_rid(batch.instance);
			batch.instance = RID();
		}
		if (batch.multimesh.is_valid()) {
			RS->free_rid(batch.multimesh);
			batch.multimesh = RID();
		}
		batch.capacity = 0;
		batch.visible_count = 0;
		batch.local_mesh_aabb = AABB();
	}
	_segments.clear();
	_lod_ring_aabbs.clear();
	_lod_segment_ranges.clear();
	_last_batched_draw_calls = 0;
	_last_visible_segments = 0;
	_last_culled_segments = 0;
}

// Frees all Mesh RIDs used for clipmap instances.
void Terrain3DMesher::_clear_mesh_types() {
	LOG(INFO, "Freeing all clipmap meshes");
	for (const RID &rid : _mesh_rids) {
		RS->free_rid(rid);
	}
	_mesh_rids.clear();
}

///////////////////////////
// Public Functions
///////////////////////////

void Terrain3DMesher::initialize(Terrain3D *p_terrain, const int p_mesh_size, const int p_lods, const int p_tessellation_level,
		const real_t p_vertex_spacing, const RID &p_material, const uint32_t p_render_layers) {
	if (p_terrain) {
		_terrain = p_terrain;
	} else {
		return;
	}
	if (!_terrain->is_inside_world()) {
		LOG(DEBUG, "Terrain3D's world3D is null");
		return;
	}

	LOG(INFO, "Initializing GeoMesh");
	_scenario = _terrain->get_world_3d()->get_scenario();
	_material = p_material;
	_lods = p_lods;
	_tessellation_level = p_tessellation_level;
	_mesh_size = p_mesh_size;
	_vertex_spacing = p_vertex_spacing;
	_render_layers = p_render_layers;
	_generate_clipmap();
	update();
	update_aabbs();
	reset_target_position();
	snap();
}

void Terrain3DMesher::destroy() {
	LOG(INFO, "Destroying clipmap");
	_clear_clipmap();
	_clear_mesh_types();
	_tile_pos_lod_0.clear();
	_trim_a_pos.clear();
	_trim_b_pos.clear();
	_edge_pos.clear();
	_fill_a_pos.clear();
	_fill_b_pos.clear();
}

void Terrain3DMesher::snap() {
	IS_INIT(VOID);
	// Always update target position and LOD morph uniform in shader
	const Vector3 target_pos = _terrain->get_clipmap_target_position();
	if (_material.is_valid()) {
		RS->material_set_param(_material, "_target_pos", target_pos);
		if (!_is_ocean_mesher()) {
			RS->material_set_param(_material, Terrain3DShaderContract::UNIFORM_LOD_MORPH_RANGE, _lod_morph_range);
		}
	}

	const Vector2 target_pos_2d = v3v2(target_pos);
	const real_t tessellation_density = 1.f / pow(2.f, _tessellation_level);
	const real_t vertex_spacing = _vertex_spacing * tessellation_density * _lod_distance_scale;

	// Recompute segment transforms only when target has moved >= scaled vertex spacing
	if (MAX(std::abs(_last_target_position.x - target_pos_2d.x), std::abs(_last_target_position.y - target_pos_2d.y)) >= vertex_spacing) {
		_last_target_position = target_pos_2d;
		const Vector3 snapped_pos = (target_pos / vertex_spacing).floor() * vertex_spacing;
		Vector3 pos = V3_ZERO;

		for (size_t lod = 0; lod < _lod_segment_ranges.size(); ++lod) {
			const real_t snap_step = pow(2.f, real_t(lod) + 1.f) * vertex_spacing;
			const Vector3 lod_scale = Vector3(pow(2.f, real_t(lod)) * vertex_spacing, 1.f, pow(2.f, real_t(lod)) * vertex_spacing);

			pos.x = round(snapped_pos.x / snap_step) * snap_step;
			pos.z = round(snapped_pos.z / snap_step) * snap_step;

			LOG(EXTREME, "Snapping clipmap LOD", lod, " to position: ", pos);

			const real_t next_snap_step = pow(2.f, real_t(lod) + 2.f) * vertex_spacing;
			const real_t next_x = round(snapped_pos.x / next_snap_step) * next_snap_step;
			const real_t next_z = round(snapped_pos.z / next_snap_step) * next_snap_step;
			const int test_x = CLAMP(int(round((pos.x - next_x) / snap_step)) + 1, 0, 2);
			const int test_z = CLAMP(int(round((pos.z - next_z) / snap_step)) + 1, 0, 2);

			const auto &range = _lod_segment_ranges[lod];
			const int tile_count = (lod == 0) ? 16 : 12;
			int cursor = range.first;

			// 1. Tiles
			for (int instance = 0; instance < tile_count; ++instance, ++cursor) {
				ClipmapSegment &seg = _segments[cursor];
				Transform3D t;
				t.origin = (lod == 0) ? _tile_pos_lod_0[instance] : _tile_pos[instance];
				t = t.scaled(lod_scale);
				t.origin += pos;
				seg.transform = t;
				seg.custom_data = Color(real_t(lod), _lod_morph_range, _lod_distance_scale, real_t(seg.mesh_type));
			}

			// 2. Edge A
			for (int instance = 0; instance < 2; ++instance, ++cursor) {
				ClipmapSegment &seg = _segments[cursor];
				Transform3D t;
				const Vector3 edge_pos_instance = _edge_pos[instance];
				t.origin.z -= _offset_a + (test_z * 2.f);
				t.origin.x = edge_pos_instance[test_x];
				t = t.scaled(lod_scale);
				t.origin += pos;
				seg.transform = t;
				seg.custom_data = Color(real_t(lod), _lod_morph_range, _lod_distance_scale, real_t(seg.mesh_type));
			}

			// 3. Edge B
			for (int instance = 0; instance < 2; ++instance, ++cursor) {
				ClipmapSegment &seg = _segments[cursor];
				Transform3D t;
				const Vector3 edge_pos_instance = _edge_pos[instance];
				t.origin.z = edge_pos_instance[test_z];
				t.origin.x -= _offset_a;
				t = t.scaled(lod_scale);
				t.origin += pos;
				seg.transform = t;
				seg.custom_data = Color(real_t(lod), _lod_morph_range, _lod_distance_scale, real_t(seg.mesh_type));
			}

			// 4. Fill A / Trim A
			for (int instance = 0; instance < 2; ++instance, ++cursor) {
				ClipmapSegment &seg = _segments[cursor];
				Transform3D t;
				t.origin = (lod > 0) ? _fill_a_pos[instance] : _trim_a_pos[instance];
				t = t.scaled(lod_scale);
				t.origin += pos;
				seg.transform = t;
				seg.custom_data = Color(real_t(lod), _lod_morph_range, _lod_distance_scale, real_t(seg.mesh_type));
			}

			// 5. Fill B / Trim B
			for (int instance = 0; instance < 2; ++instance, ++cursor) {
				ClipmapSegment &seg = _segments[cursor];
				Transform3D t;
				t.origin = (lod > 0) ? _fill_b_pos[instance] : _trim_b_pos[instance];
				t = t.scaled(lod_scale);
				t.origin += pos;
				seg.transform = t;
				seg.custom_data = Color(real_t(lod), _lod_morph_range, _lod_distance_scale, real_t(seg.mesh_type));
			}
		}

		_rebuild_segment_bounds();
	}

	// Always update culling and MultiMesh batches so camera rotation or ocean changes take effect immediately
	_cull_and_upload_batches();
}

// Updates properties on all batched MultiMesh instances and refreshes culling/visibility.
void Terrain3DMesher::update() {
	IS_INIT(VOID);
	if (!_terrain->is_inside_world()) {
		LOG(DEBUG, "Terrain3D's world3D is null");
		return;
	}
	const bool is_ocean = _is_ocean_mesher();
	const GeometryInstance3D::GIMode gi_mode = is_ocean ? _terrain->get_ocean_gi_mode() : _terrain->get_gi_mode();
	bool baked_light;
	bool dynamic_gi;
	switch (gi_mode) {
		case GeometryInstance3D::GI_MODE_DISABLED: {
			baked_light = false;
			dynamic_gi = false;
		} break;
		case GeometryInstance3D::GI_MODE_DYNAMIC: {
			baked_light = false;
			dynamic_gi = true;
		} break;
		case GeometryInstance3D::GI_MODE_STATIC:
		default: {
			baked_light = true;
			dynamic_gi = false;
		} break;
	}

	const RenderingServer::ShadowCastingSetting cast_shadows = is_ocean ? _terrain->get_ocean_cast_shadows() : _terrain->get_cast_shadows();

	LOG(INFO, "Updating MultiMesh batches for ", _lod_segment_ranges.size(), " LODs");
	for (const MultiMeshBatch &batch : _batches) {
		if (!batch.instance.is_valid()) {
			continue;
		}
		RS->instance_set_scenario(batch.instance, _scenario);
		RS->instance_set_layer_mask(batch.instance, _render_layers);
		RS->instance_geometry_set_cast_shadows_setting(batch.instance, cast_shadows);
		RS->instance_geometry_set_flag(batch.instance, RenderingServer::INSTANCE_FLAG_USE_BAKED_LIGHT, baked_light);
		RS->instance_geometry_set_flag(batch.instance, RenderingServer::INSTANCE_FLAG_USE_DYNAMIC_GI, dynamic_gi);
	}

	_cull_and_upload_batches();
}

// Iterates over all meshes and updates their AABBs
// Defaults to using the terrain parameters
void Terrain3DMesher::update_aabbs(const real_t p_cull_margin, const Vector2 &p_height_range) {
	IS_DATA_INIT(VOID);
	LOG(INFO, "Updating ", _mesh_rids.size(), " meshes AABBs");
	real_t cull_margin;
	Vector2 height_range;
	if (p_cull_margin < 0.f) {
		cull_margin = _terrain->get_cull_margin();
	} else {
		cull_margin = p_cull_margin;
	}
	if (p_height_range.x == FLT_MAX) {
		height_range = _terrain->get_data()->get_height_range();
		if (!_is_ocean_mesher() && _terrain->get_material().is_valid()) {
			Terrain3DMaterial *mat = _terrain->get_material().ptr();
			if (mat->get_world_background() != Terrain3DMaterial::NONE) {
				real_t gl = 0.0f;
				const Variant gl_var = mat->get_shader_param("ground_level");
				if (gl_var.get_type() == Variant::FLOAT || gl_var.get_type() == Variant::INT) {
					gl = real_t(gl_var);
				}
				height_range.x = MIN(height_range.x, gl);
				height_range.y = MAX(height_range.y, gl);
				if (mat->get_world_background() == Terrain3DMaterial::NOISE) {
					real_t noise_h = 32.0f;
					const Variant nh_var = mat->get_shader_param("world_noise_height");
					if (nh_var.get_type() == Variant::FLOAT || nh_var.get_type() == Variant::INT) {
						noise_h = std::abs(real_t(nh_var));
					}
					real_t noise_y_ofs = 0.0f;
					const Variant no_var = mat->get_shader_param("world_noise_offset");
					if (no_var.get_type() == Variant::VECTOR3) {
						noise_y_ofs = Vector3(no_var).y;
					}
					height_range.x = MIN(height_range.x, gl - noise_h * 20.0f + noise_y_ofs * 100.0f);
					height_range.y = MAX(height_range.y, gl + noise_h * 20.0f + noise_y_ofs * 100.0f);
				}
			}
		}
	} else {
		height_range = p_height_range;
	}

	const real_t min_y = height_range.x - cull_margin - SKIRT_DEPTH;
	const real_t span_y = (height_range.y + std::abs(height_range.x)) + cull_margin * 2.f + SKIRT_DEPTH;
	_vertical_bounds = Vector2(min_y, min_y + MAX(span_y, 0.1f));

	for (int i = 0; i < _mesh_rids.size(); ++i) {
		const RID rid = _mesh_rids[i];
		AABB aabb = RS->mesh_get_custom_aabb(rid);
		aabb.position.y = min_y;
		aabb.size.y = MAX(span_y, 0.1f);
		RS->mesh_set_custom_aabb(rid, aabb);
		if (i < MESH_TYPE_COUNT) {
			_batches[i].local_mesh_aabb = aabb;
		}
	}

	_rebuild_segment_bounds();
	_cull_and_upload_batches();
}

void Terrain3DMesher::set_material(const RID &p_material) {
	_material = p_material;
	for (const RID &rid : _mesh_rids) {
		if (rid.is_valid()) {
			RS->mesh_surface_set_material(rid, 0, _material.is_valid() ? _material : RID());
		}
	}
}

void Terrain3DMesher::set_lod_distance_scale(const real_t p_scale) {
	const real_t clamped = CLAMP(p_scale, 0.01f, 100.0f);
	if (!Math::is_equal_approx(_lod_distance_scale, clamped)) {
		_lod_distance_scale = clamped;
		reset_target_position();
		snap();
	}
}

void Terrain3DMesher::set_lod_morph_range(const real_t p_range) {
	const real_t clamped = CLAMP(p_range, 0.0f, 1.0f);
	if (!Math::is_equal_approx(_lod_morph_range, clamped)) {
		_lod_morph_range = clamped;
		if (_terrain && _terrain->is_inside_world()) {
			_generate_clipmap();
			update();
			update_aabbs();
			reset_target_position();
			snap();
		}
	}
}
