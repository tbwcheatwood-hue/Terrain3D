![Terrain3D Logo](/doc/docs/images/terrain3d.jpg)

# Terrain3D
A high performance, editable terrain system for Godot 4.


## Features
* Written in C++ as a GDExtension addon, which works with official builds of Godot Engine
* [Can be accessed](https://terrain3d.readthedocs.io/en/stable/docs/programming_languages.html) by GDScript, C#, and any language Godot supports
* Terrains as small as 64x64m up to 65.5x65.5km (4295km^2) in non-contiguous and variable sized regions
* Up to 32 textures
* Up to 10 levels of detail for the terrain mesh
* Foliage instancing, with up to 10 levels of detail, and a shadow impostor
* Sculpting, holes, texture painting, texture detiling, painting colors and wetness
* Imports heightmaps from [HTerrain](https://github.com/Zylann/godot_heightmap_plugin/), Gaea, World Creator, World Machine, Unity, Unreal and any tool that can export a heightmap. See [heightmaps](https://terrain3d.readthedocs.io/en/stable/docs/heightmaps.html)


## Games Using Terrain3D

Please see the [featured games using Terrain3D](https://terrain3d.readthedocs.io/en/latest/docs/games.html) for examples of what it can do.


## Getting Started

1. Read the [Introduction](https://terrain3d.readthedocs.io/en/stable/docs/introduction.html) to understand how this terrain system works.

2. Read the [Installation & Upgrade](https://terrain3d.readthedocs.io/en/stable/docs/installation.html) instructions.

3. Watch the [tutorial videos](https://terrain3d.readthedocs.io/en/stable/docs/tutorial_videos.html) and read through the documentation.

4. For support, read [Getting Help](https://terrain3d.readthedocs.io/en/stable/docs/getting_help.html) and join our [Discord server](https://tokisan.com/discord).


## Linux Build & Test Pipeline

Reproducible Linux builds use C++20 with `-Wall -Wextra -Wno-unused-parameter`, `SCONS_CACHE` caching, and optional AddressSanitizer / ThreadSanitizer instrumentation:

```bash
# Clean build + headless GDScript test suites (template_debug by default)
./scripts/build_and_test.sh --clean

# Custom target and parallelism
./scripts/build_and_test.sh --target template_debug --jobs 8
./scripts/build_and_test.sh --target template_release --jobs 8

# Optional sanitizer builds via SCons directly
SCONS_CACHE=~/.cache/scons-terrain3d scons -j8 platform=linux target=template_debug use_asan=yes
SCONS_CACHE=~/.cache/scons-terrain3d scons -j8 platform=linux target=template_debug use_tsan=yes
```

`build_and_test.sh` automatically discovers `scons` and `godot`/`godot4` (respecting `SCONS` and `GODOT` environment overrides), builds the GDExtension library into `project/addons/terrain_3d/bin/`, imports project metadata if needed, and runs every `tests/test_*.gd` suite headlessly.

## Linux Runtime Launcher

Use `./scripts/launch_linux.sh` to run the project or editor with automatic Wayland (`WAYLAND_DISPLAY`) / X11 (`DISPLAY`) session detection and automatic Forward+ (Vulkan) to `gl_compatibility` (OpenGL 3) fallback if Vulkan fails to initialize:

```bash
./scripts/launch_linux.sh --demo           # Main Demo.tscn (default)
./scripts/launch_linux.sh --code-demo      # CodeGeneratedDemo.tscn
./scripts/launch_linux.sh --nav-demo       # NavigationDemo.tscn
./scripts/launch_linux.sh --editor         # Open project in Godot Editor
./scripts/launch_linux.sh --compatibility  # Force OpenGL Compatibility renderer
```

## Hardened Heightmap I/O Formats

`Terrain3DUtil` (backed by `Terrain3DIO`) provides validated heightmap import/export and a non-blocking `std::thread` async I/O queue:

* **16-bit Grayscale PNG** (`save_heightmap_16bit_png`, `load_heightmap_16bit_png`): True 16-bit (`bit_depth=16`, `color_type=0`) PNG encoder/decoder with strict magic signature, `IHDR`, `IDAT`, `IEND`, and per-chunk CRC32 validation, PNG scanline filter reconstruction (`0..4`), and `NaN`/`Inf` sanitization.
* **32-bit Float EXR** (`save_heightmap_exr`, `load_heightmap_exr`): OpenEXR magic/version header verification, `FORMAT_RF` float storage, and finite-value validation/`NaN`/`Inf` sanitization on both save and load.
* **16-bit RAW / R16** (`save_heightmap_r16`, `load_heightmap_r16`): Strict `width * height * 2 == file_size` byte-length verification, power-of-two and bounds (`[1, 16384]`) checks, little-endian and big-endian support, and square auto-detection (`size = Vector2i(0, 0)`).
* **Async I/O Queue** (`import_heightmap_async`, `export_heightmap_async`, `is_io_job_done`, `get_io_job_result`, `cancel_io_job`): Non-blocking worker thread backed by `Terrain3DAsyncJobHandle` returning structured status dictionaries (`done`, `ok`, `error`, `state`, `latency_us`, `image`, `message`).

## Upgrade Architecture Notes

* Shared cross-subsystem contracts live in `src/terrain_3d_interfaces.h` (`Terrain3DDirtyRegionEvent`, `Terrain3DTileId`, `Terrain3DAsyncJobHandle`, and `Terrain3DShaderContract`).
* Runtime telemetry counters (`Terrain3DTelemetry`) and async I/O handles use lock-free atomics for low-overhead inspection from GDScript and tests.


## News & Updates

Announcements are made on these media channels:

||||||
|--|--|--|--|--|
| [Discord](https://tokisan.com/discord) | [X](https://x.com/TokisanGames) | [YouTube](https://www.youtube.com/@TokisanGames) | [Website](https://tokisan.com/) | [Github](https://github.com/TokisanGames) |

See the [Development Roadmap](https://github.com/users/TokisanGames/projects/3) for the priority of pending issues.


## Credit

See the team in [AUTHORS.md](https://terrain3d.readthedocs.io/en/stable/docs/authors.html) and on the right of the github page.


## Contributing

Please see [Contributing](https://terrain3d.readthedocs.io/en/latest/docs/contributing.html) if you would like to help make Terrain3D the best terrain system for Godot.


## License

This addon has been released under the [MIT License](https://github.com/TokisanGames/Terrain3D/blob/main/LICENSE.txt).
