#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2024-2026 PixeneOS contributors

# Release download URL resolution and paired Custota sidecar generation.

function release_location_for_output() {
  local artifact_name="${1}"

  resolve_release_repository
  if [[ -n "${PIXENEOS_RELEASE_BASE_URL}" ]]; then
    printf '%s/%s' "${PIXENEOS_RELEASE_BASE_URL%/}" "${artifact_name}"
  else
    printf '%s/%s/%s/releases/download/%s/%s'       "${DOMAIN}"       "${PIXENEOS_RELEASE_OWNER}"       "${PIXENEOS_RELEASE_REPOSITORY}"       "${VERSION[GRAPHENEOS]}"       "${artifact_name}"
  fi
}

function generate_custota_variant_sidecars() {
  local ota_path="${1}"
  local metadata_path="${2}"
  local location

  [[ -f "${ota_path}" ]] || {
    echo "Error: missing OTA for Custota sidecars: ${ota_path}" >&2
    return 1
  }
  location="$(release_location_for_output "${ota_path}")" || return 1

  run_executable_tool custota-tool gen-csig     --input "${ota_path}"     --key "${KEYS[OTA]}"     --cert "${KEYS[CERT_OTA]}"     --passphrase-env-var PASSPHRASE_OTA || return 1

  run_executable_tool custota-tool gen-update-info     --file "${metadata_path}"     --location "${location}"
}

function resolve_release_repository() {
  local github_repository="${GITHUB_REPOSITORY:-}"

  if [[ -z "${PIXENEOS_RELEASE_OWNER}" && "${github_repository}" == */* ]]; then
    PIXENEOS_RELEASE_OWNER="${github_repository%%/*}"
  fi

  if [[ -z "${PIXENEOS_RELEASE_REPOSITORY}" && "${github_repository}" == */* ]]; then
    PIXENEOS_RELEASE_REPOSITORY="${github_repository#*/}"
  fi

  PIXENEOS_RELEASE_OWNER="${PIXENEOS_RELEASE_OWNER:-0cwa}"
  PIXENEOS_RELEASE_REPOSITORY="${PIXENEOS_RELEASE_REPOSITORY:-${PROJECT_NAME}}"
}
