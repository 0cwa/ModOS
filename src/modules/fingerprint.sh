#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 PixeneOS contributors

# Populate selection fields. The canonical serialization lives in ci/selection_variant.sh.
function _boot_animation_payload_digest() {
  local light_digest dark_digest
  _resolve_boot_animation_payloads || return 1
  light_digest="$(python3 src/boot_animation.py digest "${BOOT_ANIMATION_LIGHT_PAYLOAD}")" || return 1
  dark_digest="$(python3 src/boot_animation.py digest "${BOOT_ANIMATION_DARK_PAYLOAD}")" || return 1
  printf 'light=%s\ndark=%s\n' "${light_digest}" "${dark_digest}" |
    sha256sum | awk '{print $1}'
}

function module_selection_fingerprint() {
  local executable_tools_lock_digest
  local build_diagnostics_digest
  local magisk_preinit="disabled"
  local magisk_repository="disabled"
  local magisk_version="disabled"
  local magisk_apk_sha256="disabled"
  local boot_animation_digest="disabled"
  local shizuku_lock_digest="disabled"
  local shizuku_adapter_digest="disabled"
  local shizuku_root_mode="disabled"
  local snatchlock_lock_digest="disabled"
  local snatchlock_adapter_digest="disabled"
  local exfatprogs_fsck_lock_digest="disabled"
  local exfatprogs_fsck_adapter_digest="disabled"
  local exfatprogs_fsck_payload_digest="disabled"
  local exfatprogs_fsck_provenance_digest="disabled"
  local fsck_sysfs_sepolicy_adapter_digest="disabled"
  local msd_pdx235_policy_digest="disabled"
  local pdx235_msd_enabled="false"
  local microg_spoof_patch_adapter_digest="disabled"
  local microg_spoof_patch_cert_digest="disabled"
  local microg_spoof_patch_cert_path=""
  local adapter_extension_digest="disabled"
  local entry flag field module

  resolve_rom_profile || return 1
  enforce_output_policy "${OUTPUT_SCOPE}" || return 1
  if pdx235_msd_requested; then
    pdx235_msd_enabled=true
  fi

  _require_profile_boolean ADDITIONALS_ROOT "${ADDITIONALS[ROOT]}" || return 1
  _require_profile_boolean ADDITIONALS_DEBUG "${ADDITIONALS[DEBUG]}" || return 1
  for entry in "${MODOS_FIELDS[@]}"; do
    flag="${entry%%:*}"
    _require_profile_boolean "ADDITIONALS_${flag}" "${ADDITIONALS[$flag]}" || return 1
  done

  executable_tools_lock_digest="$(_locked_input_digest locks/executable-tools-v1.json)" || {
    echo "Error: the executable-tools lock is not clean and checked in." >&2
    return 1
  }
  build_diagnostics_digest="$(_locked_input_digest src/build_diagnostics.py)" || {
    echo "Error: the build diagnostic guard is not clean and checked in." >&2
    return 1
  }

  if [[ "${ADDITIONALS[SHIZUKU]}" == 'true' ]]; then
    # Shizuku uses the same init-managed shell service in every OTA flavor.
    shizuku_root_mode="rootless"
    local shizuku_lock
    shizuku_lock="$(shizuku_provider_lock)" || return 1
    shizuku_lock_digest="$(_locked_input_digest "${shizuku_lock}")" || {
      echo "Error: the Shizuku lock is not clean and checked in." >&2
      return 1
    }
    shizuku_adapter_digest="$(_locked_input_digest src/shizuku.py)" || {
      echo "Error: the Shizuku adapter is not clean and checked in." >&2
      return 1
    }
  fi

  if [[ "${ADDITIONALS[SNATCHLOCK]:-false}" == 'true' ]]; then
    snatchlock_lock_digest="$(_locked_input_digest locks/snatchlock-build-47.json)" || {
      echo "Error: the SnatchLock lock is not clean and checked in." >&2
      return 1
    }
    snatchlock_adapter_digest="$(_locked_input_digest src/snatchlock.py)" || {
      echo "Error: the SnatchLock adapter is not clean and checked in." >&2
      return 1
    }
  fi

  if [[ "${ADDITIONALS[EXFATPROGS_FSCK]}" == 'true' ]]; then
    require_exfatprogs_profile || return 1
    exfatprogs_fsck_lock_digest="$(_locked_input_digest locks/exfatprogs-termux.json)" || {
      echo "Error: the exfatprogs package lock is not clean and checked in." >&2
      return 1
    }
    exfatprogs_fsck_adapter_digest="$(_locked_input_digest src/exfatprogs_fsck.py)" || {
      echo "Error: the exfatprogs adapter is not clean and checked in." >&2
      return 1
    }
    exfatprogs_fsck_provenance_digest="$(_locked_input_digest locks/exfatprogs-termux-provenance.json)" || {
      echo "Error: the exfatprogs source provenance is not clean and checked in." >&2
      return 1
    }
    exfatprogs_fsck_payload_digest="$(python3 src/exfatprogs_fsck.py system-binary-sha256)" || return 1
  fi

  if [[ "${ADDITIONALS[FSCK_SYSFS_SEPOLICY]}" == 'true' ]]; then
    require_fsck_sysfs_profile || return 1
    fsck_sysfs_sepolicy_adapter_digest="$(_locked_input_digest src/fsck_sysfs_sepolicy.py)" || {
      echo "Error: the fsck sysfs SELinux adapter is not clean and checked in." >&2
      return 1
    }
  fi

  if [[ "${pdx235_msd_enabled}" == true ]]; then
    local value digest
    local msd_policy_inputs_digest=""
    local msd_libclang_identity
    local -a msd_policy_inputs=(
      src/msd_pdx235.py
      src/msd_policy/PROVENANCE.json
      src/msd_policy/msd-gadget-domain.patch
      tools/modules/build_msd_policy_patcher.py
      src/ci/libclang_identity.sh
    )
    for value in "${msd_policy_inputs[@]}"; do
      digest="$(_locked_input_digest "${value}")" || {
        echo "Error: selected MSD policy input is not clean and checked in: ${value}" >&2
        return 1
      }
      msd_policy_inputs_digest+="${value}=${digest}"$'\n'
    done
    msd_libclang_identity="$(resolve_libclang_identity)" || return 1
    msd_pdx235_policy_digest="$(printf '%s\n' \
      "helper=${VERSION[AVBROOT_SETUP]}" \
      'rust-toolchain=1.98.1-x86_64-unknown-linux-gnu' \
      "${msd_libclang_identity}" \
      "${msd_policy_inputs_digest}" | sha256sum | awk '{print $1}')" || return 1
  fi

  if [[ "${ADDITIONALS[MICROG_SPOOF_PATCH]}" == 'true' ]]; then
    require_microg_spoof_profile || return 1
    microg_spoof_patch_adapter_digest="$(_locked_input_digest src/microg_spoof_patch.py)" || {
      echo "Error: the microG Companion signer patch adapter is not clean and checked in." >&2
      return 1
    }
    microg_spoof_patch_cert_path="$(_microg_companion_cert_path)" || return 1
    microg_spoof_patch_cert_digest="$(python3 src/microg_spoof_patch.py check-cert "${microg_spoof_patch_cert_path}")" || {
      echo "Error: the microG Companion signer certificate failed validation." >&2
      return 1
    }
  fi

  if [[ "${ADDITIONALS[BOOT_ANIMATION]}" == 'true' ]]; then
    boot_animation_digest="$(_boot_animation_payload_digest)" || {
      echo "Error: enabled boot animation payload failed validation." >&2
      return 1
    }
  fi

  # microG uses the built-in catalog but still binds the locked-input composer.
  if module_extension_requested || [[ "${ADDITIONALS[MICROG]}" == true ]]; then
    local builder_digest extension_index_digest composer_digest
    builder_digest="$(_locked_input_digest tools/modules/build_adapter_extension.py)" || {
      echo "Error: the adapter extension builder is not clean and checked in." >&2
      return 1
    }
    extension_index_digest="$(_locked_input_digest tools/modules/adapter_extension.json)" || {
      echo "Error: the adapter extension index is not clean and checked in." >&2
      return 1
    }
    composer_digest="$(_locked_input_digest tools/modules/compose_locked_inputs.py)" || {
      echo "Error: the locked catalog composer is not clean and checked in." >&2
      return 1
    }
    adapter_extension_digest="$(printf 'builder=%s\nindex=%s\ncomposer=%s\n' \
      "${builder_digest}" "${extension_index_digest}" "${composer_digest}" | sha256sum | awk '{print $1}')" || return 1
  fi

  if [[ "${ADDITIONALS[ROOT]}" == 'true' ]]; then
    magisk_preinit="${MAGISK[PREINIT]}"
    magisk_repository="${MAGISK[REPOSITORY]}"
    magisk_version="${VERSION[MAGISK]}"
    if [[ ! "${magisk_preinit}" =~ ^[A-Za-z0-9._-]+$ ]]; then
      echo "Error: rooted profiles require a canonical Magisk preinit device." >&2
      return 1
    fi
    if [[ ! "${magisk_repository}" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then
      echo "Error: rooted profiles require a canonical Magisk repository." >&2
      return 1
    fi
    if [[ ! "${magisk_version}" =~ ^v[0-9]+([.][0-9A-Za-z_-]+)*$ ]]; then
      echo "Error: rooted profiles require a canonical Magisk version tag." >&2
      return 1
    fi
    magisk_apk_sha256="$(run_magisk_artifact resolve)" || return 1
  fi

  if [[ "${ADDITIONALS[MICROG]}" == 'true' ]]; then
    require_microg_profile || return 1
  fi

  SELECTION_ROM_FAMILY="${ROM_FAMILY}"
  SELECTION_UPDATE_CHANNEL="${GRAPHENEOS[UPDATE_CHANNEL]}"
  SELECTION_UPDATE_TYPE="${GRAPHENEOS[UPDATE_TYPE]}"
  SELECTION_OUTPUT_SCOPE="${OUTPUT_SCOPE}"
  SELECTION_ROOT="${ADDITIONALS[ROOT]}"
  SELECTION_MAGISK_PREINIT="${magisk_preinit}"
  SELECTION_MAGISK_REPOSITORY="${magisk_repository}"
  SELECTION_MAGISK_VERSION="${magisk_version}"
  SELECTION_MAGISK_APK_SHA256="${magisk_apk_sha256}"
  SELECTION_DEBUG="${ADDITIONALS[DEBUG]}"
  SELECTION_COMPATIBLE_SEPOLICY="${ADDITIONALS[MAS_COMPATIBLE_SEPOLICY]}"
  SELECTION_CLEAR_VBMETA_FLAGS="${ROM_PROFILE[CLEAR_VBMETA_FLAGS]}"
  SELECTION_HELPER_COMMIT="${VERSION[AVBROOT_SETUP]}"
  SELECTION_EXECUTABLE_TOOLS_LOCK_SHA256="${executable_tools_lock_digest}"
  SELECTION_BUILD_DIAGNOSTICS_SHA256="${build_diagnostics_digest}"
  for entry in "${MODOS_FIELDS[@]}"; do
    flag="${entry%%:*}"
    field="${entry#*:}"
    printf -v "$field" '%s' "${ADDITIONALS[$flag]}" || return 1
  done
  for module in "${MODOS_SIGNED_ZIPS[@]}"; do
    flag="${module^^}"
    field="SELECTION_MODULE_${flag}_VERSION"
    if [[ "${ADDITIONALS[$flag]}" == true ]]; then
      printf -v "$field" '%s' "${VERSION[$flag]:-}" || return 1
    else
      printf -v "$field" '%s' disabled || return 1
    fi
  done
  SELECTION_MICROG_SPOOF_PATCH_ADAPTER_SHA256="${microg_spoof_patch_adapter_digest}"
  SELECTION_MICROG_SPOOF_PATCH_CERT_SHA256="${microg_spoof_patch_cert_digest}"
  SELECTION_SHIZUKU_LOCK_SHA256="${shizuku_lock_digest}"
  SELECTION_SHIZUKU_ADAPTER_SHA256="${shizuku_adapter_digest}"
  SELECTION_SHIZUKU_ROOT_MODE="${shizuku_root_mode}"
  SELECTION_SHIZUKU_PROVIDER="${SHIZUKU_PROVIDER:-${MODOS_SHIZUKU_PROVIDER:-official}}"
  SELECTION_SNATCHLOCK_LOCK_SHA256="${snatchlock_lock_digest}"
  SELECTION_SNATCHLOCK_ADAPTER_SHA256="${snatchlock_adapter_digest}"
  SELECTION_EXFATPROGS_FSCK_LOCK_SHA256="${exfatprogs_fsck_lock_digest}"
  SELECTION_EXFATPROGS_FSCK_ADAPTER_SHA256="${exfatprogs_fsck_adapter_digest}"
  SELECTION_EXFATPROGS_FSCK_PAYLOAD_SHA256="${exfatprogs_fsck_payload_digest}"
  SELECTION_EXFATPROGS_FSCK_PROVENANCE_SHA256="${exfatprogs_fsck_provenance_digest}"
  SELECTION_FSCK_SYSFS_SEPOLICY_ADAPTER_SHA256="${fsck_sysfs_sepolicy_adapter_digest}"
  SELECTION_MSD_PDX235_POLICY_SHA256="${msd_pdx235_policy_digest}"
  SELECTION_MSD_PDX235_POLICY_ENABLED="${pdx235_msd_enabled}"
  SELECTION_BOOT_ANIMATION_SHA256="${boot_animation_digest}"
  SELECTION_ADAPTER_EXTENSION_SHA256="${adapter_extension_digest}"

  MODULE_SELECTION_FINGERPRINT="$(selection_variant_fingerprint)"

  if [[ ! "${MODULE_SELECTION_FINGERPRINT}" =~ ^[0-9a-f]{64}$ ]]; then
    echo "Error: failed to compute the module-selection fingerprint." >&2
    return 1
  fi
  printf '%s\n' "${MODULE_SELECTION_FINGERPRINT}"
}
