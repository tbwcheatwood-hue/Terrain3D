#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
PROJECT_DIR="${REPO_ROOT}/project"
TESTS_DIR="${REPO_ROOT}/tests"

TARGET="template_debug"
CLEAN_BUILD=0
JOBS="$(nproc 2>/dev/null || echo 4)"
EXTRA_SCONS_ARGS=()

usage() {
	cat <<'EOF'
Usage: ./scripts/build_and_test.sh [options]

Options:
  --clean                       Clean build artifacts before building
  --target <template_debug|template_release>
                                SCons target to build (default: template_debug)
  --jobs <N>                    Parallel build jobs (default: nproc)
  --use-asan                    Build with AddressSanitizer (use_asan=yes)
  --use-tsan                    Build with ThreadSanitizer (use_tsan=yes)
  -h, --help                    Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
	case "$1" in
		--clean)
			CLEAN_BUILD=1
			shift
			;;
		--target)
			if [[ $# -lt 2 ]]; then
				echo "ERROR: --target requires an argument" >&2
				exit 2
			fi
			TARGET="$2"
			shift 2
			;;
		--jobs)
			if [[ $# -lt 2 ]]; then
				echo "ERROR: --jobs requires a positive integer" >&2
				exit 2
			fi
			JOBS="$2"
			shift 2
			;;
		--use-asan)
			EXTRA_SCONS_ARGS+=("use_asan=yes")
			shift
			;;
		--use-tsan)
			EXTRA_SCONS_ARGS+=("use_tsan=yes")
			shift
			;;
		-h|--help)
			usage
			exit 0
			;;
		*)
			echo "ERROR: Unknown option: $1" >&2
			usage >&2
			exit 2
			;;
	esac
done

if [[ "$TARGET" != "template_debug" && "$TARGET" != "template_release" ]]; then
	echo "ERROR: Invalid --target '$TARGET' (expected template_debug or template_release)" >&2
	exit 2
fi

if ! [[ "$JOBS" =~ ^[1-9][0-9]*$ ]]; then
	echo "ERROR: Invalid --jobs '$JOBS'" >&2
	exit 2
fi

find_scons() {
	if [[ -n "${SCONS:-}" && -x "${SCONS}" ]]; then
		echo "${SCONS}"
		return 0
	fi
	if command -v scons >/dev/null 2>&1; then
		command -v scons
		return 0
	fi
	local candidates=(
		"${REPO_ROOT}/.venv-build/bin/scons"
		"${REPO_ROOT}/.venv/bin/scons"
		"${REPO_ROOT}/../Terrain3D/.venv-build/bin/scons"
		"${HOME}/.local/bin/scons"
	)
	local c
	for c in "${candidates[@]}"; do
		if [[ -x "$c" ]]; then
			echo "$c"
			return 0
		fi
	done
	return 1
}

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

SCONS_BIN="$(find_scons || true)"
if [[ -z "$SCONS_BIN" ]]; then
	echo "ERROR: Could not locate scons. Set SCONS=/path/to/scons or install scons." >&2
	exit 1
fi

GODOT_BIN="$(find_godot || true)"
if [[ -z "$GODOT_BIN" ]]; then
	echo "ERROR: Could not locate Godot 4 binary. Set GODOT=/path/to/godot4 or add godot4 to PATH." >&2
	exit 1
fi

export SCONS_CACHE="${SCONS_CACHE:-${XDG_CACHE_HOME:-${HOME}/.cache}/scons-terrain3d}"
mkdir -p "${SCONS_CACHE}"

echo "==> Repo:        ${REPO_ROOT}"
echo "==> SCons:       ${SCONS_BIN}"
echo "==> Godot:       ${GODOT_BIN}"
echo "==> Target:      ${TARGET}"
echo "==> Jobs:        ${JOBS}"
echo "==> SCONS_CACHE: ${SCONS_CACHE}"

cd "${REPO_ROOT}"

if [[ "$CLEAN_BUILD" -eq 1 ]]; then
	echo "==> Cleaning build artifacts..."
	"${SCONS_BIN}" -c platform=linux "target=${TARGET}" "${EXTRA_SCONS_ARGS[@]}"
	rm -f "${REPO_ROOT}"/src/*.os "${REPO_ROOT}"/project/addons/terrain_3d/bin/libterrain.linux.*
fi

echo "==> Building Terrain3D (${TARGET})..."
"${SCONS_BIN}" -j"${JOBS}" platform=linux "target=${TARGET}" "${EXTRA_SCONS_ARGS[@]}"

if [[ "$TARGET" == "template_release" ]]; then
	echo "==> template_release build succeeded."
	if [[ ! -f "${PROJECT_DIR}/addons/terrain_3d/bin/libterrain.linux.debug.x86_64.so" ]]; then
		echo "==> Note: Skipping editor-binary Godot headless tests because no template_debug library is present."
		exit 0
	fi
fi

# Ensure GDExtension metadata is imported so Godot resolves Terrain3D classes headlessly.
if [[ ! -f "${PROJECT_DIR}/.godot/extension_list.cfg" ]]; then
	echo "==> Importing Godot project metadata..."
	timeout 120s "${GODOT_BIN}" --headless --path "${PROJECT_DIR}" --import
	if command -v git >/dev/null 2>&1 && git -C "${REPO_ROOT}" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
		git -C "${REPO_ROOT}" checkout -- project/demo/assets/models/*.glb.import 2>/dev/null || true
	fi
fi

shopt -s nullglob
TEST_FILES=("${TESTS_DIR}"/test_*.gd)
shopt -u nullglob

if [[ ${#TEST_FILES[@]} -eq 0 ]]; then
	echo "ERROR: No test_*.gd files found in ${TESTS_DIR}" >&2
	exit 1
fi

PASS_COUNT=0
FAIL_COUNT=0
log_file=""
trap 'rm -f "${log_file:-}"' EXIT

for test_file in "${TEST_FILES[@]}"; do
	test_name="$(basename "${test_file}")"
	echo "==> Running ${test_name}..."
	log_file="$(mktemp)"
	set +e
	timeout 120s "${GODOT_BIN}" --headless --path "${PROJECT_DIR}" --script "../tests/${test_name}" 2>&1 | tee "${log_file}"
	rc=${PIPESTATUS[0]}
	set -e

	if [[ $rc -ne 0 ]] || grep -qE "SCRIPT ERROR:|Assertion failed:|FAIL:" "${log_file}"; then
		echo "ERROR: Test ${test_name} failed (exit=${rc})" >&2
		rm -f "${log_file}"
		FAIL_COUNT=$((FAIL_COUNT + 1))
	else
		rm -f "${log_file}"
		PASS_COUNT=$((PASS_COUNT + 1))
	fi
done

echo "==> Summary: ${PASS_COUNT} passed, ${FAIL_COUNT} failed"
if [[ $FAIL_COUNT -ne 0 ]]; then
	exit 1
fi
