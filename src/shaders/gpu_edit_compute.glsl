// Copyright © 2023-2026 Cory Petkovsek, Roope Palmroos, and Contributors.

R"(#version 450

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(std430, set = 0, binding = 0) readonly buffer SrcHeightBuffer {
	float src_heights[];
};

layout(std430, set = 0, binding = 1) writeonly buffer DstHeightBuffer {
	float dst_heights[];
};

layout(std430, set = 0, binding = 2) buffer ControlBuffer {
	uint control_data[];
};

layout(std430, set = 0, binding = 3) readonly buffer BrushAlphaBuffer {
	float brush_alpha[];
};

layout(std430, set = 0, binding = 4) readonly buffer SplineBuffer {
	vec4 spline_points[];
};

layout(std140, set = 0, binding = 5) uniform EditParams {
	ivec4 region_info;   // x: region_size, y: op_mode, z: blend_mode, w: spline_count
	ivec4 dirty_rect;    // x: min_x, y: min_y, z: width, w: height
	ivec4 brush_info;    // x: brush_w, y: brush_h, z: tex_id, w: is_overlay
	vec4 brush_geom;     // x: center_px_x, y: center_px_z, z: radius_px_or_width, w: strength
	vec4 extra_params;   // x: target_height_or_offset, y: angle_rad, z: falloff_or_talus, w: vertex_spacing
	vec4 region_origin;  // x: world_origin_x, y: world_origin_z, z: gamma, w: reserved
};

const int OP_SCULPT_ADD = 0;
const int OP_SCULPT_SUBTRACT = 1;
const int OP_SCULPT_FLATTEN = 2;
const int OP_SMOOTH_BOX = 3;
const int OP_ERODE_THERMAL = 4;
const int OP_SPLAT_TEXTURE = 5;
const int OP_ALPHA_STAMP = 6;
const int OP_SPLINE_DEFORM = 7;

const int BLEND_ADD = 0;
const int BLEND_SUBTRACT = 1;
const int BLEND_REPLACE = 2;
const int BLEND_MIN = 3;
const int BLEND_MAX = 4;

float sample_brush_bilinear(vec2 uv) {
	int bw = brush_info.x;
	int bh = brush_info.y;
	if (bw <= 0 || bh <= 0) {
		return 1.0;
	}
	vec2 clamped_uv = clamp(uv, vec2(0.0), vec2(1.0));
	vec2 fcoord = clamped_uv * vec2(float(max(bw - 1, 0)), float(max(bh - 1, 0)));
	ivec2 p0 = ivec2(floor(fcoord));
	ivec2 p1 = min(p0 + ivec2(1), ivec2(bw - 1, bh - 1));
	vec2 f = fcoord - vec2(p0);

	float a00 = brush_alpha[p0.y * bw + p0.x];
	float a10 = brush_alpha[p0.y * bw + p1.x];
	float a01 = brush_alpha[p1.y * bw + p0.x];
	float a11 = brush_alpha[p1.y * bw + p1.x];

	float ax0 = mix(a00, a10, f.x);
	float ax1 = mix(a01, a11, f.x);
	return mix(ax0, ax1, f.y);
}

float load_height_clamped(int x, int y, int rsize) {
	int cx = clamp(x, 0, rsize - 1);
	int cy = clamp(y, 0, rsize - 1);
	float v = src_heights[cy * rsize + cx];
	return isnan(v) ? 0.0 : v;
}

void main() {
	ivec2 local_gid = ivec2(gl_GlobalInvocationID.xy);
	if (local_gid.x >= dirty_rect.z || local_gid.y >= dirty_rect.w) {
		return;
	}

	ivec2 px = dirty_rect.xy + local_gid;
	int rsize = region_info.x;
	if (px.x < 0 || px.y < 0 || px.x >= rsize || px.y >= rsize) {
		return;
	}

	int idx = px.y * rsize + px.x;
	int op_mode = region_info.y;
	int blend_mode = region_info.z;
	float h = src_heights[idx];
	if (isnan(h)) {
		h = 0.0;
	}

	float strength = brush_geom.w;
	float radius = max(brush_geom.z, 0.0001);
	vec2 d = vec2(px) - brush_geom.xy;
	float dist = length(d);
	float radial_w = 1.0 - smoothstep(0.0, 1.0, clamp(dist / radius, 0.0, 1.0));

	if (op_mode == OP_SCULPT_ADD) {
		float w = radial_w;
		if (brush_info.x > 0 && brush_info.y > 0) {
			vec2 uv = (vec2(px) - brush_geom.xy) / (2.0 * radius) + vec2(0.5);
			w *= sample_brush_bilinear(uv);
		}
		dst_heights[idx] = h + strength * w;
	} else if (op_mode == OP_SCULPT_SUBTRACT) {
		float w = radial_w;
		if (brush_info.x > 0 && brush_info.y > 0) {
			vec2 uv = (vec2(px) - brush_geom.xy) / (2.0 * radius) + vec2(0.5);
			w *= sample_brush_bilinear(uv);
		}
		dst_heights[idx] = h - strength * w;
	} else if (op_mode == OP_SCULPT_FLATTEN) {
		float t = clamp(strength * radial_w, 0.0, 1.0);
		dst_heights[idx] = mix(h, extra_params.x, t);
	} else if (op_mode == OP_SMOOTH_BOX) {
		float sum = 0.0;
		for (int dy = -1; dy <= 1; dy++) {
			for (int dx = -1; dx <= 1; dx++) {
				sum += load_height_clamped(px.x + dx, px.y + dy, rsize);
			}
		}
		float avg = sum / 9.0;
		float t = clamp(strength * radial_w, 0.0, 1.0);
		dst_heights[idx] = mix(h, avg, t);
	} else if (op_mode == OP_ERODE_THERMAL) {
		float talus = max(extra_params.z, 0.0001);
		float mask_w = (brush_geom.z > 0.0) ? radial_w : 1.0;
		if (mask_w <= 0.0) {
			dst_heights[idx] = h;
			return;
		}
		float n0 = load_height_clamped(px.x - 1, px.y, rsize);
		float n1 = load_height_clamped(px.x + 1, px.y, rsize);
		float n2 = load_height_clamped(px.x, px.y - 1, rsize);
		float n3 = load_height_clamped(px.x, px.y + 1, rsize);

		float flux = 0.0;
		float diffs[4] = float[4](h - n0, h - n1, h - n2, h - n3);
		for (int i = 0; i < 4; i++) {
			float df = diffs[i];
			if (df > talus) {
				flux -= 0.25 * clamp(strength, 0.0, 1.0) * (df - talus);
			} else if (-df > talus) {
				flux += 0.25 * clamp(strength, 0.0, 1.0) * ((-df) - talus);
			}
		}
		dst_heights[idx] = h + flux * mask_w;
	} else if (op_mode == OP_SPLAT_TEXTURE) {
		dst_heights[idx] = h;
		if (radial_w <= 0.0) {
			return;
		}
		uint ctrl = control_data[idx];
		uint base_id = (ctrl >> 27) & 0x1Fu;
		uint overlay_id = (ctrl >> 22) & 0x1Fu;
		float blend_f = float((ctrl >> 14) & 0xFFu) / 255.0;
		uint auto_flag = ctrl & 0x1u;
		uint tex_id = uint(brush_info.z) & 0x1Fu;

		if (blend_mode == BLEND_REPLACE) {
			if (radial_w > 0.5) {
				base_id = tex_id;
				overlay_id = tex_id;
				blend_f = 0.0;
				auto_flag = 0u;
			}
		} else {
			float delta = clamp(radial_w * strength, 0.0, 1.0);
			if (blend_mode == BLEND_SUBTRACT) {
				if (base_id == tex_id) {
					blend_f = clamp(blend_f + delta, 0.0, 1.0);
				}
				if (overlay_id == tex_id) {
					blend_f = clamp(blend_f - delta, 0.0, 1.0);
				}
			} else {
				if (tex_id != base_id && tex_id != overlay_id) {
					if (blend_f < 0.5) {
						overlay_id = tex_id;
					} else {
						base_id = tex_id;
					}
				}
				if (base_id == tex_id) {
					blend_f = clamp(blend_f - delta, 0.0, 1.0);
					if (radial_w > 0.5 && blend_f < 0.5) {
						auto_flag = 0u;
					}
				}
				if (overlay_id == tex_id) {
					blend_f = clamp(blend_f + delta, 0.0, 1.0);
					if (radial_w > 0.5 && blend_f >= 0.5) {
						auto_flag = 0u;
					}
				}
			}
		}

		uint blend_u = uint(clamp(round(blend_f * 255.0), 0.0, 255.0));
		uint clear_mask = ~((0x1Fu << 27) | (0x1Fu << 22) | (0xFFu << 14) | 0x1u);
		control_data[idx] = (ctrl & clear_mask) | (base_id << 27) | (overlay_id << 22) | (blend_u << 14) | auto_flag;
	} else if (op_mode == OP_ALPHA_STAMP) {
		vec2 rel = (vec2(px) - brush_geom.xy) / (2.0 * radius);
		float angle = extra_params.y;
		float c = cos(-angle);
		float s = sin(-angle);
		vec2 rot_uv = vec2(rel.x * c - rel.y * s, rel.x * s + rel.y * c) + vec2(0.5);
		if (rot_uv.x < 0.0 || rot_uv.x > 1.0 || rot_uv.y < 0.0 || rot_uv.y > 1.0) {
			dst_heights[idx] = h;
			return;
		}
		float alpha = sample_brush_bilinear(rot_uv);
		float gamma = region_origin.z;
		if (gamma > 0.0) {
			alpha = pow(max(alpha, 0.0), gamma);
		}
		if (blend_mode == BLEND_SUBTRACT) {
			dst_heights[idx] = h - alpha * strength;
		} else if (blend_mode == BLEND_REPLACE) {
			dst_heights[idx] = mix(h, extra_params.x, clamp(alpha * strength, 0.0, 1.0));
		} else if (blend_mode == BLEND_MIN) {
			dst_heights[idx] = min(h, h + alpha * strength);
		} else if (blend_mode == BLEND_MAX) {
			dst_heights[idx] = max(h, h + alpha * strength);
		} else {
			dst_heights[idx] = h + alpha * strength;
		}
	} else if (op_mode == OP_SPLINE_DEFORM) {
		int scount = region_info.w;
		if (scount <= 0) {
			dst_heights[idx] = h;
			return;
		}
		vec2 world_xz = region_origin.xy + vec2(px) * extra_params.w;
		float min_dist = 1e20;
		float target_y = spline_points[0].y + extra_params.x;

		if (scount == 1) {
			min_dist = length(world_xz - spline_points[0].xz);
		} else {
			for (int i = 0; i < scount - 1; i++) {
				vec3 a = spline_points[i].xyz;
				vec3 b = spline_points[i + 1].xyz;
				vec2 ab = b.xz - a.xz;
				float ab_len2 = dot(ab, ab);
				float seg_t = (ab_len2 > 1e-6) ? clamp(dot(world_xz - a.xz, ab) / ab_len2, 0.0, 1.0) : 0.0;
				vec2 closest = a.xz + ab * seg_t;
				float seg_dist = length(world_xz - closest);
				if (seg_dist < min_dist) {
					min_dist = seg_dist;
					target_y = mix(a.y, b.y, seg_t) + extra_params.x;
				}
			}
		}

		float half_w = max(brush_geom.z, 0.0) * 0.5;
		float falloff_w = max(extra_params.z, max(0.0001, half_w * 1e-5));
		float weight = (min_dist <= half_w) ? 1.0 : (1.0 - smoothstep(half_w, half_w + falloff_w, min_dist));

		if (blend_mode == BLEND_ADD) {
			dst_heights[idx] = h + target_y * weight;
		} else if (blend_mode == BLEND_SUBTRACT) {
			dst_heights[idx] = h - target_y * weight;
		} else if (blend_mode == BLEND_REPLACE) {
			dst_heights[idx] = mix(h, target_y, weight);
		} else if (blend_mode == BLEND_MIN) {
			dst_heights[idx] = mix(h, min(h, target_y), weight);
		} else if (blend_mode == BLEND_MAX) {
			dst_heights[idx] = mix(h, max(h, target_y), weight);
		} else {
			dst_heights[idx] = mix(h, target_y, weight);
		}
	} else {
		dst_heights[idx] = h;
	}
}
)"
