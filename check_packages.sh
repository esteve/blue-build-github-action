#!/usr/bin/env bash
# check_packages.sh - Post-build check: decide whether to push the built image
#
# Usage: check_packages.sh <built_image_ref>
#
# Compares the full package list (with versions) inside the built image against
# the cached package list from the previous build.
#
# Exit codes:
#   0 - packages unchanged, skip push
#   1 - packages changed or error, proceed with push
#
# Cache files:
#   .package-list – sorted newline-separated package list with versions
#
# Cache key strategy: caller is expected to use a key derived from the OS and
# recipe file hash (matching the restore-key pattern used in action.yml).
#
# Note: The base image digest check is handled separately by the workflow via
# check_base_image.sh before the build runs.

set -uo pipefail

BUILT_IMAGE_REF="${1:-}"
PACKAGE_LIST_CACHE=".package-list"

# --- Argument validation ---
if [[ -z "${BUILT_IMAGE_REF}" ]]; then
	echo "Error: built image reference argument is required." >&2
	echo "Usage: check_packages.sh <built_image_ref>" >&2
	exit 1
fi

# ---------------------------------------------------------------------------
# Package list comparison
# ---------------------------------------------------------------------------

# Extract the full, versioned package list from inside the built image.
# Uses only podman and rpm -qa.
get_package_list() {
	local image="${1}"
	local packages=""

	if ! command -v podman &>/dev/null; then
		echo "Error: podman is not available." >&2
		return 1
	fi

	# Use rpm -qa with full version information
	packages="$(
		timeout 120s podman run --rm \
			--pull missing \
			--entrypoint "" \
			"${image}" \
			rpm -qa --queryformat '%{NAME}-%{VERSION}-%{RELEASE}.%{ARCH}\n' 2>/dev/null |
			sort
	)" || return 1

	printf '%s' "${packages}"
}

echo "Extracting package list from ${BUILT_IMAGE_REF} ..."

CURRENT_PACKAGES=""
if ! CURRENT_PACKAGES="$(get_package_list "${BUILT_IMAGE_REF}")"; then
	echo "Warning: Failed to extract package list from '${BUILT_IMAGE_REF}'. Assuming changed." >&2
	exit 1
fi

if [[ -z "${CURRENT_PACKAGES}" ]]; then
	echo "Warning: Could not extract any packages from '${BUILT_IMAGE_REF}'. Assuming changed." >&2
	exit 1
fi

CURRENT_COUNT="$(echo "${CURRENT_PACKAGES}" | wc -l)"
echo "Current package count: ${CURRENT_COUNT}"

# --- Compare with cached package list ---
if [[ ! -f "${PACKAGE_LIST_CACHE}" ]]; then
	echo "No package list cache found (${PACKAGE_LIST_CACHE}). Saving package list."
	printf '%s\n' "${CURRENT_PACKAGES}" >"${PACKAGE_LIST_CACHE}"
	exit 1
fi

CACHED_PACKAGES="$(cat "${PACKAGE_LIST_CACHE}" 2>/dev/null || true)"

if [[ -z "${CACHED_PACKAGES}" ]]; then
	echo "Package list cache is empty. Saving package list."
	printf '%s\n' "${CURRENT_PACKAGES}" >"${PACKAGE_LIST_CACHE}"
	exit 1
fi

CACHED_COUNT="$(echo "${CACHED_PACKAGES}" | wc -l)"
echo "Cached package count: ${CACHED_COUNT}"

if [[ "${CURRENT_PACKAGES}" == "${CACHED_PACKAGES}" ]]; then
	echo "Package list is unchanged. Skipping push."
	exit 0
else
	echo "Package list has changed! Updating cache."
	# Show a diff summary for visibility in CI logs
	echo "--- Removed packages:" >&2
	diff <(echo "${CACHED_PACKAGES}") <(echo "${CURRENT_PACKAGES}") |
		grep '^<' | sed 's/^< /  /' >&2 || true
	echo "--- Added packages:" >&2
	diff <(echo "${CACHED_PACKAGES}") <(echo "${CURRENT_PACKAGES}") |
		grep '^>' | sed 's/^> /  /' >&2 || true
	printf '%s\n' "${CURRENT_PACKAGES}" >"${PACKAGE_LIST_CACHE}"
	exit 1
fi
