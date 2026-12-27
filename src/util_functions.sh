#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2024-2026 PixeneOS contributors

# This script is a part of the main script and is responsible for the utility functions used in the main script.

source src/declarations.sh || return 1
_util_functions_source_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
source "${_util_functions_source_dir}/config_loader.sh" || return 1
source "${_util_functions_source_dir}/source_care_map_policy.sh"
source "${_util_functions_source_dir}/source_ota.sh"
source "${_util_functions_source_dir}/modules/acquisition.sh" || return 1
source "${_util_functions_source_dir}/modules/arguments.sh" || return 1
source "${_util_functions_source_dir}/modules/prepare.sh" || return 1
source "${_util_functions_source_dir}/modules/diagnostics.sh" || return 1
source "${_util_functions_source_dir}/modules/verify.sh" || return 1
source "${_util_functions_source_dir}/ota_variants.sh" || return 1
source "${_util_functions_source_dir}/verify_root_outputs.sh" || return 1
source "${_util_functions_source_dir}/helper_environment.sh" || return 1
source "${_util_functions_source_dir}/release_artifacts.sh" || return 1
source "${_util_functions_source_dir}/patch_ota.sh" || return 1
unset _util_functions_source_dir
source src/exchange.sh
source src/fetcher.sh || return 1
source src/verifier.sh || return 1
source src/debug_module_setup.sh
source src/rom_profiles.sh

# Function to create and make the release called by main script
function create_and_make_release() {
  if [[ ! -d $WORKDIR ]]; then
    echo -e "Error: $WORKDIR is non-existent. Downloading the tools..."

    # Check for requirements and download them accordingly
    check_and_download_dependencies
  fi

  # Reject a stale or unexpected helper checkout before downloading a large OTA.
  helper_repository_preflight || return 1

  # Calls the download_ota function to download the OTA if not found
  download_ota || return 1
  # Calls the create_ota function to create the OTA
  create_ota
}

function create_ota() {
  [[ "${CLEANUP}" != 'true' ]] && trap cleanup EXIT ERR

  # Generate output file names
  generate_ota_info || return 1
  # Set up the native helper contract and install its Python dependencies in
  # the work directory, outside the pristine helper source checkout.
  env_setup || return 1
  # Check the native extension and release URL options before touching the OTA.
  helper_contract_preflight || return 1
  # Patch OTA with avbroot and afsr by leveraging my-avbroot-setup
  patch_ota
}

# Function to cleanup the temporary files and unset the keys when not in interactive mode
function cleanup() {
  if [[ "${CLEANUP}" != 'true' ]]; then
    echo -e "Cleanup is disabled. Exiting...\n"
    return
  fi

  echo "Cleaning up..."
  rm -rf "${WORKDIR}"
  unset "${KEYS[@]}"
  echo "Cleanup complete."
}

# Generate the AVB and OTA signing keys.
# Has to be called manually.
function generate_keys() {
  # Keep locally generated signing material in the ignored .keys directory unless
  # the caller explicitly set custom KEYS paths before sourcing this file.
  if [[ "${KEYS[AVB]}" == "avb.key" ]]; then
    KEYS[AVB]=".keys/avb.key"
  fi
  if [[ "${KEYS[OTA]}" == "ota.key" ]]; then
    KEYS[OTA]=".keys/ota.key"
  fi
  if [[ "${KEYS[CERT_OTA]}" == "ota.crt" ]]; then
    KEYS[CERT_OTA]=".keys/ota.crt"
  fi
  if [[ "${KEYS[PKMD]}" == "avb_pkmd.bin" ]]; then
    KEYS[PKMD]=".keys/avb_pkmd.bin"
  fi

  mkdir -p \
    "$(dirname "${KEYS[AVB]}")" \
    "$(dirname "${KEYS[OTA]}")" \
    "$(dirname "${KEYS[CERT_OTA]}")" \
    "$(dirname "${KEYS[PKMD]}")"

  # Generate the AVB and OTA signing keys
  run_executable_tool avbroot key generate-key -o "${KEYS[AVB]}" || return 1
  run_executable_tool avbroot key generate-key -o "${KEYS[OTA]}" || return 1

  # Convert the public key portion of the AVB signing key to the AVB public key metadata format
  # This is the format that the bootloader requires when setting the custom root of trust
  run_executable_tool avbroot key encode-avb \
    -k "${KEYS[AVB]}" -o "${KEYS[PKMD]}" || return 1

  # Generate a self-signed certificate for the OTA signing key
  # This is used by recovery to verify OTA updates when sideloading
  run_executable_tool avbroot key generate-cert \
    -k "${KEYS[OTA]}" -o "${KEYS[CERT_OTA]}" || return 1

  # Convert the keys to base64 which can be used in CI/CD pipeline environment
  base64_encode
}

# Function to patch the OTA with the AVB and OTA keys
# Leverages `my-avbroot-setup` to patch the OTA
# This function does a lot of things before patching the OTA
function patch_ota() {
  apply_rom_module_policy || return 1
  resolve_root_mode || return 1

  if [[ -z "${ROM_PROFILE[PROVIDER]:-}" ]]; then
    resolve_rom_profile || return 1
  fi

  local source_ota="${WORKDIR}/${GRAPHENEOS[OTA_TARGET]}.zip"
  if [[ "${ROM_FAMILY}" == 'grapheneos' ]] && locked_catalog_requested; then
    patch_authenticated_grapheneos_source "${source_ota}"
  else
    patch_ota_with_source "${source_ota}" "${WORKDIR}/extracted/avb_pkmd.bin" \
      "${WORKDIR}/extracted/ota/META-INF/com/android/otacert"
  fi
}

# Extract the OTA's embedded verification certificate and root vbmeta AVB
# public key. Use avbroot's structured extractor: the old "avb info | sed"
# pipeline also matched chained-partition public_key fields, concatenating
# multiple independent keys into one invalid AVB key file.
function extract_official_keys() {
  local ota_zip="${WORKDIR}/${GRAPHENEOS[OTA_TARGET]}.zip"
  local public_key="${WORKDIR}/extracted/avb_pkmd.bin"

  mkdir -p -- "${WORKDIR}/extracted" "${WORKDIR}/extracted/extracts" || return 1
  rm -f -- "${public_key}" || return 1

  # avbroot's structured extractor returns only the root vbmeta header's key;
  # chained descriptors are never included. Retain the existing --all image
  # extraction for compatibility with downstream consumers.
  run_executable_tool avbroot ota extract \
    --input "${ota_zip}" \
    --directory "${WORKDIR}/extracted/extracts" \
    --all \
    --public-key-avb "${public_key}" || return 1

  if [[ ! -s "${public_key}" ]]; then
    echo "Error: the source OTA has no root vbmeta AVB public key; refusing to patch without verification." >&2
    return 1
  fi

  # Preserve the existing OTA certificate extraction path. The helper uses
  # this certificate to validate the source OTA and recovery consistency.
  unzip "${ota_zip}" -d "${WORKDIR}/extracted/ota" || return 1
}

function dirty_suffix() {
  if [[ -n "$(git status --porcelain --untracked-files=no)" ]]; then
    echo "-dirty"
  else
    echo ""
  fi
}

# Function to make directories
function make_directories() {
  mkdir -p \
    "${WORKDIR}" \
    "${WORKDIR}/.keys" \
    "${WORKDIR}/extracted/extracts" \
    "${WORKDIR}/extracted/ota" \
    "${WORKDIR}/modules" \
    "${WORKDIR}/signatures" \
    "${WORKDIR}/tools"
  chmod 0700 -- "${WORKDIR}" "${WORKDIR}/.keys" "${WORKDIR}/tools"
}

function help() {
  cat <<EOF
Usage: source src/<file>.sh [functions] [arguments]
functions:
  - url_constructor        Run the URL Constructor function
    - arguments            Supported tool name.
                           Check 'supported_tools' for more info
  - generate_keys          Generate keys
  - help                   Show this help message
  - check_toml_env         Check TOML environment
  - supported_tools        List supported tools
EOF
}
