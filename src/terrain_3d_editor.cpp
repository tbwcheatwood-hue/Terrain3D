// Copyright © 2023-2026 Cory Petkovsek, Roope Palmroos, and Contributors.

#include "terrain_3d_editor.h"

#include <algorithm>
#include <cmath>
#include <cstring>

#include <godot_cpp/classes/engine.hpp>
#include <godot_cpp/classes/time.hpp>
#include <godot_cpp/variant/callable.hpp>
#include "constants.h"
#include "godot_compat.h"
#include "logger.h"
#include "map_sampler.h"
#include "terrain_3d.h"
#include "terrain_3d_collision.h"
#include "terrain_3d_data.h"
#include "terrain_3d_util.h"

///////////////////////////
// Private Functions
///////////////////////////

// Sends the whole region aabb to edited_area
void Terrain3DEditor::_send_region_aabb(const Vector2i &p_region_loc, const Vector2 &p_height_range) {
	Terrain3D::RegionSize region_size = _terrain->get_region_size();
	AABB edited_area;
	edited_area.position = Vector3(p_region_loc.x * region_size, p_height_range.x, p_region_loc.y * region_size);
	edited_area.size = Vector3(region_size, p_height_range.y - p_height_range.x, region_size);
	edited_area.position *= _terrain->get_vertex_spacing();
	edited_area.size *= _terrain->get_vertex_spacing();
	_terrain->get_data()->add_edited_area(edited_area);
}

// Process location to add new region, mark as deleted, or just retrieve
Ref<Terrain3DRegion> Terrain3DEditor::_operate_region(const Vector2i &p_region_loc) {
	bool changed = false;
	Vector2 height_range;
	Terrain3DData *data = _terrain->get_data();

	// Check if in bounds, limiting errors
	bool can_print = false;
	uint64_t ticks = Time::get_singleton()->get_ticks_msec();
	if (ticks - _last_region_bounds_error > 1000) {
		_last_region_bounds_error = ticks;
		can_print = true;
	}
	if (data->get_region_map_index(p_region_loc) < 0) {
		if (can_print) {
			LOG(INFO, "Location ", p_region_loc, " out of bounds. Max: ",
					-Terrain3DData::REGION_MAP_SIZE / 2, " to ", Terrain3DData::REGION_MAP_SIZE / 2 - 1);
		}
		return Ref<Terrain3DRegion>();
	}

	// Get Region & dump data if debug
	Ref<Terrain3DRegion> region = data->get_region(p_region_loc);
	if (can_print) {
		LOG(DEBUG, "Tool: ", _tool, " Op: ", _operation, " processing region ", p_region_loc, ": ", ptr_to_str(*region));
	}

	// Create new region if location is null or deleted
	if (region.is_null() || (region.is_valid() && region->is_deleted())) {
		// And tool is Add Region, or Height + auto_regions
		if ((_tool == REGION && _operation == ADD) || ((_tool == SCULPT || _tool == HEIGHT) && _brush_data["auto_regions"])) {
			LOG(DEBUG, "Adding blank region at: ", p_region_loc, ", ptr: ", ptr_to_str(*region));
			region = data->add_region_blank(p_region_loc);
			if (region.is_null()) {
				LOG(ERROR, "A new region cannot be created");
				return region;
			}
			_edited_regions.push_back(region); // Ensure new region is added to the redo set
			changed = true;
		}
	}

	// If removing region
	else if (region.is_valid() && _tool == REGION && _operation == SUBTRACT) {
		LOG(DEBUG, "Removing region at: ", p_region_loc, ", ptr: ", ptr_to_str(*region));
		_original_regions.push_back(region);
		height_range = region->get_height_range();
		_terrain->get_data()->remove_region(region);
		changed = true;
	}

	if (changed) {
		_added_removed_locations.push_back(p_region_loc);
		region->set_modified(true);
		_send_region_aabb(p_region_loc, height_range);
	}
	return region;
}

void Terrain3DEditor::_operate_map(const Vector3 &p_global_position, const real_t p_camera_direction) {
	LOG(EXTREME, "Operating at ", p_global_position, " tool type ", _tool, " op ", _operation);

	MapType map_type = _get_map_type();
	if (map_type == TYPE_MAX) {
		LOG(ERROR, "Invalid tool selected");
		return;
	}

	int region_size = _terrain->get_region_size();
	Vector2i region_vsize = V2I(region_size);

	// If no region and can't add one, skip whole function. Checked again later
	Terrain3DData *data = _terrain->get_data();
	if (!data->has_regionp(p_global_position) && (!_brush_data["auto_regions"] || (_tool != SCULPT && _tool != HEIGHT))) {
		return;
	}

	bool modifier_alt = _brush_data["modifier_alt"];
	bool modifier_ctrl = _brush_data["modifier_ctrl"];
	//bool modifier_shift = _brush_data["modifier_shift"];

	Image *brush_image = cast_to<Image>(_brush_data["brush_image"]);
	if (!brush_image) {
		LOG(ERROR, "Invalid brush image. Returning");
		return;
	}
	Vector2i img_size = _brush_data["brush_image_size"];
	real_t brush_size = CLAMP(real_t(_brush_data.get("size", 10.f)), 2.f, 4096.f); // Meters

	// Typicall we multiply mouse pressure & strength setting, but
	// * Mouse movement w/ button down has a pressure of 1
	// * Mouse clicks always have pressure of 0
	// * Pen movement pressure varies, sometimes lifting or clicking has a pressure of 0
	// If we're operating with a pressure of 0.001-.999 it's a pen
	// So if there's a 0 pressure operation >100ms after a pen operation, we assume it's
	// a mouse click. This occasionally catches a pen click, but avoids most pen lifts.
	real_t mouse_pressure = CLAMP(real_t(_brush_data.get("mouse_pressure", 0.f)), 0.f, 1.f);
	if (mouse_pressure > CMP_EPSILON && mouse_pressure < 1.f) {
		_last_pen_tick = Time::get_singleton()->get_ticks_msec();
	}
	uint64_t ticks = Time::get_singleton()->get_ticks_msec();
	if (mouse_pressure < CMP_EPSILON && ticks - _last_pen_tick >= 100) {
		mouse_pressure = 1.f;
	}
	real_t strength = mouse_pressure * (real_t)_brush_data["strength"];

	real_t height = _brush_data["height"];
	Color color = _brush_data["color"];
	real_t roughness = _brush_data["roughness"];

	bool enable_texture = _brush_data["enable_texture"];
	bool texture_filter = _brush_data["texture_filter"];
	int margin = _brush_data["margin"];
	Array mesh_asset_ids = _brush_data["mesh_asset_ids"];
	Array texture_asset_ids = _brush_data["texture_asset_ids"];

	Vector2 slope_range = _brush_data["slope"];
	bool enable_angle = _brush_data["enable_angle"];
	bool dynamic_angle = _brush_data["dynamic_angle"];
	real_t angle = _brush_data["angle"];

	bool enable_scale = _brush_data["enable_scale"];
	real_t scale = _brush_data["scale"];

	real_t gamma = _brush_data["gamma"];
	PackedVector3Array gradient_points = _brush_data["gradient_points"];

	real_t randf = UtilityFunctions::randf();
	real_t rot = randf * Math::PI * real_t(_brush_data["brush_spin_speed"]);
	if (_brush_data["align_to_view"]) {
		rot += p_camera_direction;
	}
	// Rotate the decal to align with the brush
	if (_terrain->get_plugin()) {
		Node *node = cast_to<Node>(_terrain->get_plugin()->get("ui"));
		if (node->has_method("set_decal_rotation")) {
			node->call("set_decal_rotation", rot);
		}
	}
	AABB edited_area;
	edited_area.position = p_global_position - Vector3(brush_size, 0.f, brush_size) * .5f;
	edited_area.size = Vector3(brush_size, 0.f, brush_size);

	if (_tool == INSTANCER) {
		if (modifier_ctrl) {
			_terrain->get_instancer()->remove_instances(p_global_position, _brush_data);
		} else {
			_terrain->get_instancer()->add_instances(p_global_position, _brush_data);
		}
		return;
	}

	// MAP Operations
	real_t vertex_spacing = _terrain->get_vertex_spacing();

	// save region count before brush pixel loop. Any regions added will have caused an Array
	// rebuild at the end of the last _operate() call, but until painting is finished we only
	// need to track if _added_removed_locations has changed between now and the end of the loop
	int regions_added_removed = _added_removed_locations.size();

	// Erode reads neighboring heights, so read them all before the brush loop changes any. Otherwise
	// pixels would read neighbors already eroded earlier in the loop, and erosion would depend on
	// loop order. Stored heights are read, as the world background isn't sculpted.
	Rect2i erode_rect;
	PackedRealArray erode_heights;
	if (map_type == TYPE_HEIGHT && _operation == ERODE) {
		const Vector3 brush_begin = p_global_position - Vector3(brush_size, 0.f, brush_size) * .5f + Vector3(.5f, 0.f, .5f);
		const Vector2i begin = data->world_to_vgrid(brush_begin) - V2I(ERODE_RADIUS);
		const Vector2i end = data->world_to_vgrid(brush_begin + Vector3(brush_size, 0.f, brush_size)) + V2I(ERODE_RADIUS + 1);
		erode_rect = Rect2i(begin, end - begin);
		erode_heights.resize(erode_rect.get_area());
		real_t *heights = erode_heights.ptrw();
		MapSampler sampler(data);
		for (int z = begin.y; z < end.y; z++) {
			for (int x = begin.x; x < end.x; x++) {
				*heights++ = sampler.get_height(Vector2i(x, z));
			}
		}
	}

	for (real_t x = 0.f; x < brush_size; x += vertex_spacing) {
		for (real_t y = 0.f; y < brush_size; y += vertex_spacing) {
			Vector2 brush_offset = Vector2(x, y) - (V2(brush_size) * .5f);
			Vector3 brush_global_position =
					Vector3(p_global_position.x + brush_offset.x + .5f, p_global_position.y,
							p_global_position.z + brush_offset.y + .5f);

			// Get region for current brush pixel global position
			Vector2i region_loc = data->get_region_location(brush_global_position);
			Ref<Terrain3DRegion> region = _operate_region(region_loc);
			// If no region and can't make one, skip
			if (region.is_null()) {
				continue;
			}

			// Get map for this region and tool
			Image *map = region->get_map_ptr(map_type);
			if (!map) {
				continue;
			}

			// Identify position on map image
			Vector2i map_pixel_position = data->world_to_pixelv(brush_global_position);
			if (!_is_in_bounds(map_pixel_position, region_vsize)) {
				continue;
			}

			Vector2 brush_uv = Vector2(x, y) / brush_size;
			Vector2i brush_pixel_position = Vector2i(_get_rotated_uv(brush_uv, rot) * img_size);
			if (!_is_in_bounds(brush_pixel_position, img_size)) {
				continue;
			}

			Vector3 edited_position = brush_global_position;
			edited_position.y = data->get_height(edited_position);
			edited_area = edited_area.expand(edited_position);

			// Start brushing on the map
			real_t brush_alpha = brush_image->get_pixelv(brush_pixel_position).r;
			brush_alpha = real_t(Math::pow(double(brush_alpha), double(gamma)));
			brush_alpha = std::isnan(brush_alpha) ? 0.f : brush_alpha;
			Color src = map->get_pixelv(map_pixel_position);
			Color dest = src;

			if (map_type == TYPE_HEIGHT) {
				real_t srcf = src.r;
				// In case data in existing map has nan or inf saved, check, and reset to real number if required.
				srcf = std::isnan(srcf) ? 0.f : srcf;
				real_t destf = srcf;

				switch (_operation) {
					case ADD: {
						if (_tool == HEIGHT) {
							// Height
							destf = Math::lerp(srcf, height, CLAMP(brush_alpha * strength, 0.f, 1.f));
						} else if (modifier_alt && !std::isnan(p_global_position.y)) {
							// Lift troughs
							real_t brush_center_y = p_global_position.y + brush_alpha * strength;
							destf = CLAMP(brush_center_y, srcf, srcf + brush_alpha * strength);
						} else {
							// Raise
							destf = srcf + (brush_alpha * strength);
						}
						break;
					}
					case SUBTRACT: {
						if (_tool == HEIGHT) {
							// Height, but GDScript has already picked height at cursor
							destf = Math::lerp(srcf, height, CLAMP(brush_alpha * strength, 0.f, 1.f));
						} else if (modifier_alt && !std::isnan(p_global_position.y)) {
							// Flatten peaks
							real_t brush_center_y = p_global_position.y - brush_alpha * strength;
							destf = CLAMP(brush_center_y, srcf - brush_alpha * strength, srcf);
						} else {
							// Lower
							destf = srcf - (brush_alpha * strength);
						}
						break;
					}
					case AVERAGE: {
						real_t avg_default = _terrain->get_material()->get_world_background() == 0u ? srcf : 0.f;
						real_t avg = _average(AVG_HEIGHT, brush_global_position, srcf, avg_default);
						destf = Math::lerp(srcf, avg, CLAMP(brush_alpha * strength * 2.f, .02f, 1.f));
						break;
					}
					case GRADIENT: {
						if (gradient_points.size() == 2) {
							Vector3 point_1 = gradient_points[0];
							Vector3 point_2 = gradient_points[1];
							Vector2 point_1_xz = Vector2(point_1.x, point_1.z);
							Vector2 point_2_xz = Vector2(point_2.x, point_2.z);
							Vector2 dir = point_2_xz - point_1_xz;
							if (dir.length_squared() < 0.01f) {
								return;
							}
							Vector2 brush_xz = Vector2(brush_global_position.x, brush_global_position.z);

							if (_operation_movement.length_squared() > 0.f) {
								// Ramp up/down only in the direction of movement, to avoid giving winding
								// paths one edge higher than the other.
								Vector2 movement_xz = Vector2(_operation_movement.x, _operation_movement.z).normalized();
								Vector2 offset = movement_xz * Vector2(brush_offset).dot(movement_xz);
								brush_xz = Vector2(p_global_position.x + offset.x, p_global_position.z + offset.y);
							}

							real_t weight = dir.normalized().dot(brush_xz - point_1_xz) / dir.length();
							weight = CLAMP(weight, (real_t)0.0f, (real_t)1.0f);
							real_t height = Math::lerp(point_1.y, point_2.y, weight);
							destf = Math::lerp(srcf, height, CLAMP(brush_alpha * strength, 0.f, 1.f));
						}
						break;
					}
					case ERODE: {
						if (!Math::is_zero_approx(brush_alpha * strength)) {
							destf = _erode(erode_heights, erode_rect, data->world_to_vgrid(brush_global_position), srcf, brush_alpha * strength);
						}
						break;
					}
					default:
						break;
				}
				dest = Color(destf, 0.f, 0.f, 1.f);
				region->update_height(destf);
				data->update_master_height(destf);
				edited_position.y = destf;
				edited_area = edited_area.expand(edited_position);

			} else if (map_type == TYPE_CONTROL) {
				// Get current bit field from pixel
				uint32_t base_id = get_base(src.r);
				uint32_t overlay_id = get_overlay(src.r);
				real_t blend = real_t(get_blend(src.r)) / 255.f;
				uint32_t uvrotation = get_uv_rotation(src.r);
				uint32_t uvscale = get_uv_scale(src.r);
				bool hole = is_hole(src.r);
				bool navigation = is_nav(src.r);
				bool autoshader = is_auto(src.r);
				// Lookup to shift values saved to control map so that 0 (default) is the first entry
				// Shader scale array is aligned to match this.
				const uint32_t scale_align[8] = { 5, 6, 7, 0, 1, 2, 3, 4 };

				switch (_tool) {
					case TEXTURE: {
						if (!data->is_in_slope(brush_global_position, slope_range)) {
							continue;
						}
						if (texture_asset_ids.is_empty()) {
							continue;
						}
						const uint32_t texture_asset_id = uint32_t(int(texture_asset_ids[0]));
						switch (_operation) {
							// Base Paint
							case REPLACE: {
								if (brush_alpha > 0.5f) {
									if (enable_texture) {
										// Set base & overlay texture
										base_id = texture_asset_id;
										overlay_id = texture_asset_id;
										// Erase blend value
										blend = 0.f;
										autoshader = false;
									}
									// Set angle & scale
									if (base_id == texture_asset_id && enable_angle && !autoshader) {
										if (dynamic_angle) {
											// Angle from mouse movement.
											angle = Vector2(-_operation_movement.x, _operation_movement.z).angle();
											// Avoid negative, align texture "up" with mouse direction.
											angle = real_t(Math::fmod(Math::rad_to_deg(angle) + 450.f, real_t(360.f)));
										}
										// Convert from degrees to 0 - 15 value range
										uvrotation = uint32_t(CLAMP(Math::round(angle / 22.5f), 0.f, 15.f));
									}
									if (base_id == texture_asset_id && enable_scale && !autoshader) {
										// Offset negative and convert from percentage to 0 - 7 bit value range
										// Maintain 0 = 0, remap negatives to end.
										uvscale = scale_align[uint8_t(CLAMP(Math::round((scale + 60.f) / 20.f), 0.f, 7.f))];
									}
								}
								break;
							}

							// Add asset id, and increase weighting
							case ADD: {
								real_t spray_strength = CLAMP(strength * 0.05f, 0.004f, .25f);
								real_t brush_value = CLAMP(brush_alpha * spray_strength, 0.f, 1.f);
								if (enable_texture && brush_alpha * strength * 11.f > 0.1f) {
									// Pick lowest weighted id, and lower to zero before setting new asset id.
									if (texture_asset_id != base_id && texture_asset_id != overlay_id) {
										if (modifier_alt) {
											if (blend < 0.5f) {
												overlay_id = texture_asset_id;
											} else {
												base_id = texture_asset_id;
											}
										} else {
											if (blend >= 0.5f) {
												blend = CLAMP(blend + brush_value, 0.f, 1.f);
											} else {
												blend = CLAMP(blend - brush_value, 0.f, 1.f);
											}
											if (blend <= 1.0f / 254.f) {
												overlay_id = texture_asset_id;
											} else if (blend >= (1.f - 1.0f / 254.f)) {
												base_id = texture_asset_id;
											}
										}
									}

									if (base_id == texture_asset_id) {
										blend = CLAMP(blend - brush_value, 0.f, 1.f);
										if (brush_alpha > 0.5f && blend < 0.5f) {
											autoshader = false;
										}
									}
									if (overlay_id == texture_asset_id) {
										blend = CLAMP(blend + brush_value, 0.f, 1.f);
										if (brush_alpha > 0.5f && blend >= 0.5f) {
											autoshader = false;
										}
									}
								}

								if ((base_id == texture_asset_id && blend < 0.5f) || (overlay_id == texture_asset_id && blend >= 0.5f)) {
									// Set angle & scale
									if (enable_angle && !autoshader && brush_alpha > 0.5f) {
										if (dynamic_angle) {
											// Angle from mouse movement.
											angle = Vector2(-_operation_movement.x, _operation_movement.z).angle();
											// Avoid negative, align texture "up" with mouse direction.
											angle = real_t(Math::fmod(Math::rad_to_deg(angle) + 450.f, real_t(360.f)));
										}
										// Convert from degrees to 0 - 15 value range
										uvrotation = uint32_t(CLAMP(Math::round(angle / 22.5f), 0.f, 15.f));
									}
									if (enable_scale && !autoshader && brush_alpha > 0.5f) {
										// Offset negative and convert from percentage to 0 - 7 bit value range
										// Maintain 0 = 0, remap negatives to end.
										uvscale = scale_align[uint8_t(CLAMP(Math::round((scale + 60.f) / 20.f), 0.f, 7.f))];
									}
								}
								break;
							}

							// Lower weight of current asset id
							case SUBTRACT: {
								real_t spray_strength = CLAMP(strength * 0.05f, 0.004f, .25f);
								real_t brush_value = CLAMP(brush_alpha * spray_strength, 0.f, 1.f);
								if (base_id == texture_asset_id) {
									blend = CLAMP(blend + brush_value, 0.f, 1.f);
								}
								if (overlay_id == texture_asset_id) {
									blend = CLAMP(blend - brush_value, 0.f, 1.f);
								}
								break;
							}

							case AVERAGE: {
								real_t avg = _average(AVG_BLEND, brush_global_position, src.r, 0.f, modifier_alt) / 255.f;
								blend = Math::lerp(blend, avg, CLAMP(brush_alpha * strength * 2.f, .02f, 1.f));
								break;
							}

							default: {
								break;
							}
						}
						break;
					}
					case AUTOSHADER: {
						if (brush_alpha > 0.5f) {
							autoshader = (_operation == ADD);
							uvscale = 0.f;
							uvrotation = 0.f;
						}
						break;
					}
					case HOLES: {
						if (brush_alpha > 0.5f) {
							hole = (_operation == ADD);
						}
						break;
					}
					case NAVIGATION: {
						if (brush_alpha > 0.5f) {
							navigation = (_operation == ADD);
						}
						break;
					}
					default: {
						break;
					}
				}

				// Convert back to bitfield
				uint32_t blend_int = uint32_t(CLAMP(Math::round(blend * 255.f), 0.f, 255.f));
				uint32_t bits = enc_base(base_id) | enc_overlay(overlay_id) |
						enc_blend(blend_int) | enc_uv_rotation(uvrotation) |
						enc_uv_scale(uvscale) | enc_hole(hole) |
						enc_nav(navigation) | enc_auto(autoshader);

				// Write back to pixel in FORMAT_RF. Must be a 32-bit float
				dest = Color(as_float(bits), 0.f, 0.f, 1.f);

			} else if (map_type == TYPE_COLOR) {
				// Filter by visible texture
				if (texture_filter) {
					Image *cmap = region->get_map_ptr(TYPE_CONTROL);
					if (!cmap) {
						continue;
					}
					if (texture_asset_ids.is_empty()) {
						continue;
					}
					const int texture_asset_id = texture_asset_ids[0];
					float src_ctrl = cmap->get_pixelv(map_pixel_position).r; // Must be float
					int tex_id = (get_blend(src_ctrl) > 110 - margin) ? get_overlay(src_ctrl) : get_base(src_ctrl);
					if (tex_id != texture_asset_id) {
						continue;
					}
				}
				if (!data->is_in_slope(brush_global_position, slope_range)) {
					continue;
				}
				switch (_tool) {
					case COLOR:
						switch (_operation) {
							case ADD: {
								dest = src.lerp(color, CLAMP(brush_alpha * strength, 0.f, 1.f));
								dest.a = src.a;
								break;
							}
							case SUBTRACT: {
								dest = src.lerp(COLOR_WHITE, CLAMP(brush_alpha * strength, 0.f, 1.f));
								dest.a = src.a;
								break;
							}
							case AVERAGE: {
								Color avg_col = _average(brush_global_position, src);
								dest = src.lerp(avg_col, CLAMP(brush_alpha * strength * 2.f, .02f, 1.f));
								dest.a = src.a;
								break;
							}
							default:
								break;
						}
						break;
					case ROUGHNESS:
						/* Roughness received from UI is -100 to 100. Changed to 0,1 before storing.
						 * To convert 0,1 back to -100,100 use: 200 * (color.a - 0.5)
						 * However Godot stores values as 8-bit ints. Roundtrip is = int(a*255)/255.0
						 * Roughness 0 is saved as 0.5, but retreived is 0.498, or -0.4 roughness
						 * We round the final amount in tool_settings.gd:_on_picked().
						 */
						switch (_operation) {
							case ADD: {
								real_t target = .5f + .5f * roughness;
								dest.a = Math::lerp(real_t(src.a), target, CLAMP(brush_alpha * strength, 0.f, 1.f));
								dest.a = float(int(dest.a * 255.f)) / 255.f; // Quantize explicitly so picked values match painted values
								break;
							}
							case SUBTRACT: {
								dest.a = Math::lerp(real_t(src.a), real_t(.5f), CLAMP(brush_alpha * strength, 0.f, 1.f));
								dest.a = float(int(dest.a * 255.f)) / 255.f;
								break;
							}
							case AVERAGE: {
								real_t avg = _average(AVG_ROUGHNESS, brush_global_position, src.a, 0.5f);
								dest.a = Math::lerp(real_t(dest.a), avg, CLAMP(brush_alpha * strength * 2.f, .0f, 1.f));
								dest.a = float(int(dest.a * 255.f)) / 255.f;
								break;
							}
							default:
								break;
						}
						break;
					default:
						break;
				}
			}
			backup_region(region);
			map->set_pixelv(map_pixel_position, dest);
		}
	}
	// Regenerate color mipmaps for edited regions
	if (map_type == TYPE_COLOR) {
		for (Ref<Terrain3DRegion> region : _edited_regions) {
			if (region.is_valid()) {
				Ref<Image> map = region->get_color_map();
				if (map.is_valid()) {
					map->generate_mipmaps();
				}
			}
		}
	}
	// If no added or removed regions, update only changed texture array layers from the edited regions in the rendering server
	if (_added_removed_locations.size() == regions_added_removed) {
		data->update_maps(map_type, false, false);
	} else {
		// If region qty was changed, must fully rebuild the maps
		data->update_maps(map_type, true, map_type == TYPE_COLOR);
	}
	data->add_edited_area(edited_area);

	if (_tool == HOLES || _tool == HEIGHT || _tool == SCULPT) {
		_terrain->get_instancer()->update_transforms(edited_area);
	}
	// Update Dynamic / Editor collision
	if (_terrain->get_collision_mode() == Terrain3DCollision::DYNAMIC_EDITOR) {
		_terrain->get_collision()->update(V2I_MAX, true);
	}
	if (_tool == HEIGHT || _tool == SCULPT || _tool == TEXTURE || _tool == AUTOSHADER) {
		_terrain->snap();
	}
}

void Terrain3DEditor::_store_undo() {
	IS_INIT_COND_MESG(!_terrain->get_plugin(), "_terrain isn't initialized, returning", VOID);
	if (_tool < 0 || _tool >= TOOL_MAX) {
		return;
	}
	LOG(DEBUG, "Finalize undo & redo snapshots");
	Dictionary redo_data;
	// Store current locations; Original backed up in start_operation()
	redo_data["region_locations"] = _terrain->get_data()->get_region_locations().duplicate();
	// Store original and current backups of edited regions
	_undo_data["edited_regions"] = _original_regions;
	redo_data["edited_regions"] = _edited_regions;

	if (Terrain3D::debug_level >= DEBUG) {
		LOG(DEBUG, "Storing Original Regions:");
		for (const Ref<Terrain3DRegion> region : _original_regions) {
			if (region.is_valid()) {
				region->dump();
			}
		}
		LOG(DEBUG, "Storing Edited Regions:");
		for (const Ref<Terrain3DRegion> region : _edited_regions) {
			if (region.is_valid()) {
				region->dump();
			}
		}
	}

	// Store regions that were removed or added
	if (_added_removed_locations.size() > 0) {
		if (_tool == REGION && _operation == SUBTRACT) {
			_undo_data["removed_regions"] = _added_removed_locations;
			redo_data["added_regions"] = _added_removed_locations;
			LOG(DEBUG, "Removed regions: ", _added_removed_locations);
		} else {
			_undo_data["added_regions"] = _added_removed_locations;
			redo_data["removed_regions"] = _added_removed_locations;
			LOG(DEBUG, "Added regions: ", _added_removed_locations);
		}
	}

	if (_terrain->get_data()->get_edited_area().has_volume()) {
		_undo_data["edited_area"] = _terrain->get_data()->get_edited_area();
		redo_data["edited_area"] = _terrain->get_data()->get_edited_area();
		LOG(DEBUG, "Adding edited area to snapshots: ", _undo_data["edited_area"]);
	}

	// Request the plugin store the undo/redo data.
	if (_terrain->get_plugin()->has_method("create_undo_action")) {
		LOG(INFO, "Storing undo snapshot");
		String action_name = String("Terrain3D ") + OPNAME[_operation] + String(" ") + TOOLNAME[_tool];
		LOG(DEBUG, "Creating undo action: '", action_name, "'");
		_terrain->get_plugin()->call("create_undo_action", action_name);

		LOG(DEBUG, "Storing undo snapshot: ");
		Util::print_dict("_undo_data snapshot", _undo_data, DEBUG);
		_terrain->get_plugin()->call("add_undo_method", Callable(this, "apply_undo").bind(_undo_data.duplicate()));

		LOG(DEBUG, "Storing redo snapshot: ");
		Util::print_dict("redo_data snapshot", redo_data, DEBUG);
		_terrain->get_plugin()->call("add_do_method", Callable(this, "apply_undo").bind(redo_data));

		LOG(DEBUG, "Committing undo action");
		_terrain->get_plugin()->call("commit_action", false);
	}
}

void Terrain3DEditor::_apply_undo(const Dictionary &p_data) {
	IS_INIT_COND_MESG(!_terrain->get_plugin(), "_terrain isn't initialized, returning", VOID);
	LOG(INFO, "Applying Undo/Redo data");

	Terrain3DData *data = _terrain->get_data();

	if (p_data.has("edited_regions")) {
		Util::print_arr("Edited regions", p_data["edited_regions"]);
		TypedArray<Terrain3DRegion> undo_regions = p_data["edited_regions"];
		LOG(DEBUG, "Backup has ", undo_regions.size(), " edited regions");
		for (Ref<Terrain3DRegion> region : undo_regions) {
			if (region.is_null()) {
				LOG(ERROR, "Null region saved in undo data. Please report this error.");
				continue;
			}
			region->sanitize_maps(); // Live data may not have some maps so must be sanitized
			data->_set_region(region->get_location(), region);
			region->set_modified(true); // Tell update_maps() this region has layers that can be individually updated
			region->set_edited(true); // Flag so update_maps() will include it
			region->set_deleted(false); // Ensure region not marked for deletion
			if (Terrain3D::debug_level >= DEBUG) {
				LOG(DEBUG, "Restoring region:");
				region->dump();
			}
		}
	}

	if (p_data.has("edited_area")) {
		LOG(DEBUG, "Edited area: ", p_data["edited_area"]);
		data->add_edited_area(p_data["edited_area"]);
	}

	if (p_data.has("added_regions")) {
		LOG(DEBUG, "Added regions: ", p_data["added_regions"]);
		TypedArray<Vector2i> region_locs = p_data["added_regions"];
		for (const Vector2i region_loc : region_locs) {
			Ref<Terrain3DRegion> region = data->get_region(region_loc);
			if (region.is_valid()) {
				LOG(DEBUG, "Marking region: ", region_loc, " +deleted, +modified, ", ptr_to_str(*region));
				region->set_deleted(true);
				region->set_modified(true);
			}
		}
	}
	if (p_data.has("removed_regions")) {
		LOG(DEBUG, "Removed regions: ", p_data["removed_regions"]);
		TypedArray<Vector2i> region_locs = p_data["removed_regions"];
		for (const Vector2i region_loc : region_locs) {
			Ref<Terrain3DRegion> region = data->get_region(region_loc);
			if (region.is_valid()) {
				LOG(DEBUG, "Marking region: ", region_loc, " -deleted, +modified, ", ptr_to_str(*region));
				region->set_deleted(false);
				region->set_modified(true);
				_send_region_aabb(region_loc, region->get_height_range());
			}
		}
	}

	// After all regions are in place, reset the region map, which also calls update_maps
	if (p_data.has("region_locations")) {
		// Load w/ duplicate or it gets a bit wonky undoing removed regions w/ saves
		TypedArray<Vector2i> locations = p_data["region_locations"];
		_terrain->get_data()->set_region_locations(locations.duplicate());
		LOG(DEBUG, "Locations(", locations.size(), "): ", locations);
	}
	// If this undo set modifies the region qty, we must rebuild the arrays. Otherwise we can update individual layers
	if (p_data.has("added_regions") || p_data.has("removed_regions")) {
		data->update_maps(TYPE_MAX, true, false);
	} else {
		data->update_maps(TYPE_MAX, false, false);
	}
	// After TextureArray updates clear edited regions flag.
	if (p_data.has("edited_regions")) {
		TypedArray<Terrain3DRegion> undo_regions = p_data["edited_regions"];
		for (Ref<Terrain3DRegion> region : undo_regions) {
			if (region.is_valid()) {
				region->set_edited(false);
			}
		}
	}
	_terrain->get_instancer()->update_mmis(-1, V2I_MAX, true);
}

// Returns average of height, blend (as real_t(0-255)), or roughness. Overloaded version handles average color
float Terrain3DEditor::_average(const AverageMode p_mode, const Vector3 &p_global_position, const float p_base,
		const float p_nan_val, bool p_alt) const {
	IS_DATA_INIT(NAN);
	Terrain3DData *data = _terrain->get_data();
	real_t vertex_spacing = _terrain->get_vertex_spacing();
	Vector3 left_position = p_global_position - Vector3(vertex_spacing, 0.f, 0.f);
	Vector3 right_position = p_global_position + Vector3(vertex_spacing, 0.f, 0.f);
	Vector3 down_position = p_global_position - Vector3(0.f, 0.f, vertex_spacing);
	Vector3 up_position = p_global_position + Vector3(0.f, 0.f, vertex_spacing);

	MapType map_type = TYPE_HEIGHT;
	int index = 0;
	switch (p_mode) {
		case AVG_HEIGHT:
			map_type = TYPE_HEIGHT;
			index = 0; // Red
			break;
		case AVG_BLEND:
			map_type = TYPE_CONTROL;
			index = 0; // Red
			break;
		case AVG_ROUGHNESS:
			map_type = TYPE_COLOR;
			index = 3; // Alpha
			break;
		default:
			break;
	}

	// Check for a region rather than NaN, as valid control values can have the bit pattern of NaN
	auto get_value = [&](const Vector3 &p_position) -> float {
		return data->has_regionp(p_position) ? data->get_pixel(map_type, p_position)[index] : p_nan_val;
	};
	const float left = get_value(left_position);
	const float right = get_value(right_position);
	const float up = get_value(up_position);
	const float down = get_value(down_position);

	if (p_mode == AVG_BLEND) {
		if (p_alt) {
			return (get_blend(p_base) + get_blend(left) + get_blend(right) + get_blend(up) + get_blend(down)) * 0.2f;
		} else {
			return Math::lerp(float(get_blend(p_base)), 128.f, .1f);
		}
	} else {
		return (p_base + left + right + up + down) * 0.2f;
	}
}

Color Terrain3DEditor::_average(const Vector3 &p_global_position, const Color &p_base) const {
	IS_DATA_INIT(COLOR_NAN);
	Terrain3DData *data = _terrain->get_data();
	real_t vertex_spacing = _terrain->get_vertex_spacing();
	Vector3 left_position = p_global_position - Vector3(vertex_spacing, 0.f, 0.f);
	Vector3 right_position = p_global_position + Vector3(vertex_spacing, 0.f, 0.f);
	Vector3 down_position = p_global_position - Vector3(0.f, 0.f, vertex_spacing);
	Vector3 up_position = p_global_position + Vector3(0.f, 0.f, vertex_spacing);

	MapSampler sampler(data);
	auto get_linear = [&](const Vector3 &p_position) -> Color {
		const Color color = sampler.get_color(data->world_to_vgrid(p_position));
		return std::isnan(color.r) ? COLOR_WHITE : color.srgb_to_linear();
	};
	const Color left = get_linear(left_position);
	const Color right = get_linear(right_position);
	const Color up = get_linear(up_position);
	const Color down = get_linear(down_position);
	Color base = p_base.srgb_to_linear();
	return Color(
			(base.r + left.r + right.r + up.r + down.r) * 0.2f,
			(base.g + left.g + right.g + up.g + down.g) * 0.2f,
			(base.b + left.b + right.b + up.b + down.b) * 0.2f,
			1.f)
			.linear_to_srgb();
}

// Morphological (min-filter) erosion, adapted from Zylann's HTerrain erode.gdshader
// (github.com/Zylann/godot_heightmap_plugin, tools/brush/shaders/erode.gdshader)
// Lowers p_base toward the lowest neighbor within ERODE_RADIUS, plus a penalty for distance beyond
// the radius, blended by p_weight. Reads neighbors of p_vgrid from p_heights, the heights of p_rect
// read before the brush loop. Neighbors outside of regions (NAN) are skipped.
real_t Terrain3DEditor::_erode(const PackedRealArray &p_heights, const Rect2i &p_rect, const Vector2i &p_vgrid, const real_t p_base, const real_t p_weight) const {
	const real_t *heights = p_heights.ptr();
	real_t eroded_height = p_base;
	for (int z = -ERODE_RADIUS; z <= ERODE_RADIUS; z++) {
		for (int x = -ERODE_RADIUS; x <= ERODE_RADIUS; x++) {
			if (z == 0 && x == 0) {
				continue;
			}
			const Vector2i pos = p_vgrid + Vector2i(x, z) - p_rect.position;
			if (pos.x < 0 || pos.y < 0 || pos.x >= p_rect.size.x || pos.y >= p_rect.size.y) {
				continue;
			}
			const real_t neighbor_height = heights[pos.y * p_rect.size.x + pos.x];
			if (std::isnan(neighbor_height)) {
				continue;
			}
			const real_t falloff = MAX(Vector2(x, z).length() - real_t(ERODE_RADIUS), 0.f);
			eroded_height = MIN(eroded_height, neighbor_height + falloff);
		}
	}
	return Math::lerp(p_base, eroded_height, CLAMP(p_weight, 0.f, 1.f));
}

///////////////////////////
// Public Functions
///////////////////////////

// Sanitize and set incoming brush data w/ defaults and clamps
// Only sanitizes data needed for the editor, other parameters (eg instancer) untouched here
void Terrain3DEditor::set_brush_data(const Dictionary &p_data) {
	// C++ and GDScript share a Dictionary instance for brush parameters, linked here.
	_brush_data = p_data;

	// Sanitize image and textures
	Array brush_images = _brush_data.get("brush", Array());
	if (brush_images.size() == 2) {
		Ref<Image> img = brush_images[0];
		if (img.is_valid() && !img->is_empty()) {
			_brush_data["brush_image"] = img;
			_brush_data["brush_image_size"] = img->get_size();
		} else {
			LOG(ERROR, "Brush data doesn't contain a valid image");
		}
		Ref<Texture2D> tex = brush_images[1];
		if (tex.is_valid() && tex->get_width() > 0 && tex->get_height() > 0) {
			_brush_data["brush_texture"] = tex;
		} else {
			LOG(ERROR, "Brush data doesn't contain a valid texture");
		}
	} else {
		LOG(ERROR, "Brush data doesn't contain an image and texture");
	}

	// Sanitize settings
	// size is redundantly clamped differently in _operate_map and instancer::add_transforms
	_brush_data["size"] = CLAMP(real_t(_brush_data.get("size", 10.f)), 0.1f, 4096.f); // Diameter in meters
	_brush_data["strength"] = CLAMP(real_t(_brush_data.get("strength", .1f)) * .01f, .01f, 1000.f); // 1-100k% (max of 1000m per click)
	// mouse_pressure injected in editor.gd and sanitized in _operate_map()
	Vector2 slope = _brush_data.get("slope", Vector2(0.f, 90.f));
	slope.x = CLAMP(slope.x, 0.f, 90.f);
	slope.y = CLAMP(slope.y, 0.f, 90.f);
	if (slope.x > slope.y) { // Enforce min/max, matching behavior of DoubleSlider
		SWAP(slope.x, slope.y);
	}
	_brush_data["slope"] = slope; // 0-90 (degrees)
	_brush_data["height"] = CLAMP(real_t(_brush_data.get("height", 0.f)), -65536.f, 65536.f); // Meters
	Color col = _brush_data.get("color", COLOR_ROUGHNESS);
	col.r = CLAMP(col.r, 0.f, 5.f);
	col.g = CLAMP(col.g, 0.f, 5.f);
	col.b = CLAMP(col.b, 0.f, 5.f);
	col.a = CLAMP(col.a, 0.f, 1.f);
	_brush_data["color"] = col;
	_brush_data["roughness"] = CLAMP(real_t(_brush_data.get("roughness", 0.f)), -100.f, 100.f) * .01f; // Percentage

	_brush_data["enable_texture"] = _brush_data.get("enable_texture", true);
	_brush_data["texture_filter"] = _brush_data.get("texture_filter", false);
	_brush_data["margin"] = CLAMP(int(_brush_data.get("margin", 0)), -100, 100);

	_brush_data["enable_angle"] = _brush_data.get("enable_angle", true);
	_brush_data["dynamic_angle"] = _brush_data.get("dynamic_angle", false);
	_brush_data["angle"] = CLAMP(real_t(_brush_data.get("angle", 0.f)), 0.f, 337.5f);

	_brush_data["enable_scale"] = _brush_data.get("enable_scale", true);
	_brush_data["scale"] = CLAMP(real_t(_brush_data.get("scale", 0.f)), -60.f, 80.f);

	_brush_data["auto_regions"] = bool(_brush_data.get("auto_regions", true));
	_brush_data["align_to_view"] = bool(_brush_data.get("align_to_view", true));
	_brush_data["gamma"] = CLAMP(real_t(_brush_data.get("gamma", 1.f)), 0.1f, 2.f);
	_brush_data["brush_spin_speed"] = CLAMP(real_t(_brush_data.get("brush_spin_speed", 0.f)), 0.f, 1.f);
	_brush_data["gradient_points"] = _brush_data.get("gradient_points", PackedVector3Array());

	TypedArray<int> texture_asset_ids = _brush_data.get("texture_asset_ids", TypedArray<int>());
	const Ref<Terrain3DAssets> assets = _terrain ? _terrain->get_assets() : Ref<Terrain3DAssets>();
	const int texture_count = assets.is_valid() ? assets->get_texture_count() : Terrain3DAssets::MAX_TEXTURES;
	TypedArray<int> valid_texture_ids;
	if (texture_count > 0) {
		for (const int id : texture_asset_ids) {
			if (id >= 0 && id < texture_count) {
				valid_texture_ids.push_back(id);
			} else {
				LOG(ERROR, "Brush data contains invalid texture asset id: ", id, ". Max asset id is: ", texture_count - 1);
			}
		}
		if (valid_texture_ids.is_empty()) {
			valid_texture_ids.push_back(0);
		}
	}
	_brush_data["texture_asset_ids"] = valid_texture_ids;

	TypedArray<int> mesh_asset_ids = _brush_data.get("mesh_asset_ids", TypedArray<int>());
	const int mesh_count = assets.is_valid() ? assets->get_mesh_count() : Terrain3DAssets::MAX_MESHES;
	TypedArray<int> valid_mesh_ids;
	if (mesh_count > 0) {
		for (const int id : mesh_asset_ids) {
			if (id >= 0 && id < mesh_count) {
				valid_mesh_ids.push_back(id);
			} else {
				LOG(ERROR, "Brush data contains invalid mesh asset id: ", id, ". Max asset id is: ", mesh_count - 1);
			}
		}
		if (valid_mesh_ids.is_empty()) {
			valid_mesh_ids.push_back(0);
		}
	}
	_brush_data["mesh_asset_ids"] = valid_mesh_ids;

	Util::print_dict("set_brush_data() Sanitized brush data:", _brush_data, EXTREME);
}

void Terrain3DEditor::set_tool(const Tool p_tool) {
	Tool old_tool = _tool;
	SET_IF_DIFF(_tool, CLAMP(p_tool, Tool(0), TOOL_MAX));
	if (_terrain && (_tool == Tool::NAVIGATION || old_tool == Tool::NAVIGATION || _tool == Tool::REGION || old_tool == Tool::REGION)) {
		_terrain->get_material()->update(Terrain3DMaterial::FULL_REBUILD);
	}
}

void Terrain3DEditor::set_operation(const Operation p_operation) {
	SET_IF_DIFF(_operation, CLAMP(p_operation, Operation(0), OP_MAX));
}

// Called on mouse click
void Terrain3DEditor::start_operation(const Vector3 &p_global_position) {
	IS_DATA_INIT_MESG("Terrain isn't initialized", VOID);
	// In case mouse-up was intercepted (by a modal dialog, focus change, or a raycast miss, etc...)
	stop_operation();
	LOG(INFO, "Setting up undo snapshot");
	_undo_data.clear();
	_undo_data["region_locations"] = _terrain->get_data()->get_region_locations().duplicate();
	_is_operating = true;
	// Reset counter at start to ensure first click places an instance
	_terrain->get_instancer()->reset_density_counter();
	_operation_position = p_global_position;
	_operation_movement = V3_ZERO;
}

// Called on mouse movement with left mouse button down
void Terrain3DEditor::operate(const Vector3 &p_global_position, const real_t p_camera_direction) {
	IS_DATA_INIT_MESG("Terrain isn't initialized", VOID);
	if (!_is_operating) {
		LOG(ERROR, "Run start_operation() before operating");
		return;
	}
	_operation_movement = p_global_position - _operation_position;
	_operation_position = p_global_position;

	// Convolve the last 8 movement events, we dont clear on mouse release
	// so as to make repeated mouse strokes in the same direction consistent
	_operation_movement_history.push_back(_operation_movement);
	if (_operation_movement_history.size() > 8) {
		_operation_movement_history.pop_front();
	}
	// size -1, dont add the last appended entry
	for (int i = 0; i < _operation_movement_history.size() - 1; i++) {
		_operation_movement += _operation_movement_history[i];
	}
	_operation_movement *= 0.125f; // 1/8th

	if (_tool == REGION) {
		_operate_region(_terrain->get_data()->get_region_location(p_global_position));
	} else if (_tool >= 0 && _tool < TOOL_MAX) {
		_operate_map(p_global_position, p_camera_direction);
	}
}

void Terrain3DEditor::backup_region(const Ref<Terrain3DRegion> &p_region) {
	// Backup region once at the start of an operation. Once Edited is set, this is skipped
	if (_is_operating && p_region.is_valid() && !p_region->is_edited()) {
		LOG(DEBUG, "Storing original copy of region: ", p_region->get_location());
		Ref<Terrain3DRegion> orig_region = p_region->duplicate(true);
		_original_regions.push_back(orig_region);
		_edited_regions.push_back(p_region);
		p_region->set_edited(true);
		if (Terrain3D::debug_level >= DEBUG) {
			LOG(DEBUG, "Backup original region");
			orig_region->dump();
			LOG(DEBUG, "Backup edited region");
			p_region->dump();
		}
	}
	// Ensure modified is on if saved during an operation
	if (p_region.is_valid()) {
		p_region->set_modified(true);
	}
}

// Called on left mouse button released
void Terrain3DEditor::stop_operation() {
	IS_DATA_INIT_MESG("Terrain isn't initialized", VOID);
	// If undo was created and terrain actually modified, store it
	LOG(DEBUG, "Backed up regions: ", _original_regions.size(), ", Edited regions: ", _edited_regions.size(),
			", Added/Removed regions: ", _added_removed_locations.size());
	if (_is_operating && (!_added_removed_locations.is_empty() || !_edited_regions.is_empty())) {
		for (int i = 0; i < _edited_regions.size(); i++) {
			Ref<Terrain3DRegion> region = _edited_regions[i];
			region->set_edited(false);
			// Make duplicate for redo, necessary or redos won't work
			Ref<Terrain3DRegion> redo_region = region->duplicate(true);
			_edited_regions[i] = redo_region;
			if (Terrain3D::debug_level >= DEBUG) {
				LOG(DEBUG, "Edited region:");
				region->dump();
				LOG(DEBUG, "Redo region:");
				redo_region->dump();
			}
		}
		_store_undo();
	}
	_undo_data.clear();
	_original_regions = TypedArray<Terrain3DRegion>(); //New pointers instead of clear
	_edited_regions = TypedArray<Terrain3DRegion>();
	_added_removed_locations = TypedArray<Vector2i>();
	_terrain->get_data()->clear_edited_area();
	_is_operating = false;
}

Terrain3DEditor::Terrain3DEditor() {
	_gpu_editor = new Terrain3DGpuEditor();
	_edit_layers = new Terrain3DEditLayerStack();
}

Terrain3DEditor::~Terrain3DEditor() {
	delete _edit_layers;
	_edit_layers = nullptr;
	delete _gpu_editor;
	_gpu_editor = nullptr;
}

void Terrain3DEditor::set_terrain(Terrain3D *p_terrain) {
	if (_terrain != p_terrain) {
		_terrain = p_terrain;
		if (_edit_layers) {
			_edit_layers->invalidate_base_snapshots();
		}
	}
}

bool Terrain3DEditor::_dispatch_gpu_height_edit(
		const Terrain3DGpuEditParams &p_base_params,
		const Vector2 &p_world_center_xz,
		const Vector2 &p_world_min_xz,
		const Vector2 &p_world_max_xz,
		const PackedFloat32Array &p_brush_alpha,
		const PackedFloat32Array &p_spline_vec4s,
		int p_iterations,
		int p_layer_id,
		int p_op_blend_mode,
		const PackedVector3Array *p_spline_points) {
	IS_DATA_INIT_MESG("Terrain isn't initialized", false);
	if (!_gpu_editor || !_edit_layers) {
		return false;
	}

	const bool use_layer = (p_layer_id >= 0);
	if (use_layer && !_edit_layers->has_layer(p_layer_id)) {
		LOG(ERROR, "Invalid edit layer id: ", p_layer_id);
		return false;
	}

	Terrain3DData *data = _terrain->get_data();
	const int region_size = _terrain->get_region_size();
	const real_t vs = _terrain->get_vertex_spacing();

	Vector2i min_reg = data->get_region_location(Vector3(p_world_min_xz.x, 0.0f, p_world_min_xz.y));
	Vector2i max_reg = data->get_region_location(Vector3(p_world_max_xz.x, 0.0f, p_world_max_xz.y));
	if (min_reg.x > max_reg.x) {
		std::swap(min_reg.x, max_reg.x);
	}
	if (min_reg.y > max_reg.y) {
		std::swap(min_reg.y, max_reg.y);
	}

	_last_dirty_rects.clear();
	std::vector<Terrain3DEditLayerStack::RegionPatch> layer_patches;
	std::vector<Ref<Terrain3DRegion>> direct_regions;
	std::vector<Terrain3DDirtyRegionEvent> direct_events;
	bool any_dispatched = false;

	for (int ry = min_reg.y; ry <= max_reg.y; ++ry) {
		for (int rx = min_reg.x; rx <= max_reg.x; ++rx) {
			Vector2i region_loc(rx, ry);
			Ref<Terrain3DRegion> region = data->get_region(region_loc);
			if (region.is_null() || region->is_deleted()) {
				continue;
			}
			Ref<Image> hmap = region->get_height_map();
			if (hmap.is_null() || hmap->is_empty()) {
				continue;
			}

			Vector2i region_px_origin = region_loc * region_size;
			int min_px = CLAMP(int(Math::floor(p_world_min_xz.x / vs)) - region_px_origin.x, 0, region_size - 1);
			int min_py = CLAMP(int(Math::floor(p_world_min_xz.y / vs)) - region_px_origin.y, 0, region_size - 1);
			int max_px = CLAMP(int(Math::ceil(p_world_max_xz.x / vs)) - region_px_origin.x, 0, region_size - 1);
			int max_py = CLAMP(int(Math::ceil(p_world_max_xz.y / vs)) - region_px_origin.y, 0, region_size - 1);
			Rect2i dirty_rect(min_px, min_py, max_px - min_px + 1, max_py - min_py + 1);
			if (dirty_rect.size.x <= 0 || dirty_rect.size.y <= 0) {
				continue;
			}

			Terrain3DGpuEditParams params = p_base_params;
			params.region_size = region_size;
			params.dirty_x = dirty_rect.position.x;
			params.dirty_y = dirty_rect.position.y;
			params.dirty_w = dirty_rect.size.x;
			params.dirty_h = dirty_rect.size.y;
			params.vertex_spacing = float(vs);
			params.region_origin_x = float(region_px_origin.x) * float(vs);
			params.region_origin_z = float(region_px_origin.y) * float(vs);
			if (params.op_mode != GPU_OP_SPLINE_DEFORM) {
				params.center_px_x = (p_world_center_xz.x / float(vs)) - float(region_px_origin.x);
				params.center_px_z = (p_world_center_xz.y / float(vs)) - float(region_px_origin.y);
			}

			PackedFloat32Array src_heights;
			if (use_layer) {
				if (!_edit_layers->get_composited_heights(region_loc, region, p_layer_id, src_heights)) {
					continue;
				}
			} else {
				if (!Terrain3DGpuEditor::extract_rf_floats(hmap, src_heights)) {
					continue;
				}
			}

			PackedFloat32Array dst_heights;
			if (!_gpu_editor->execute_edit(_terrain, params, src_heights, dst_heights, nullptr, p_brush_alpha, p_spline_vec4s, p_iterations)) {
				continue;
			}

			any_dispatched = true;
			_last_dirty_rects.push_back(dirty_rect);

			if (use_layer) {
				// dst_heights already encodes any spline/brush falloff; pass nullptr so mask=1.0
				// avoids squaring the falloff weight on BLEND_REPLACE/MIN/MAX.
				Terrain3DEditLayerStack::RegionPatch patch;
				if (_edit_layers->prepare_region_patch(
							p_layer_id, region_loc, region_size, dirty_rect, src_heights, dst_heights, p_op_blend_mode, patch,
							nullptr)) {
					layer_patches.push_back(std::move(patch));
				}
			} else {
				Terrain3DGpuEditor::write_rf_floats(hmap, dst_heights);
				if (_edit_layers) {
					_edit_layers->invalidate_base_snapshot(region_loc);
				}
				region->set_edited(true);
				region->set_modified(true);
				region->calc_height_range();
				direct_regions.push_back(region);

				Vector2 hrange = region->get_height_range();
				Vector2i world_px = region_px_origin + dirty_rect.position;
				AABB dirty_aabb(
						Vector3(world_px.x * vs, hrange.x, world_px.y * vs),
						Vector3(dirty_rect.size.x * vs, std::max(0.01f, hrange.y - hrange.x), dirty_rect.size.y * vs));
				data->add_edited_area(dirty_aabb);

				Terrain3DDirtyRegionEvent evt;
				evt.region_loc = region_loc;
				evt.pixel_rect = dirty_rect;
				evt.world_aabb = dirty_aabb;
				evt.map_mask = MAP_MASK_HEIGHT;
				evt.source = DIRTY_SOURCE_GPU_EDIT;
				direct_events.push_back(evt);
			}
		}
	}

	if (use_layer && !layer_patches.empty()) {
		_edit_layers->commit_multi_region_edit(p_layer_id, std::move(layer_patches));
	}

	if (!direct_regions.empty()) {
		data->update_maps(TYPE_HEIGHT, false, false);
		for (Ref<Terrain3DRegion> &region : direct_regions) {
			region->set_edited(false);
		}
		data->calc_height_range();
		for (const Terrain3DDirtyRegionEvent &evt : direct_events) {
			_terrain->notify_dirty_region(evt);
		}
		if (_terrain->get_collision_mode() == Terrain3DCollision::DYNAMIC_EDITOR) {
			_terrain->get_collision()->update(V2I_MAX, true);
		}
		_terrain->snap();
	}

	return any_dispatched;
}

void Terrain3DEditor::set_gpu_compute_enabled(const bool p_enabled) {
	if (_gpu_editor) {
		_gpu_editor->set_gpu_compute_enabled(p_enabled);
	}
}

bool Terrain3DEditor::is_gpu_compute_active() {
	return _gpu_editor ? _gpu_editor->is_gpu_compute_active() : false;
}

bool Terrain3DEditor::gpu_sculpt(const Vector3 &p_pos, const float p_radius, const float p_strength, const int p_op, const float p_target_height, const int p_layer_id) {
	IS_DATA_INIT_MESG("Terrain isn't initialized", false);
	if (p_radius <= 0.0f) {
		return false;
	}
	const real_t vs = _terrain->get_vertex_spacing();
	Terrain3DGpuEditParams params;
	switch (p_op) {
		case SUBTRACT:
			params.op_mode = GPU_OP_SCULPT_SUBTRACT;
			params.blend_mode = Terrain3DEditLayerStack::BLEND_SUBTRACT;
			break;
		case REPLACE:
			params.op_mode = GPU_OP_SCULPT_FLATTEN;
			params.blend_mode = Terrain3DEditLayerStack::BLEND_REPLACE;
			break;
		case AVERAGE:
			params.op_mode = GPU_OP_SMOOTH_BOX;
			params.blend_mode = Terrain3DEditLayerStack::BLEND_REPLACE;
			break;
		default:
			params.op_mode = GPU_OP_SCULPT_ADD;
			params.blend_mode = Terrain3DEditLayerStack::BLEND_ADD;
			break;
	}
	params.radius_px = p_radius / float(vs);
	params.strength = p_strength;
	params.extra_x = p_target_height;

	Vector2 center(p_pos.x, p_pos.z);
	Vector2 min_xz(p_pos.x - p_radius, p_pos.z - p_radius);
	Vector2 max_xz(p_pos.x + p_radius, p_pos.z + p_radius);
	return _dispatch_gpu_height_edit(params, center, min_xz, max_xz, PackedFloat32Array(), PackedFloat32Array(), 1, p_layer_id, params.blend_mode);
}

bool Terrain3DEditor::gpu_erode(const Vector3 &p_pos, const float p_radius, const float p_strength, const int p_iterations, const float p_talus_angle, const int p_layer_id) {
	IS_DATA_INIT_MESG("Terrain isn't initialized", false);
	if (p_radius <= 0.0f) {
		return false;
	}
	const real_t vs = _terrain->get_vertex_spacing();
	const float clamped_angle = CLAMP(p_talus_angle, 1.0f, 89.0f);
	const float talus_height = float(Math::tan(Math::deg_to_rad(clamped_angle))) * float(vs);

	Terrain3DGpuEditParams params;
	params.op_mode = GPU_OP_ERODE_THERMAL;
	params.blend_mode = Terrain3DEditLayerStack::BLEND_REPLACE;
	params.radius_px = p_radius / float(vs);
	params.strength = CLAMP(p_strength, 0.0f, 1.0f);
	params.extra_z = talus_height;

	Vector2 center(p_pos.x, p_pos.z);
	Vector2 min_xz(p_pos.x - p_radius, p_pos.z - p_radius);
	Vector2 max_xz(p_pos.x + p_radius, p_pos.z + p_radius);
	return _dispatch_gpu_height_edit(params, center, min_xz, max_xz, PackedFloat32Array(), PackedFloat32Array(), std::max(1, p_iterations), p_layer_id, Terrain3DEditLayerStack::BLEND_REPLACE);
}

bool Terrain3DEditor::gpu_splat(const Vector3 &p_pos, const float p_radius, const float p_strength, const int p_texture_id, const int p_op) {
	IS_DATA_INIT_MESG("Terrain isn't initialized", false);
	if (!_gpu_editor || p_radius <= 0.0f) {
		return false;
	}

	Terrain3DData *data = _terrain->get_data();
	const int region_size = _terrain->get_region_size();
	const real_t vs = _terrain->get_vertex_spacing();
	Vector2 min_xz(p_pos.x - p_radius, p_pos.z - p_radius);
	Vector2 max_xz(p_pos.x + p_radius, p_pos.z + p_radius);
	Vector2i min_reg = data->get_region_location(Vector3(min_xz.x, 0.0f, min_xz.y));
	Vector2i max_reg = data->get_region_location(Vector3(max_xz.x, 0.0f, max_xz.y));

	_last_dirty_rects.clear();
	std::vector<Ref<Terrain3DRegion>> edited_regions;
	std::vector<Terrain3DDirtyRegionEvent> dirty_events;

	for (int ry = min_reg.y; ry <= max_reg.y; ++ry) {
		for (int rx = min_reg.x; rx <= max_reg.x; ++rx) {
			Vector2i region_loc(rx, ry);
			Ref<Terrain3DRegion> region = data->get_region(region_loc);
			if (region.is_null() || region->is_deleted()) {
				continue;
			}
			Ref<Image> hmap = region->get_height_map();
			Ref<Image> cmap = region->get_control_map();
			if (hmap.is_null() || hmap->is_empty() || cmap.is_null() || cmap->is_empty()) {
				continue;
			}

			Vector2i region_px_origin = region_loc * region_size;
			int min_px = CLAMP(int(Math::floor(min_xz.x / vs)) - region_px_origin.x, 0, region_size - 1);
			int min_py = CLAMP(int(Math::floor(min_xz.y / vs)) - region_px_origin.y, 0, region_size - 1);
			int max_px = CLAMP(int(Math::ceil(max_xz.x / vs)) - region_px_origin.x, 0, region_size - 1);
			int max_py = CLAMP(int(Math::ceil(max_xz.y / vs)) - region_px_origin.y, 0, region_size - 1);
			Rect2i dirty_rect(min_px, min_py, max_px - min_px + 1, max_py - min_py + 1);
			if (dirty_rect.size.x <= 0 || dirty_rect.size.y <= 0) {
				continue;
			}

			Terrain3DGpuEditParams params;
			params.region_size = region_size;
			params.op_mode = GPU_OP_SPLAT_TEXTURE;
			params.blend_mode = (p_op == REPLACE) ? Terrain3DEditLayerStack::BLEND_REPLACE : ((p_op == SUBTRACT) ? Terrain3DEditLayerStack::BLEND_SUBTRACT : Terrain3DEditLayerStack::BLEND_ADD);
			params.dirty_x = dirty_rect.position.x;
			params.dirty_y = dirty_rect.position.y;
			params.dirty_w = dirty_rect.size.x;
			params.dirty_h = dirty_rect.size.y;
			params.tex_id = CLAMP(p_texture_id, 0, 31);
			params.center_px_x = (p_pos.x / float(vs)) - float(region_px_origin.x);
			params.center_px_z = (p_pos.z / float(vs)) - float(region_px_origin.y);
			params.radius_px = p_radius / float(vs);
			params.strength = p_strength;
			params.vertex_spacing = float(vs);

			PackedFloat32Array src_heights, dst_heights;
			if (!Terrain3DGpuEditor::extract_rf_floats(hmap, src_heights)) {
				continue;
			}
			PackedByteArray ctrl_bytes = cmap->get_data();
			if (ctrl_bytes.size() != int64_t(region_size) * int64_t(region_size) * 4) {
				continue;
			}

			if (!_gpu_editor->execute_edit(_terrain, params, src_heights, dst_heights, &ctrl_bytes, PackedFloat32Array(), PackedFloat32Array(), 1)) {
				continue;
			}

			cmap->set_data(region_size, region_size, false, Image::FORMAT_RF, ctrl_bytes);
			region->set_edited(true);
			region->set_modified(true);
			edited_regions.push_back(region);
			_last_dirty_rects.push_back(dirty_rect);

			Vector2 hrange = region->get_height_range();
			Vector2i world_px = region_px_origin + dirty_rect.position;
			AABB dirty_aabb(
					Vector3(world_px.x * vs, hrange.x, world_px.y * vs),
					Vector3(dirty_rect.size.x * vs, std::max(0.01f, hrange.y - hrange.x), dirty_rect.size.y * vs));
			Terrain3DDirtyRegionEvent evt;
			evt.region_loc = region_loc;
			evt.pixel_rect = dirty_rect;
			evt.world_aabb = dirty_aabb;
			evt.map_mask = MAP_MASK_CONTROL;
			evt.source = DIRTY_SOURCE_GPU_EDIT;
			dirty_events.push_back(evt);
		}
	}

	if (!edited_regions.empty()) {
		data->update_maps(TYPE_CONTROL, false, false);
		for (Ref<Terrain3DRegion> &region : edited_regions) {
			region->set_edited(false);
		}
		for (const Terrain3DDirtyRegionEvent &evt : dirty_events) {
			_terrain->notify_dirty_region(evt);
		}
		_terrain->snap();
		return true;
	}
	return false;
}

int Terrain3DEditor::add_edit_layer(const String &p_name, const int p_blend_mode, const float p_opacity) {
	return _edit_layers ? _edit_layers->add_layer(p_name, p_blend_mode, p_opacity) : -1;
}

bool Terrain3DEditor::remove_edit_layer(const int p_layer_id) {
	return _edit_layers ? _edit_layers->remove_layer(p_layer_id) : false;
}

bool Terrain3DEditor::set_layer_visible(const int p_layer_id, const bool p_visible) {
	return _edit_layers ? _edit_layers->set_layer_visible(p_layer_id, p_visible) : false;
}

bool Terrain3DEditor::set_layer_opacity(const int p_layer_id, const float p_opacity) {
	return _edit_layers ? _edit_layers->set_layer_opacity(p_layer_id, p_opacity) : false;
}

int Terrain3DEditor::get_layer_count() const {
	return _edit_layers ? _edit_layers->get_layer_count() : 0;
}

bool Terrain3DEditor::undo_layer_edit() {
	return _edit_layers ? _edit_layers->undo() : false;
}

bool Terrain3DEditor::redo_layer_edit() {
	return _edit_layers ? _edit_layers->redo() : false;
}

int Terrain3DEditor::bake_edit_layers() {
	IS_DATA_INIT_MESG("Terrain isn't initialized", 0);
	if (!_edit_layers) {
		return 0;
	}
	int baked = _edit_layers->bake_dirty_tiles(_terrain);
	if (baked > 0) {
		_last_dirty_rects = _edit_layers->get_last_baked_rects();
	}
	return baked;
}

bool Terrain3DEditor::apply_alpha_stamp(const Vector3 &p_pos, const Ref<Image> &p_alpha_img, const float p_radius, const float p_strength, const float p_angle, const int p_layer_id) {
	IS_DATA_INIT_MESG("Terrain isn't initialized", false);
	if (p_alpha_img.is_null() || p_alpha_img->is_empty() || p_radius <= 0.0f) {
		LOG(ERROR, "Invalid alpha stamp image or radius");
		return false;
	}

	PackedFloat32Array brush_floats;
	int bw = 0;
	int bh = 0;
	if (!Terrain3DGpuEditor::extract_alpha_floats(p_alpha_img, brush_floats, bw, bh)) {
		return false;
	}

	const real_t vs = _terrain->get_vertex_spacing();
	const float extent = p_radius * (std::abs(std::cos(p_angle)) + std::abs(std::sin(p_angle))) + float(vs);

	Terrain3DGpuEditParams params;
	params.op_mode = GPU_OP_ALPHA_STAMP;
	params.blend_mode = Terrain3DEditLayerStack::BLEND_ADD;
	params.brush_w = bw;
	params.brush_h = bh;
	params.radius_px = p_radius / float(vs);
	params.strength = p_strength;
	params.angle_rad = p_angle;
	params.gamma = 1.0f;

	Vector2 center(p_pos.x, p_pos.z);
	Vector2 min_xz(p_pos.x - extent, p_pos.z - extent);
	Vector2 max_xz(p_pos.x + extent, p_pos.z + extent);
	return _dispatch_gpu_height_edit(params, center, min_xz, max_xz, brush_floats, PackedFloat32Array(), 1, p_layer_id, Terrain3DEditLayerStack::BLEND_ADD);
}

bool Terrain3DEditor::apply_spline_deformation(const PackedVector3Array &p_points, const float p_width, const float p_falloff, const float p_height_offset, const int p_blend_mode, const int p_layer_id) {
	IS_DATA_INIT_MESG("Terrain isn't initialized", false);
	if (p_points.is_empty()) {
		LOG(ERROR, "Spline points array is empty");
		return false;
	}

	const real_t vs = _terrain->get_vertex_spacing();
	float min_x = p_points[0].x;
	float max_x = p_points[0].x;
	float min_z = p_points[0].z;
	float max_z = p_points[0].z;
	for (int i = 1; i < p_points.size(); ++i) {
		min_x = std::min(min_x, float(p_points[i].x));
		max_x = std::max(max_x, float(p_points[i].x));
		min_z = std::min(min_z, float(p_points[i].z));
		max_z = std::max(max_z, float(p_points[i].z));
	}
	const float pad = std::max(0.0f, p_width) * 0.5f + std::max(0.0f, p_falloff) + float(vs);

	PackedFloat32Array spline_vec4s;
	Terrain3DGpuEditor::pack_spline_vec4s(p_points, spline_vec4s);

	const int clamped_blend = CLAMP(p_blend_mode, int(Terrain3DEditLayerStack::BLEND_ADD), int(Terrain3DEditLayerStack::BLEND_MAX));
	Terrain3DGpuEditParams params;
	params.op_mode = GPU_OP_SPLINE_DEFORM;
	params.blend_mode = clamped_blend;
	params.spline_count = p_points.size();
	params.radius_px = std::max(0.0f, p_width);
	params.extra_x = p_height_offset;
	params.extra_z = std::max(0.0001f, p_falloff);

	Vector2 center((min_x + max_x) * 0.5f, (min_z + max_z) * 0.5f);
	Vector2 min_xz(min_x - pad, min_z - pad);
	Vector2 max_xz(max_x + pad, max_z + pad);
	return _dispatch_gpu_height_edit(params, center, min_xz, max_xz, PackedFloat32Array(), spline_vec4s, 1, p_layer_id, clamped_blend, &p_points);
}

///////////////////////////
// Protected Functions
///////////////////////////

void Terrain3DEditor::_bind_methods() {
	BIND_ENUM_CONSTANT(ADD);
	BIND_ENUM_CONSTANT(SUBTRACT);
	BIND_ENUM_CONSTANT(REPLACE);
	BIND_ENUM_CONSTANT(AVERAGE);
	BIND_ENUM_CONSTANT(GRADIENT);
	BIND_ENUM_CONSTANT(ERODE);
	BIND_ENUM_CONSTANT(OP_MAX);

	BIND_ENUM_CONSTANT(SCULPT);
	BIND_ENUM_CONSTANT(HEIGHT);
	BIND_ENUM_CONSTANT(TEXTURE);
	BIND_ENUM_CONSTANT(COLOR);
	BIND_ENUM_CONSTANT(ROUGHNESS);
	BIND_ENUM_CONSTANT(ANGLE);
	BIND_ENUM_CONSTANT(SCALE);
	BIND_ENUM_CONSTANT(AUTOSHADER);
	BIND_ENUM_CONSTANT(HOLES);
	BIND_ENUM_CONSTANT(NAVIGATION);
	BIND_ENUM_CONSTANT(INSTANCER);
	BIND_ENUM_CONSTANT(REGION);
	BIND_ENUM_CONSTANT(TOOL_MAX);

	ClassDB::bind_method(D_METHOD("set_terrain", "terrain"), &Terrain3DEditor::set_terrain);
	ClassDB::bind_method(D_METHOD("get_terrain"), &Terrain3DEditor::get_terrain);

	ClassDB::bind_method(D_METHOD("set_brush_data", "data"), &Terrain3DEditor::set_brush_data);
	ClassDB::bind_method(D_METHOD("set_tool", "tool"), &Terrain3DEditor::set_tool);
	ClassDB::bind_method(D_METHOD("get_tool"), &Terrain3DEditor::get_tool);
	ClassDB::bind_method(D_METHOD("set_operation", "operation"), &Terrain3DEditor::set_operation);
	ClassDB::bind_method(D_METHOD("get_operation"), &Terrain3DEditor::get_operation);
	ClassDB::bind_method(D_METHOD("start_operation", "position"), &Terrain3DEditor::start_operation);
	ClassDB::bind_method(D_METHOD("is_operating"), &Terrain3DEditor::is_operating);
	ClassDB::bind_method(D_METHOD("operate", "position", "camera_direction"), &Terrain3DEditor::operate);
	ClassDB::bind_method(D_METHOD("backup_region", "region"), &Terrain3DEditor::backup_region);
	ClassDB::bind_method(D_METHOD("stop_operation"), &Terrain3DEditor::stop_operation);

	ClassDB::bind_method(D_METHOD("apply_undo", "data"), &Terrain3DEditor::_apply_undo);

	ClassDB::bind_method(D_METHOD("set_gpu_compute_enabled", "enabled"), &Terrain3DEditor::set_gpu_compute_enabled);
	ClassDB::bind_method(D_METHOD("is_gpu_compute_active"), &Terrain3DEditor::is_gpu_compute_active);
	ClassDB::bind_method(D_METHOD("gpu_sculpt", "position", "radius", "strength", "operation", "target_height", "layer_id"), &Terrain3DEditor::gpu_sculpt, DEFVAL(0.0f), DEFVAL(-1));
	ClassDB::bind_method(D_METHOD("gpu_erode", "position", "radius", "strength", "iterations", "talus_angle", "layer_id"), &Terrain3DEditor::gpu_erode, DEFVAL(4), DEFVAL(35.0f), DEFVAL(-1));
	ClassDB::bind_method(D_METHOD("gpu_splat", "position", "radius", "strength", "texture_id", "operation"), &Terrain3DEditor::gpu_splat, DEFVAL(0));

	ClassDB::bind_method(D_METHOD("add_edit_layer", "name", "blend_mode", "opacity"), &Terrain3DEditor::add_edit_layer, DEFVAL(0), DEFVAL(1.0f));
	ClassDB::bind_method(D_METHOD("remove_edit_layer", "layer_id"), &Terrain3DEditor::remove_edit_layer);
	ClassDB::bind_method(D_METHOD("set_layer_visible", "layer_id", "visible"), &Terrain3DEditor::set_layer_visible);
	ClassDB::bind_method(D_METHOD("set_layer_opacity", "layer_id", "opacity"), &Terrain3DEditor::set_layer_opacity);
	ClassDB::bind_method(D_METHOD("get_layer_count"), &Terrain3DEditor::get_layer_count);
	ClassDB::bind_method(D_METHOD("undo_layer_edit"), &Terrain3DEditor::undo_layer_edit);
	ClassDB::bind_method(D_METHOD("redo_layer_edit"), &Terrain3DEditor::redo_layer_edit);
	ClassDB::bind_method(D_METHOD("bake_edit_layers"), &Terrain3DEditor::bake_edit_layers);

	ClassDB::bind_method(D_METHOD("apply_alpha_stamp", "position", "alpha_image", "radius", "strength", "angle", "layer_id"), &Terrain3DEditor::apply_alpha_stamp, DEFVAL(0.0f), DEFVAL(-1));
	ClassDB::bind_method(D_METHOD("apply_spline_deformation", "points", "width", "falloff", "height_offset", "blend_mode", "layer_id"), &Terrain3DEditor::apply_spline_deformation, DEFVAL(2), DEFVAL(-1));
	ClassDB::bind_method(D_METHOD("get_last_dirty_rects"), &Terrain3DEditor::get_last_dirty_rects);
}
