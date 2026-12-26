#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2024-2026 PixeneOS contributors

function run_patch_helper_with_diagnostics() {
  local source_ota="${1}"
  shift
  local report_dir="${MODOS_BUILD_DIAGNOSTICS_DIR:-${WORKDIR}/diagnostics}"
  local -a diagnostic_args=(
    --source-ota "${source_ota}"
    --output-ota "${OUTPUTS[PATCHED_OTA]}"
    --report "${report_dir}/build-diagnostics.json"
    --summary "${report_dir}/build-diagnostics.md"
  )
  if [[ "${RESOLVED_ROOT_MODE}" == both ]]; then
    diagnostic_args+=(--output-ota "${OUTPUTS[PATCHED_OTA_MAGISK]}")
  fi
  if [[ "${ADDITIONALS[MSD]}" == true ]]; then
    diagnostic_args+=(--msd-selected)
  fi
  if [[ "${ROM_FAMILY}" == lineageos && "${DEVICE_NAME:-}" == pdx235 && "${ADDITIONALS[MICROG]}" == true ]]; then
    diagnostic_args+=(--bind-microg-report "${OUTPUTS[PATCHED_OTA]}.microg-patch-report.json")
  fi
  # Keep large temporary images on the build filesystem. Resolve WORKDIR
  # separately so a failed lookup cannot put scratch at the filesystem root.
  local build_dir helper_scratch helper_status=0
  build_dir="$(realpath -e -- "${WORKDIR}")" || return 1
  mkdir -p -- "${report_dir}" || return 1
  helper_scratch="$(mktemp -d "${build_dir}/helper-scratch.XXXXXX")" || return 1

  # Keep the pinned helper and signed MSD archive intact. This consumer guard
  # reports source warnings separately and rejects the emulator fallback before
  # postprocessing or publication. The pinned helper's successful verification
  # and fresh patch report are required before binding the pdx235 output hashes.
  TMPDIR="${helper_scratch}" PYTHONDONTWRITEBYTECODE=1 \
    python src/build_diagnostics.py "${diagnostic_args[@]}" -- "$@" || helper_status=$?
  # Leave nonempty directories for the normal WORKDIR cleanup.
  rmdir -- "${helper_scratch}" 2>/dev/null || :
  return "${helper_status}"
}
