#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2024-2026 PixeneOS contributors

# Resolve output flavors, names and the matching helper arguments.
function resolve_root_mode() {
  local requested="${ROOT_MODE:-}"

  if [[ -z "${requested}" ]]; then
    case "${ADDITIONALS[ROOT]}" in
      true) requested='magisk' ;;
      false) requested='rootless' ;;
      *)
        echo "Error: legacy ROOT selection must be true or false." >&2
        return 1
        ;;
    esac
  fi

  case "${requested}" in
    rootless|magisk|both) ;;
    *)
      echo "Error: ROOT_MODE must be rootless, magisk, or both." >&2
      return 1
      ;;
  esac

  if [[ "${requested}" == 'magisk' || "${requested}" == 'both' ]]; then
    if [[ -z "${MAGISK[PREINIT]}" ]]; then
      echo "Error: Magisk root modes require MAGISK_PREINIT." >&2
      return 1
    fi
  fi

  RESOLVED_ROOT_MODE="${requested}"
  export RESOLVED_ROOT_MODE
}

function root_mode_includes_magisk() {
  resolve_root_mode >/dev/null || return 1
  [[ "${RESOLVED_ROOT_MODE}" == 'magisk' || "${RESOLVED_ROOT_MODE}" == 'both' ]]
}

function _generate_ota_variant_info() {
  local variant="${1}"
  local original_root="${ADDITIONALS[ROOT]}"
  local flavor debug_suffix=''

  case "${variant}" in
    rootless)
      ADDITIONALS[ROOT]=false
      flavor='rootless'
      ;;
    magisk)
      ADDITIONALS[ROOT]=true
      flavor="magisk-${VERSION[MAGISK]}"
      ;;
    *)
      echo "Error: unsupported concrete root variant: ${variant}" >&2
      return 1
      ;;
  esac

  if [[ "${ADDITIONALS[DEBUG]}" == 'true' ]]; then
    debug_suffix='-debug-adb'
  fi

  if ! module_selection_fingerprint >/dev/null; then
    ADDITIONALS[ROOT]="${original_root}"
    return 1
  fi

  VARIANT_SELECTION_FINGERPRINT="${MODULE_SELECTION_FINGERPRINT}"
  VARIANT_PATCHED_OTA="${DEVICE_NAME}-${VERSION[GRAPHENEOS]}-${flavor}${debug_suffix}-${VARIANT_SELECTION_FINGERPRINT}-$(git rev-parse --short HEAD)$(dirty_suffix).zip"
  ADDITIONALS[ROOT]="${original_root}"
}

function generate_ota_info() {
  validate_device_name || return 1
  resolve_root_mode || return 1

  OUTPUTS[PATCHED_OTA_ROOTLESS]=''
  OUTPUTS[PATCHED_OTA_MAGISK]=''
  OUTPUTS[OTA_METADATA_ROOTLESS]=''
  OUTPUTS[OTA_METADATA_MAGISK]=''
  MODULE_SELECTION_FINGERPRINT_ROOTLESS=''
  MODULE_SELECTION_FINGERPRINT_MAGISK=''

  case "${RESOLVED_ROOT_MODE}" in
    rootless)
      _generate_ota_variant_info rootless || return 1
      OUTPUTS[PATCHED_OTA]="${VARIANT_PATCHED_OTA}"
      OUTPUTS[PATCHED_OTA_ROOTLESS]="${VARIANT_PATCHED_OTA}"
      MODULE_SELECTION_FINGERPRINT="${VARIANT_SELECTION_FINGERPRINT}"
      MODULE_SELECTION_FINGERPRINT_ROOTLESS="${VARIANT_SELECTION_FINGERPRINT}"
      ;;
    magisk)
      _generate_ota_variant_info magisk || return 1
      OUTPUTS[PATCHED_OTA]="${VARIANT_PATCHED_OTA}"
      OUTPUTS[PATCHED_OTA_MAGISK]="${VARIANT_PATCHED_OTA}"
      MODULE_SELECTION_FINGERPRINT="${VARIANT_SELECTION_FINGERPRINT}"
      MODULE_SELECTION_FINGERPRINT_MAGISK="${VARIANT_SELECTION_FINGERPRINT}"
      ;;
    both)
      _generate_ota_variant_info rootless || return 1
      OUTPUTS[PATCHED_OTA]="${VARIANT_PATCHED_OTA}"
      OUTPUTS[PATCHED_OTA_ROOTLESS]="${VARIANT_PATCHED_OTA}"
      MODULE_SELECTION_FINGERPRINT="${VARIANT_SELECTION_FINGERPRINT}"
      MODULE_SELECTION_FINGERPRINT_ROOTLESS="${VARIANT_SELECTION_FINGERPRINT}"

      _generate_ota_variant_info magisk || return 1
      OUTPUTS[PATCHED_OTA_MAGISK]="${VARIANT_PATCHED_OTA}"
      MODULE_SELECTION_FINGERPRINT_MAGISK="${VARIANT_SELECTION_FINGERPRINT}"

      # Keep the legacy singular values bound to the primary/rootless output.
      MODULE_SELECTION_FINGERPRINT="${MODULE_SELECTION_FINGERPRINT_ROOTLESS}"
      OUTPUTS[OTA_METADATA_ROOTLESS]="${DEVICE_NAME}-rootless.json"
      OUTPUTS[OTA_METADATA_MAGISK]="${DEVICE_NAME}-magisk.json"
      ;;
  esac
}

function append_root_variant_arguments() {
  local -n variant_args="$1"
  local magisk_path="$2"
  # Root selection is the only part of the helper patch plan that differs
  # between the two outputs. ROOT_MODE=both keeps rootless as the primary
  # output and asks the helper for a Magisk secondary output from the exact
  # same prepared replacement images.
  case "${RESOLVED_ROOT_MODE}" in
    magisk)
      echo -e "Magisk is enabled. Modifying the setup script...\n"
      variant_args+=("--patch-arg=--magisk" "--patch-arg" "${magisk_path}")
      variant_args+=("--patch-arg=--magisk-preinit-device" "--patch-arg" "${MAGISK[PREINIT]}")
      ;;
    rootless)
      variant_args+=("--patch-arg=--rootless")
      echo -e "Magisk is not enabled. Continuing rootless...\n"
      ;;
    both)
      variant_args+=("--patch-arg=--rootless")
      variant_args+=("--skip-custota-tool")
      variant_args+=("--secondary-output" "${OUTPUTS[PATCHED_OTA_MAGISK]}")
      variant_args+=("--secondary-patch-arg=--magisk")
      variant_args+=("--secondary-patch-arg" "${magisk_path}")
      variant_args+=("--secondary-patch-arg=--magisk-preinit-device")
      variant_args+=("--secondary-patch-arg" "${MAGISK[PREINIT]}")
      # LineageOS vbmeta commonly ships with verification-disabled flags.
      # The rootless plan already clears them; the Magisk secondary plan
      # must receive the same profile-wide requirement independently.
      if [[ "${ROM_PROFILE[CLEAR_VBMETA_FLAGS]}" == 'true' ]]; then
        variant_args+=("--secondary-patch-arg=--clear-vbmeta-flags")
      fi
      ;;
    *) return 1 ;;
  esac
}
