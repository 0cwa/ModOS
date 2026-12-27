#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 PixeneOS contributors

# Shared build inputs for fingerprinting, adapter preparation and OTA checks.
_MODOS_LOCKED_INPUTS_SCRIPT="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)/locked_inputs.sh" || return 1

function _locked_input_digest() {
  local input_path="${1}"

  if ! declare -F verify_checked_in_locked_input >/dev/null; then
    source "${_MODOS_LOCKED_INPUTS_SCRIPT}" || return 1
  fi
  verify_checked_in_locked_input "${input_path}" || return 1
  local digest
  digest="$(sha256sum -- "${input_path}")" || return 1
  digest="${digest%% *}"
  [[ "${digest}" =~ ^[0-9a-f]{64}$ ]] || return 1
  printf '%s\n' "${digest}"
}

function _resolve_boot_animation_payloads() {
  local repository_root
  repository_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)" || return 1

  BOOT_ANIMATION_LIGHT_PAYLOAD="${repository_root}/custom/boot-animation/bootanimation.zip"
  BOOT_ANIMATION_DARK_PAYLOAD="${repository_root}/custom/boot-animation/bootanimation-dark.zip"

  if [[ ! -e "${BOOT_ANIMATION_LIGHT_PAYLOAD}" && ! -L "${BOOT_ANIMATION_LIGHT_PAYLOAD}" ]]; then
    BOOT_ANIMATION_LIGHT_PAYLOAD=''
  fi
  if [[ ! -e "${BOOT_ANIMATION_DARK_PAYLOAD}" && ! -L "${BOOT_ANIMATION_DARK_PAYLOAD}" ]]; then
    BOOT_ANIMATION_DARK_PAYLOAD=''
  fi
  if [[ -z "${BOOT_ANIMATION_LIGHT_PAYLOAD}" && -z "${BOOT_ANIMATION_DARK_PAYLOAD}" ]]; then
    echo "Error: enabled boot animation requires bootanimation.zip or bootanimation-dark.zip." >&2
    return 1
  fi

  BOOT_ANIMATION_LIGHT_PAYLOAD="${BOOT_ANIMATION_LIGHT_PAYLOAD:-${BOOT_ANIMATION_DARK_PAYLOAD}}"
  BOOT_ANIMATION_DARK_PAYLOAD="${BOOT_ANIMATION_DARK_PAYLOAD:-${BOOT_ANIMATION_LIGHT_PAYLOAD}}"
}

# The Companion signer certificate is a public build input, never a key.
# MICROG_COMPANION_CERT overrides the default location.
function _microg_companion_cert_path() {
  local repository_root cert_path
  repository_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)" || return 1
  cert_path="${MICROG_COMPANION_CERT:-${repository_root}/custom/microg-companion-signer/cert.pem}"
  if [[ ! -f "${cert_path}" || -L "${cert_path}" ]]; then
    echo "Error: the microG Companion signer patch requires a certificate at ${cert_path}." >&2
    return 1
  fi
  printf '%s\n' "${cert_path}"
}

function _boot_animation_payload_path() {
  _resolve_boot_animation_payloads || return 1
  printf '%s\n' "${BOOT_ANIMATION_LIGHT_PAYLOAD}"
}

# The device-specific MSD adapter shares the upstream signed ZIP route.
function module_extension_requested() {
  local flag
  if pdx235_msd_requested; then return 0; fi
  for flag in "${MODOS_EXTENSIONS[@]}"; do
    if [[ "${ADDITIONALS[$flag]:-false}" == true ]]; then return 0; fi
  done
  return 1
}
