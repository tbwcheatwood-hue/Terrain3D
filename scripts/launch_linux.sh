#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
PROJECT_DIR="${REPO_ROOT}/project"

MODE="demo"
SCENE_PATH="res://demo/Demo.tscn"
FORCE_COMPAT=0
FORCE_DISPLAY_DRIVER=""
EXTRA_ARGS=()

usage() {
	cat <<'EOF'
Usage: ./scripts/launch_linux.sh [options] [-- extra_godot_args...]

Modes:
  --demo              Launch main Demo scene (default: res://demo/Demo.tscn)
  --code-demo         Launch CodeGeneratedDemo.tscn
  --nav-demo          Launch NavigationDemo.tscn
  --editor            Launch the Godot Editor on project/

Display & Rendering:
  --compatibility     Force OpenGL Compatibility renderer (gl_compatibility)
  --wayland           Force Wayland display driver
  --x11               Force X11 display driver
  -h, --help          Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
	case "$1" in
		--editor)
			MODE="editor"
			shift
			;;
		--demo)
			MODE="demo"
			SCENE_PATH="res://demo/Demo.tscn"
			shift
			;;
		--code-demo)
			MODE="demo"
			SCENE_PATH="res://demo/CodeGeneratedDemo.tscn"
			shift
			;;
		--nav-demo)
			MODE="demo"
			SCENE_PATH="res://demo/NavigationDemo.tscn"
			shift
			;;
		--compatibility)
			FORCE_COMPAT=1
			shift
			;;
		--wayland)
			FORCE_DISPLAY_DRIVER="wayland"
			shift
			;;
		--x11)
			FORCE_DISPLAY_DRIVER="x11"
			shift
			;;
		-h|--help)
			usage
			exit 0
			;;
		--)
			shift
			EXTRA_ARGS+=("$@")
			break
			;;
		*)
			EXTRA_ARGS+=("$1")
			shift
			;;
	esac
done

find_godot() {
	if [[ -n "${GODOT:-}" && -x "${GODOT}" ]]; then
		echo "${GODOT}"
		return 0
	fi
	if command -v godot4 >/dev/null 2>&1; then
		command -v godot4
		return 0
	fi
	if command -v godot >/dev/null 2>&1; then
		command -v godot
		return 0
	fi
	local candidates=(
		"${REPO_ROOT}/../living-atlas/.tools/Godot_v4.7.2-stable_linux.x86_64"
		"${REPO_ROOT}/.tools/Godot_v4.7.2-stable_linux.x86_64"
		"/usr/local/bin/godot4"
		"/usr/bin/godot4"
		"${HOME}/.local/bin/godot4"
		"${HOME}/.local/bin/godot"
	)
	local c
	for c in "${candidates[@]}"; do
		if [[ -x "$c" ]]; then
			echo "$c"
			return 0
		fi
	done
	local discovered
	discovered="$(find "${REPO_ROOT}/.." -maxdepth 3 -type f -name 'Godot_*linux.x86_64' -executable 2>/dev/null | head -n 1 || true)"
	if [[ -n "$discovered" && -x "$discovered" ]]; then
		echo "$discovered"
		return 0
	fi
	return 1
}

GODOT_BIN="$(find_godot || true)"
if [[ -z "$GODOT_BIN" ]]; then
	echo "ERROR: Could not locate Godot 4 binary. Set GODOT=/path/to/godot4 or add godot4 to PATH." >&2
	exit 1
fi

# Detect Linux display session (Wayland vs X11).
DISPLAY_DRIVER=""
if [[ -n "$FORCE_DISPLAY_DRIVER" ]]; then
	DISPLAY_DRIVER="$FORCE_DISPLAY_DRIVER"
elif [[ -n "${WAYLAND_DISPLAY:-}" ]]; then
	DISPLAY_DRIVER="wayland"
elif [[ -n "${DISPLAY:-}" ]]; then
	DISPLAY_DRIVER="x11"
elif [[ "${XDG_SESSION_TYPE:-}" == "wayland" ]]; then
	DISPLAY_DRIVER="wayland"
elif [[ "${XDG_SESSION_TYPE:-}" == "x11" ]]; then
	DISPLAY_DRIVER="x11"
else
	echo "ERROR: No active graphical session detected (WAYLAND_DISPLAY and DISPLAY are unset)." >&2
	echo "       Start an X11/Wayland session or pass --display-driver headless via build_and_test.sh." >&2
	exit 1
fi

# Ensure project GDExtension metadata exists before launching.
if [[ ! -f "${PROJECT_DIR}/.godot/extension_list.cfg" ]]; then
	echo "==> Importing Godot project metadata..."
	timeout 120s "${GODOT_BIN}" --headless --path "${PROJECT_DIR}" --import
	if command -v git >/dev/null 2>&1 && git -C "${REPO_ROOT}" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
		git -C "${REPO_ROOT}" checkout -- project/demo/assets/models/*.glb.import 2>/dev/null || true
	fi
fi

BASE_ARGS=(--path "${PROJECT_DIR}" --display-driver "${DISPLAY_DRIVER}")
if [[ "$MODE" == "editor" ]]; then
	BASE_ARGS+=(-e)
else
	BASE_ARGS+=("${SCENE_PATH}")
fi

echo "==> Godot:          ${GODOT_BIN}"
echo "==> Display Driver: ${DISPLAY_DRIVER}"
echo "==> Mode:           ${MODE}"

if [[ "$FORCE_COMPAT" -eq 1 ]]; then
	echo "==> Renderer:       gl_compatibility (opengl3)"
	exec "${GODOT_BIN}" "${BASE_ARGS[@]}" --rendering-driver opengl3 --rendering-method gl_compatibility "${EXTRA_ARGS[@]}"
fi

echo "==> Renderer:       Forward+ (vulkan) with automatic gl_compatibility fallback"
log_file="$(mktemp)"
cleanup() {
	rm -f "${log_file}"
}
trap cleanup EXIT

set +e
"${GODOT_BIN}" "${BASE_ARGS[@]}" --rendering-driver vulkan "${EXTRA_ARGS[@]}" 2>&1 | tee "${log_file}"
rc=${PIPESTATUS[0]}
set -e

if [[ $rc -eq 0 ]]; then
	exit 0
fi

if grep -qiE "vulkan|vkCreateInstance|RenderingDevice|Unable to initialize|Failed to create.*driver|video driver" "${log_file}"; then
	echo "==> Vulkan initialization failed (exit=${rc}); falling back to gl_compatibility (opengl3)..." >&2
	if [[ "$DISPLAY_DRIVER" == "wayland" && -n "${DISPLAY:-}" ]] && grep -qiE "wayland|DisplayServer" "${log_file}"; then
		echo "==> Wayland display initialization also failed; falling back to X11 + gl_compatibility..." >&2
		DISPLAY_DRIVER="x11"
		BASE_ARGS=(--path "${PROJECT_DIR}" --display-driver "${DISPLAY_DRIVER}")
		if [[ "$MODE" == "editor" ]]; then
			BASE_ARGS+=(-e)
		else
			BASE_ARGS+=("${SCENE_PATH}")
		fi
	fi
	cleanup
	exec "${GODOT_BIN}" "${BASE_ARGS[@]}" --rendering-driver opengl3 --rendering-method gl_compatibility "${EXTRA_ARGS[@]}"
fi

exit "$rc"
