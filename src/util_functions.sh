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
unset _util_functions_source_dir
source src/exchange.sh
source src/fetcher.sh
source src/verifier.sh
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

function patch_ota_with_source() {
  if [[ "${INTERACTIVE_MODE}" != 'true' ]]; then
    base64_decode || return 1
  fi

  # Set the paths
  local source_ota="${1}" source_avb_key="${2}" source_ota_cert="${3}" source_digest="${4:-}"
  local pkmd="${KEYS[PKMD]}"
  local magisk_path="${WORKDIR}/modules/magisk.apk"
  local my_avbroot_setup="${WORKDIR}/tools/my-avbroot-setup"
  local -a locked_module_args=()

  # Activate the virtual environment
  if [ -z "${VIRTUAL_ENV:-}" ]; then
    enable_venv "${my_avbroot_setup}" || return 1
  fi

  # Catalog and legacy extension modules are prepared against one reviewed
  # helper extension. Locked artifacts are resolved and verified before OTA
  # contents are unpacked.
  prepare_adapter_extension "${my_avbroot_setup}" || return 1
  if locked_catalog_requested; then
    prepare_locked_catalog_modules locked_module_args "${my_avbroot_setup}" || return 1
  fi

  # Builds without a preauthenticated source retain the existing extraction path.
  if [[ -z "${source_digest}" ]] &&
    [[ ! -e "${source_avb_key}" || ! -e "${source_ota_cert}" ]]; then
    echo "Extracting official keys..."
    extract_official_keys || return 1
  fi

  # The normal strict verifier receives a certificate extracted from the OTA.
  # For pdx235, independently match that certificate to the pinned LineageOS
  # publisher and to this exact downloaded source ZIP, whether or not any
  # source care-map exception is requested. The helper subsequently performs
  # full OTA signature and payload/AVB verification with that certificate.
  source_care_map_require_lineageos_pdx235_publisher \
    "${ROM_FAMILY}" "${DEVICE_NAME:-}" "${source_ota}" \
    "${source_ota_cert}" || return 1

  # Do not take the historical "output already exists" success path for this
  # affected device: it skips both helper cryptographic and care-map postflight.
  # Fail closed on pre-existing rootless/Magisk bytes or sidecars. A future
  # independently reviewed implementation may replace this with mandatory
  # fresh verification of *every* signed output, including the secondary.
  local secondary_ota=''
  if [[ "${RESOLVED_ROOT_MODE}" == 'both' ]]; then
    secondary_ota="${OUTPUTS[PATCHED_OTA_MAGISK]}"
  fi
  reject_pdx235_preexisting_outputs \
    "${ROM_FAMILY}" "${DEVICE_NAME:-}" "${RESOLVED_ROOT_MODE}" \
    "${OUTPUTS[PATCHED_OTA]}" "${secondary_ota}" || return 1

  if [[ -e "${OUTPUTS[PATCHED_OTA]}" || -L "${OUTPUTS[PATCHED_OTA]}" ||
    ( -n "${secondary_ota}" && ( -e "${secondary_ota}" || -L "${secondary_ota}" ) ) ]]; then
    # The helper may have written outputs before a diagnostic failure. Reusing
    # those files would bypass the guard on the next attempt. Release preflight
    # can still reuse an independently matched published selection; local bytes
    # need a fresh build, not an existence-only success path.
    echo 'Error: requested OTA output already exists locally; move it aside before a fresh verified build.' >&2
    return 1
  else
    echo -e "Patching OTA..."
    local args=()
    local tool_runner_prefix
    # Use the guarded source-built verifier for current LineageOS 24.0
    # nightlies, not only the frozen 23.2 development fixture. Publication
    # scope remains an independent earlier policy check.
    local runtime_care_map_active=false
    if is_care_map_development_profile ||
      pdx235_guarded_runtime_care_map_required; then
      runtime_care_map_active=true
      if is_care_map_development_profile; then
        activate_development_profile || return 1
      fi
      args+=("--runtime-care-map")
    else
      tool_runner_prefix="$(executable_tool_runner_prefix_json)" || return 1
      args+=("--tool-runner-prefix-json" "${tool_runner_prefix}")
    fi

    # OTA input and output
    args+=("--input" "${source_ota}")
    args+=("--output" "${OUTPUTS[PATCHED_OTA]}")

    # The helper retains its own source and output verification.
    args+=("--verify-public-key-avb" "${source_avb_key}")
    args+=("--verify-cert-ota" "${source_ota_cert}")

    # Never enable the exception just because this is LineageOS/pdx235.
    # The October 9 source publisher and filesystem fingerprints have been
    # authenticated, but corrected output/runtime verification remains
    # unresolved; the checked-in pin is intentionally empty (strict default).
    # If a source is ever independently reviewed and pinned, also require the
    # exact source bytes, release filename, device and avbroot version.
    if [[ -n "${_SOURCE_CARE_MAP_PDX235_20261009_SHA256}" &&
      "${ROM_FAMILY}" == 'lineageos' && "${DEVICE_NAME:-}" == 'pdx235' ]]; then
      local active_avbroot_version
      if active_avbroot_version="$(run_executable_tool avbroot --version)" &&
        source_care_map_exception_allowed \
          "${ROM_FAMILY}" "${DEVICE_NAME}" "${GRAPHENEOS[OTA_TARGET]}" \
          "${source_ota}" "${active_avbroot_version}" \
          "${source_ota_cert}"; then
        args+=("--allow-source-care-map-mismatch")
      fi
    fi

    # PixeneOS decoded keys and certificates
    args+=("--sign-key-avb" "${KEYS[AVB]}")
    args+=("--sign-key-ota" "${KEYS[OTA]}")
    args+=("--sign-cert-ota" "${KEYS[CERT_OTA]}")

    # Passphrases for AVB and OTA keys
    args+=("--pass-avb-env-var" "PASSPHRASE_AVB")
    args+=("--pass-ota-env-var" "PASSPHRASE_OTA")

    rm -rf -- "${WORKDIR}/extracted/extracts/" || return 1

    # Modules and their signatures
    prepare_enabled_adapters "${my_avbroot_setup}" || return 1
    append_enabled_module_arguments args || return 1
    [[ -z "${ADAPTER_EXTENSION_PATH:-}" ]] ||
      args+=(--adapter-extension "${ADAPTER_EXTENSION_PATH}")
    args+=("${locked_module_args[@]}")

    if [[ "${ROM_PROFILE[CLEAR_VBMETA_FLAGS]}" == 'true' ]]; then
      args+=("--patch-arg=--clear-vbmeta-flags")
    fi

    # Add debug module if unauthorized ADB is enabled
    if [[ "${ADDITIONALS[DEBUG]}" == 'true' ]]; then
        echo -e "Unauthorized ADB is enabled. Setting up debug module...\n"
        setup_debug_module || return 1
        args+=("--module-debug" "${WORKDIR}/modules/dummy.zip")
        args+=("--module-debug-sig" "${WORKDIR}/modules/dummy.zip.sig")
    else
        echo -e "Unauthorized ADB is not enabled. Skipping debug module setup...\n"
    fi

    if [[ "${ADDITIONALS[MAS_COMPATIBLE_SEPOLICY]}" == 'true' ]]; then
      echo -e "Compatible SEPolicy Flag is enabled.  Adding patch argument to setup script...\n"
      args+=("--compatible-sepolicy")
    else
      echo -e "Compatible SEPolicy Flag is NOT enabled. Continuing...\n"
    fi

    append_root_variant_arguments args "${magisk_path}" || return 1

    local release_url
    release_url="$(release_location_for_output "${OUTPUTS[PATCHED_OTA]}")" || return 1
    local -a helper_command=(python "${my_avbroot_setup}/patch.py")
    if [[ "${runtime_care_map_active}" == true ]]; then
      local repository_root build_parent
      repository_root="$(git rev-parse --show-toplevel)" || return 1
      build_parent="$(mktemp -d "${WORKDIR}/care-map-source-build.XXXXXX")" || return 1
      helper_command=(python "${my_avbroot_setup}/tools/care-map/build_and_run.py" \
        --modos-repo "${repository_root}" \
        --bootstrap-workdir "$(realpath -- "${WORKDIR}")" \
        --build-workdir "$(realpath -- "${build_parent}")/build" \
        --)
    fi
    if [[ -n "${source_digest}" ]]; then
      require_source_ota_digest "${source_ota}" "${source_digest}" || return 1
    fi
    run_patch_helper_with_diagnostics "${source_ota}" "${helper_command[@]}" \
      --release-url "${release_url}" "${args[@]}" || return "$?"

    # A Magisk label is publication metadata, not proof of a working runtime
    # root environment. Static CI can verify the Magisk boot patch and paired
    # output separation, but /data/adb/magisk is provisioned on-device by
    # Magisk's additional-setup/environment-fix flow.
    verify_requested_root_outputs || return 1
    verify_requested_module_outputs || return 1

    if [[ "${RESOLVED_ROOT_MODE}" == 'both' ]]; then
      generate_custota_variant_sidecars \
        "${OUTPUTS[PATCHED_OTA_ROOTLESS]}" "${OUTPUTS[OTA_METADATA_ROOTLESS]}" || return 1
      generate_custota_variant_sidecars \
        "${OUTPUTS[PATCHED_OTA_MAGISK]}" "${OUTPUTS[OTA_METADATA_MAGISK]}" || return 1
    fi
  fi

  # Deactivate the virtual environment after patching the OTA
  deactivate
}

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
