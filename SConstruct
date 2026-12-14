#!/usr/bin/env python
from glob import glob
from pathlib import Path
import os

ARGUMENTS.setdefault("api_version", "4.6")

# TODO: Do not copy environment after godot-cpp/test is updated <https://github.com/godotengine/godot-cpp/blob/master/test/SConstruct>.
def _parse_bool_arg(name, default=False):
    val = ARGUMENTS.pop(name, None)
    if val is None:
        return default
    return str(val).strip().lower() in ("1", "yes", "true", "y", "on")


use_asan = _parse_bool_arg("use_asan", False)
use_tsan = _parse_bool_arg("use_tsan", False)
if use_asan and use_tsan:
    print("ERROR: use_asan=yes and use_tsan=yes cannot be enabled simultaneously.")
    Exit(1)

scons_cache_path = os.environ.get("SCONS_CACHE", "").strip()
if scons_cache_path:
    os.makedirs(scons_cache_path, exist_ok=True)
    CacheDir(scons_cache_path)
    Decider("MD5")
    print("Scons cache enabled... (path: '" + scons_cache_path + "')")

env = SConscript("godot-cpp/SConstruct")

# Reproducible Linux compiler flags, C++20, warnings, zlib/pthread, and optional sanitizers.
if env["platform"] == "linux":
    cxxflags = [f for f in env.get("CXXFLAGS", []) if f != "-std=c++17"]
    if "-std=c++20" not in cxxflags:
        cxxflags.append("-std=c++20")
    env.Replace(CXXFLAGS=cxxflags)
    env.Append(CCFLAGS=["-Wall", "-Wextra", "-Wno-unused-parameter"])
    env.Append(LIBS=["z", "pthread"])
    if use_asan:
        print("Enabling AddressSanitizer (-fsanitize=address)")
        env.Append(CCFLAGS=["-fsanitize=address", "-fno-omit-frame-pointer"])
        env.Append(LINKFLAGS=["-fsanitize=address"])
    elif use_tsan:
        print("Enabling ThreadSanitizer (-fsanitize=thread)")
        env.Append(CCFLAGS=["-fsanitize=thread", "-fno-omit-frame-pointer"])
        env.Append(LINKFLAGS=["-fsanitize=thread"])

# Add source files.
env.Append(CPPPATH=["src/"])
sources = Glob("src/*.cpp")

# Add the test suite to debug builds. See tests/tests.h
if env["target"] != "template_release":
    env.Append(CPPPATH=["tests/"])
    env.Append(CPPDEFINES=["TERRAIN3D_TESTS"])
    sources += Glob("tests/*.cpp")

# Find gdextension path even if the directory or extension is renamed (e.g. project/addons/example/example.gdextension).
(extension_path,) = glob("project/addons/terrain_3d/*.gdextension")

# Find the addon path (e.g. project/addons/example).
addon_path = Path(extension_path).parent

# Find the project name from the gdextension file (e.g. example).
project_name = Path(extension_path).stem

# Embed documentation into the engine
if env["target"] in ["editor", "template_debug"]:
    doc_data = env.GodotCPPDocData("src/gen/doc_data.gen.cpp", source=Glob("doc/doc_classes/*.xml"))
    sources.append(doc_data)

# Create the library target (e.g. libexample.linux.debug.x86_64.so).
debug_or_release = "release" if env["target"] == "template_release" else "debug"
if env["platform"] == "macos":
    library = env.SharedLibrary(
        "{0}/bin/lib{1}.{2}.{3}.framework/{1}.{2}.{3}".format(
            addon_path,
            project_name,
            env["platform"],
            debug_or_release,
        ),
        source=sources,
    )
else:
    library = env.SharedLibrary(
        "{}/bin/lib{}.{}.{}.{}{}".format(
            addon_path,
            project_name,
            env["platform"],
            debug_or_release,
            env["arch"],
            env["SHLIBSUFFIX"],
        ),
        source=sources,
    )

Default(library)
