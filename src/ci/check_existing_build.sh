#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2024-2026 PixeneOS contributors

# Decide whether the release workflow needs to build. A successful skip is
# allowed only for one unambiguous, variant-aware asset triplet:
#
#   <artifact>.zip
#   <artifact>.zip.csig
#   <artifact>.zip.selection.json
#
# The selection metadata is the authority for the artifact identity. API,
# JSON, metadata, or asset-shape uncertainty never becomes a skip decision.
#
# Reads from the environment:
#   DEVICE_NAME         Device code name
#   GRAPHENEOS_VERSION  GrapheneOS version to release
#   REPOSITORY          GitHub repository as owner/name
#   ROM_FAMILY          ROM family expected in selection metadata
#   OUTPUT_SCOPE        Output scope expected in selection metadata
#   ROOT                "true" builds the magisk flavor, anything else rootless
#   DEBUG               "true" adds the debug-adb filename suffix
#   MAGISK_VERSION      Magisk version used in rooted output filenames
#   EXPECTED_VARIANT    Canonical module-selection SHA-256 identity
#   FORCE_UPDATE        "true" bypasses an existing-asset skip
#
# Writes FORCE_REBUILD=true to GITHUB_ENV when FORCE_UPDATE requests a build.

set -o nounset -o pipefail -o errexit

_check_existing_ci_dir="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
source "${_check_existing_ci_dir}/release_selection_match.sh"

die() {
  echo "::error::$*" >&2
  return 1
}

write_output() {
  local value="${1}"

  if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    printf 'should_build=%s\n' "${value}" >>"${GITHUB_OUTPUT}"
  fi
}

write_force_rebuild() {
  if [[ -n "${GITHUB_ENV:-}" ]]; then
    printf 'FORCE_REBUILD=true\n' >>"${GITHUB_ENV}"
  fi
}

continue_with_build() {
  local reason="${1}"

  echo "${reason} Proceeding with build."
  if [[ "${FORCE_UPDATE:-false}" == 'true' ]]; then
    write_force_rebuild
  fi
  write_output true
  exit 0
}

[[ -n "${DEVICE_NAME:-}" ]] || die "DEVICE_NAME is required"
[[ -n "${GRAPHENEOS_VERSION:-}" ]] || die "GRAPHENEOS_VERSION is required"
[[ "${DEVICE_NAME}" =~ ^[a-z0-9_]+$ ]] ||
  die "DEVICE_NAME must contain only lowercase letters, digits, and underscores"
[[ "${GRAPHENEOS_VERSION}" =~ ^[A-Za-z0-9._-]+$ ]] ||
  die "GRAPHENEOS_VERSION contains unsupported characters"

repository="${REPOSITORY:-}"
[[ "${repository}" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] ||
  die "REPOSITORY must be an owner/name pair"

rom_family="${ROM_FAMILY:-}"
output_scope="${OUTPUT_SCOPE:-}"
if [[ -z "${rom_family}" || -z "${output_scope}" ||
  "${rom_family}" == *$'\n'* || "${rom_family}" == *$'\r'* ||
  "${output_scope}" == *$'\n'* || "${output_scope}" == *$'\r'* ]]; then
  continue_with_build "Selection metadata context is unresolved."
fi
[[ "${rom_family}" =~ ^[a-z0-9_-]+$ ]] ||
  continue_with_build "Selection ROM family is invalid."
[[ "${output_scope}" =~ ^[a-z0-9_-]+$ ]] ||
  continue_with_build "Selection output scope is invalid."

root="${ROOT:-false}"
debug="${DEBUG:-false}"
case "${root}" in
  true|false) ;;
  *) continue_with_build "Root selection is unresolved." ;;
esac
case "${debug}" in
  true|false) ;;
  *) continue_with_build "Debug selection is unresolved." ;;
esac

expected_variant="${EXPECTED_VARIANT:-}"
if [[ ! "${expected_variant}" =~ ^[0-9a-f]{64}$ ]]; then
  continue_with_build "Expected selection identity is unresolved."
fi

# For pdx235's OTA preflight a module fingerprint alone is insufficient:
# the source ZIP could have changed under the same date, or the ModOS build
# logic could have changed while the module selection stayed constant.
# Historical selection files without these fields always trigger rebuilding.
source_sha="${SOURCE_OTA_SHA256:-}"
source_target="${SOURCE_OTA_TARGET:-}"
build_commit="${BUILD_COMMIT:-}"
if [[ "${rom_family}" == lineageos && "${DEVICE_NAME}" == pdx235 ]]; then
  if [[ ! "${source_sha}" =~ ^[0-9a-f]{64}$ ||
        ! "${source_target}" =~ ^lineage-24[.]0-[0-9]{8}-nightly-pdx235-signed$ ||
        ! "${build_commit}" =~ ^[0-9a-f]{40}$ ]]; then
    continue_with_build "Source or exact ModOS build identity is not provable."
  fi
fi

if [[ "${root}" == 'true' ]]; then
  magisk_version="${MAGISK_VERSION:-}"
  [[ "${magisk_version}" =~ ^[A-Za-z0-9._-]+$ ]] ||
    continue_with_build "Magisk version for the rooted filename is unresolved."
  expected_flavor="magisk-${magisk_version}"
else
  expected_flavor='rootless'
fi
debug_suffix=''
[[ "${debug}" == 'true' ]] && debug_suffix='-debug-adb'

if ! git show-ref --tags --verify --quiet "refs/tags/${GRAPHENEOS_VERSION}"; then
  echo "Tag ${GRAPHENEOS_VERSION} does not exist. Proceeding with build."
  if [[ "${FORCE_UPDATE:-false}" == 'true' ]]; then
    write_force_rebuild
  fi
  write_output true
  exit 0
fi

echo "Tag ${GRAPHENEOS_VERSION} exists. Checking the expected ${expected_flavor} variant."
response_file="$(mktemp)"
trap 'rm -f -- "${response_file}"' EXIT

fetch_and_validate_release_assets "${repository}" "${GRAPHENEOS_VERSION}" "${response_file}"

artifact_prefix="${DEVICE_NAME}-${GRAPHENEOS_VERSION}-${expected_flavor}${debug_suffix}-${expected_variant}-"
matching_artifact=''
matching_metadata=''
find_matching_release_triplet \
  "${response_file}" \
  "${repository}" \
  "${DEVICE_NAME}" \
  "${GRAPHENEOS_VERSION}" \
  "${rom_family}" \
  "${output_scope}" \
  "${expected_variant}" \
  "${artifact_prefix}" \
  "${source_sha}" \
  "${source_target}" \
  "${build_commit}"

if [[ "${FORCE_UPDATE:-false}" == 'true' ]]; then
  echo "Existing matching assets found, but FORCE_UPDATE is enabled. Proceeding with build."
  write_force_rebuild
  write_output true
  exit 0
fi

echo "${matching_artifact}, its signature, and ${matching_metadata} already exist. Skipping build."
write_output false
exit 0
