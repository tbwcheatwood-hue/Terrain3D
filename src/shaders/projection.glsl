// Copyright © 2023-2026 Cory Petkovsek, Roope Palmroos, and Contributors.

R"(

//INSERT: PROJECTION
	if (i_normal.y <= 0.7071067811865475) { // sqrt(0.5)
		// Projected normal map alignment matrix
		p_align = mat2(vec2(i_normal.z, -i_normal.x), vec2(i_normal.x, i_normal.z));
		// Fast 45 degree snapping https://iquilezles.org/articles/noatan/
		// A fragment with no XZ slope has no direction to project along, and
		// normalize() of a zero vector is undefined in GLSL (NaN texture coords).
		vec2 proj_xz = -i_normal.xz;
		float proj_len = length(proj_xz);
		proj_xz = (proj_len > 1e-5) ? proj_xz / proj_len : vec2(0.0, 1.0);
		vec2 xz = round(proj_xz * 1.3065629648763765); // sqrt(1.0 + sqrt(0.5))
		xz *= abs(xz.x) + abs(xz.y) > 1.5 ? 0.7071067811865475 : 1.0; // sqrt(0.5)
		xz = vec2(-xz.y, xz.x);
		i_pos = floor(vec2(dot(i_pos, xz), -h));
		i_uv = vec2(dot(i_vertex.xz, xz), -i_vertex.y);
		#ifndef IS_DISPLACEMENT_BUFFER
		i_dd.xy = vec2(dot(base_ddx.xz, xz), -base_ddx.y);
		i_dd.zw = vec2(dot(base_ddy.xz, xz), -base_ddy.y);
		#endif
	}

)"
