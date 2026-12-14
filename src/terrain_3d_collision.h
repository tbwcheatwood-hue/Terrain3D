// Copyright © 2023-2026 Cory Petkovsek, Roope Palmroos, and Contributors.

#ifndef TERRAIN3D_COLLISION_CLASS_H
#define TERRAIN3D_COLLISION_CLASS_H

#include <godot_cpp/classes/collision_shape3d.hpp>
#include <godot_cpp/classes/physics_material.hpp>
#include <godot_cpp/classes/static_body3d.hpp>
#include <array>
#include <cstdint>
#include <mutex>
#include <unordered_map>
#include <vector>

#include "constants.h"
#include "terrain_3d_interfaces.h"
#include "terrain_3d_util.h"
#include "terrain_3d_worker_pool.h"

class Terrain3D;

class Terrain3DCollision : public Object {
	GDCLASS(Terrain3DCollision, Object);
	CLASS_NAME();

public: // Constants
	enum CollisionMode {
		DISABLED,
		DYNAMIC_GAME,
		DYNAMIC_EDITOR,
		FULL_GAME,
		FULL_EDITOR,
	};

private:
	struct WorldBgSnapshot {
		bool active = false;
		real_t ground_level = 0.f;
		real_t region_blend = 0.f;
		int region_size = 256;
		std::array<int32_t, 1024> region_map{};
	};

	struct RegionImageView {
		bool valid = false;
		PackedByteArray height_bytes;
		PackedByteArray control_bytes;
		const float *height_ptr = nullptr;
		const uint32_t *control_ptr = nullptr;
		int region_size = 0;
	};

	struct TileSnapshot {
		uint64_t epoch = 0;
		uint64_t seq = 0;
		int shape_id = -1;
		Vector2i shape_pos = V2I_ZERO;
		int shape_size = 0;
		int hshape_size = 0;
		real_t spacing = 1.f;
		std::vector<float> raw_heights;
		std::vector<uint32_t> raw_controls;
		WorldBgSnapshot world_bg;
	};

	struct CompletedTile {
		uint64_t epoch = 0;
		uint64_t seq = 0;
		int shape_id = -1;
		Vector2i shape_pos = V2I_ZERO;
		int shape_size = 0;
		int hshape_size = 0;
		real_t spacing = 1.f;
		real_t min_height = FLT_MAX;
		real_t max_height = -FLT_MAX;
		std::vector<real_t> heights;
	};

	struct ShapeSlot {
		Vector2i shape_pos = V2I_MAX;
		uint64_t pending_seq = 0;
		Terrain3DAsyncJobPtr pending_job;
		bool active = false;
		bool has_valid_data = false;
		bool disabled = true;
	};

	Terrain3D *_terrain = nullptr;

	// Public settings
	CollisionMode _mode = DYNAMIC_GAME;
	uint16_t _shape_size = 16;
	uint16_t _radius = 64;
	uint32_t _layer = 1;
	uint32_t _mask = 1;
	real_t _priority = 1.f;
	Ref<PhysicsMaterial> _physics_material;
	bool _async_enabled = true;

	// Work data
	RID _static_body_rid; // Physics Server Static Body
	StaticBody3D *_static_body = nullptr; // Editor mode StaticBody3D
	LocalVector<CollisionShape3D *> _shapes; // All CollisionShape3Ds
	std::vector<ShapeSlot> _shape_slots;

	bool _initialized = false;
	bool _dirty_observer_registered = false;
	Vector2i _last_snapped_pos = V2I_MAX;
	uint64_t _build_epoch = 0;
	uint64_t _next_seq = 1;

	// Double-buffered completed tile staging + worker pool (pool declared last to join first on destruction)
	std::mutex _ready_mutex;
	std::vector<CompletedTile> _ready_front;
	std::vector<CompletedTile> _ready_back;
	Terrain3DWorkerPool _worker_pool;

	Vector2i _snap_to_grid(const Vector2i &p_pos) const;
	Vector2i _snap_to_grid(const Vector3 &p_pos) const;
	Dictionary _get_shape_data(const Vector2i &p_position, const int p_size);

	WorldBgSnapshot _capture_world_bg() const;
	bool _capture_tile_snapshot(const Vector2i &p_position, const int p_size, const WorldBgSnapshot &p_world_bg,
			std::unordered_map<Vector2i, RegionImageView, Vector2iHash> &p_region_cache, TileSnapshot &r_snapshot) const;
	static CompletedTile _compute_completed_tile(const TileSnapshot &p_snapshot);
	void _enqueue_tile(const int p_shape_id, const Vector2i &p_position, const int p_size, const real_t p_spacing,
			const WorldBgSnapshot &p_world_bg, std::unordered_map<Vector2i, RegionImageView, Vector2iHash> &p_region_cache,
			const bool p_preserve_valid_flag = false);
	void _apply_completed_tile(const CompletedTile &p_tile);
	void _cancel_shape_slot(const int p_shape_id);
	void _update_telemetry_pending() const;

	void _shape_set_disabled(const int p_shape_id, const bool p_disabled);
	void _shape_set_transform(const int p_shape_id, const Transform3D &p_xform);
	Vector3 _shape_get_position(const int p_shape_id) const;
	void _shape_set_data(const int p_shape_id, const Dictionary &p_dict);

	void _reload_physics_material();

public:
	Terrain3DCollision() {}
	~Terrain3DCollision();
	void initialize(Terrain3D *p_terrain);

	void build();
	void reset_target_position() { _last_snapped_pos = V2I_MAX; }
	void update(const Vector2i &p_region_loc = V2I_MAX, const bool p_rebuild = false);
	void destroy();

	void set_async_enabled(const bool p_enabled);
	bool is_async_enabled() const { return _async_enabled; }
	void poll_async_updates();
	void flush_async_updates();
	void invalidate_dirty_region(const Terrain3DDirtyRegionEvent &p_event);
	uint32_t get_pending_job_count() const { return _worker_pool.pending_count(); }
	uint32_t get_worker_thread_count() const { return static_cast<uint32_t>(_worker_pool.thread_count()); }

	void set_mode(const CollisionMode p_mode);
	CollisionMode get_mode() const { return _mode; }
	bool is_enabled() const { return _mode > DISABLED; }
	bool is_editor_mode() const { return _mode == DYNAMIC_EDITOR || _mode == FULL_EDITOR; }
	bool is_dynamic_mode() const { return _mode == DYNAMIC_GAME || _mode == DYNAMIC_EDITOR; }

	void set_shape_size(const uint16_t p_size);
	uint16_t get_shape_size() const { return _shape_size; }
	void set_radius(const uint16_t p_radius);
	uint16_t get_radius() const { return _radius; }
	void set_layer(const uint32_t p_layers);
	uint32_t get_layer() const { return _layer; }
	void set_mask(const uint32_t p_mask);
	uint32_t get_mask() const { return _mask; }
	void set_priority(const real_t p_priority);
	real_t get_priority() const { return _priority; }
	void set_physics_material(const Ref<PhysicsMaterial> &p_mat);
	Ref<PhysicsMaterial> get_physics_material() { return _physics_material; }
	RID get_rid() const;

protected:
	static void _bind_methods();
};

using CollisionMode = Terrain3DCollision::CollisionMode;
VARIANT_ENUM_CAST(Terrain3DCollision::CollisionMode);

inline Vector2i Terrain3DCollision::_snap_to_grid(const Vector2i &p_pos) const {
	return Vector2i(int_round_mult(p_pos.x, int32_t(_shape_size)),
			int_round_mult(p_pos.y, int32_t(_shape_size)));
}

inline Vector2i Terrain3DCollision::_snap_to_grid(const Vector3 &p_pos) const {
	return Vector2i(Math::floor(p_pos.x / real_t(_shape_size) + 0.5f),
				   Math::floor(p_pos.z / real_t(_shape_size) + 0.5f)) *
			_shape_size;
}

#endif // TERRAIN3D_COLLISION_CLASS_H
