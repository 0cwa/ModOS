#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2024-2026 PixeneOS contributors

# ModOS OTA patching orchestration: locked module staging, source publisher and
# preexisting-output guards, care-map runtime invocation, and post-patch checks.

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
