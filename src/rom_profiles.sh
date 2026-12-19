#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 PixeneOS contributors

# ROM differences are data consumed by the common build path. Provider-specific
# metadata parsing lives in ota_providers.sh.
declare -gA ROM_PROFILE

_rom_profiles_source_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
source "${_rom_profiles_source_dir}/ci/selection_variant.sh"
source "${_rom_profiles_source_dir}/ci/pdx235_release_quarantine.sh"
source "${_rom_profiles_source_dir}/ci/pdx235_repaired_helper.sh"
source "${_rom_profiles_source_dir}/development_profile.sh"
source "${_rom_profiles_source_dir}/magisk.sh"
unset _rom_profiles_source_dir

# One image service, one selected APK. The lock digest is part of OTA identity.
function shizuku_provider_lock() {
  case "${SHIZUKU_PROVIDER:-${MODOS_SHIZUKU_PROVIDER:-official}}" in
    official) printf '%s\n' locks/shizuku-v13.6.0.json ;;
    nightzuku)
      if [[ "${ROM_FAMILY:-}/${DEVICE_NAME:-}" != grapheneos/shiba &&
            "${ROM_FAMILY:-}/${DEVICE_NAME:-}" != lineageos/pdx235 ]]; then
        echo 'Error: Nightzuku is supported only on GrapheneOS shiba and LineageOS pdx235.' >&2
        return 1
      fi
      printf '%s\n' locks/nightzuku-r67.json ;;
    shizuku-plus)
      echo 'Error: Shizuku+ is not yet available: a reviewed post-hardening signed APK is required.' >&2
      return 1 ;;
    *) echo 'Error: unknown Shizuku provider.' >&2; return 1 ;;
  esac
}

function _require_profile_boolean() {
  local name="${1}"
  local value="${2}"

  if [[ "${value}" != 'true' && "${value}" != 'false' ]]; then
    echo "Error: ${name} must be true or false." >&2
    return 1
  fi
}

function validate_device_name() {
  if [[ ! "${DEVICE_NAME}" =~ ^[a-z0-9_]+$ ]]; then
    echo "Error: invalid device name." >&2
    return 1
  fi
}

# BCR remains a signed, selectable module for LineageOS. GrapheneOS excludes
# it even when a legacy caller requests the old shared default. Validate before
# applying the family policy so malformed values cannot be silently accepted.
function apply_rom_module_policy() {
  if [[ "${ADDITIONALS[FDROID_PRIVILEGED_EXTENSION]:-false}" != 'false' ]]; then
    echo "Error: F-Droid Privileged Extension support has been removed." >&2
    return 1
  fi
  _require_profile_boolean ADDITIONALS_BCR "${ADDITIONALS[BCR]}" || return 1
  case "${ROM_FAMILY}" in
    grapheneos) ADDITIONALS[BCR]=false ;;
    lineageos) ;;
    *)
      echo "Error: unsupported ROM_FAMILY: ${ROM_FAMILY}" >&2
      return 1
      ;;
  esac
}

function resolve_rom_profile() {
  case "${ROM_FAMILY}" in
  grapheneos)
    ROM_PROFILE[PROVIDER]="grapheneos"
    ROM_PROFILE[DEFAULT_UPDATE_CHANNEL]="stable"
    ROM_PROFILE[DEFAULT_UPDATE_TYPE]="ota_update"
    ROM_PROFILE[DEFAULT_COMPATIBLE_SEPOLICY]="false"
    ROM_PROFILE[CLEAR_VBMETA_FLAGS]="false"
    ROM_PROFILE[OTA_BASE_URL]="https://releases.grapheneos.org"
    ;;
  lineageos)
    ROM_PROFILE[PROVIDER]="lineageos"
    ROM_PROFILE[DEFAULT_UPDATE_CHANNEL]="nightly"
    ROM_PROFILE[DEFAULT_UPDATE_TYPE]="ota_update"
    ROM_PROFILE[DEFAULT_COMPATIBLE_SEPOLICY]="true"
    ROM_PROFILE[CLEAR_VBMETA_FLAGS]="true"
    ROM_PROFILE[OTA_BASE_URL]="https://download.lineageos.org/api/v2"
    ;;
  *)
    echo "Error: unsupported ROM_FAMILY: ${ROM_FAMILY}" >&2
    return 1
    ;;
  esac

  apply_rom_module_policy || return 1

  GRAPHENEOS[OTA_BASE_URL]="${ROM_PROFILE[OTA_BASE_URL]}"
  GRAPHENEOS[UPDATE_CHANNEL]="${GRAPHENEOS_UPDATE_CHANNEL:-${ROM_PROFILE[DEFAULT_UPDATE_CHANNEL]}}"
  GRAPHENEOS[UPDATE_TYPE]="${ROM_UPDATE_TYPE:-${ROM_PROFILE[DEFAULT_UPDATE_TYPE]}}"
  GRAPHENEOS[OTA_URL]="${GRAPHENEOS[OTA_URL]:-}"
  GRAPHENEOS[OTA_TARGET]="${GRAPHENEOS[OTA_TARGET]:-}"

  if [[ -n "${ADDITIONALS_MAS_COMPATIBLE_SEPOLICY:-}" ]]; then
    ADDITIONALS[MAS_COMPATIBLE_SEPOLICY]="${ADDITIONALS_MAS_COMPATIBLE_SEPOLICY}"
  elif [[ "${ADDITIONALS[MAS_COMPATIBLE_SEPOLICY]:-}" != 'true' &&
    "${ADDITIONALS[MAS_COMPATIBLE_SEPOLICY]:-}" != 'false' ]]; then
    : # Preserve a direct invalid value so the validation below rejects it.
  else
    ADDITIONALS[MAS_COMPATIBLE_SEPOLICY]="${ROM_PROFILE[DEFAULT_COMPATIBLE_SEPOLICY]}"
  fi

  # The pdx235 MSD adapter needs the helper's compatible-mode ODM policy
  # collection even when a caller disables compatible policy for other routes.
  if [[ "${ROM_FAMILY}" == lineageos && "${DEVICE_NAME:-}" == pdx235 &&
    "${ADDITIONALS[MSD]}" == true ]]; then
    ADDITIONALS[MAS_COMPATIBLE_SEPOLICY]=true
  fi

  _require_profile_boolean \
    ADDITIONALS_MAS_COMPATIBLE_SEPOLICY \
    "${ADDITIONALS[MAS_COMPATIBLE_SEPOLICY]}" || return 1
  _require_profile_boolean \
    ROM_PROFILE_CLEAR_VBMETA_FLAGS \
    "${ROM_PROFILE[CLEAR_VBMETA_FLAGS]}" || return 1
  if [[ ! "${GRAPHENEOS[UPDATE_CHANNEL]}" =~ ^[a-z0-9]+([_-][a-z0-9]+)*$ ||
    ! "${GRAPHENEOS[UPDATE_TYPE]}" =~ ^[a-z0-9]+([_-][a-z0-9]+)*$ ]]; then
    echo "Error: invalid ROM update channel or type." >&2
    return 1
  fi
}

# Runtime care-map enforcement for the qualified pdx235 Android 17 series.
# Selected target and SHA originate from the HTTPS official builds API;
# verify_rom_ota_digest authenticates downloaded bytes before patching.
# Do not extend this to a future major/minor source without explicit review.
function pdx235_guarded_runtime_care_map_required() {
  [[ "${ROM_FAMILY:-}" == lineageos &&
    "${DEVICE_NAME:-}" == pdx235 &&
    "${GRAPHENEOS[UPDATE_CHANNEL]:-}" == nightly &&
    "${GRAPHENEOS[OTA_TARGET]:-}" =~ ^lineage-24[.]0-[0-9]{8}-nightly-pdx235-signed$ &&
    "${ROM_OTA_SHA256:-}" =~ ^[0-9a-f]{64}$ ]]
}

function enforce_snatchlock_pilot() {
  if [[ "${1}" != local-unpublished ]]; then
    echo "Error: the SnatchLock preload pilot requires local-unpublished output." >&2
    return 1
  fi
  case "${ROM_FAMILY:-}" in
  lineageos | grapheneos) ;;
  *)
    echo "Error: the SnatchLock preload pilot requires a ModOS LineageOS or GrapheneOS profile." >&2
    return 1
    ;;
  esac
}

function enforce_output_policy() {
  local output_scope="${1}"

  case "${output_scope}" in
  local-unpublished | private | shared | published) ;;
  *)
    echo "Error: unknown output scope: ${output_scope}" >&2
    return 1
    ;;
  esac

  validate_development_profile "${output_scope}" || return 1
  if [[ "${ADDITIONALS[SNATCHLOCK]:-false}" == true ]]; then
    enforce_snatchlock_pilot "${output_scope}" || return 1
  fi

  # Restrict pdx235 publication *before* source download or signing. This stays
  # independent of release-type, FORCE_UPDATE, module selections and root mode.
  enforce_pdx235_publication_scope \
    "${ROM_FAMILY:-}" "${DEVICE_NAME:-}" "${output_scope}" || return 1

  local helper_mode="${RESOLVED_ROOT_MODE:-${ROOT_MODE:-}}"
  if [[ -z "${helper_mode}" ]]; then
    if [[ "${ADDITIONALS[ROOT]}" == true ]]; then helper_mode=magisk; else helper_mode=rootless; fi
  fi
  require_pdx235_repaired_helper "${ROM_FAMILY:-}" "${DEVICE_NAME:-}" \
    "${helper_mode}" "${VERSION[AVBROOT_SETUP]:-}" || return 1

  if [[ "${ADDITIONALS[DEBUG]}" == 'true' &&
    "${output_scope}" != 'local-unpublished' ]]; then
    echo "Error: debug ADB output must remain local and unpublished." >&2
    return 1
  fi

  if [[ "${ADDITIONALS[EXFATPROGS_FSCK]:-false}" == true &&
    "${output_scope}" == published ]]; then
    require_verified_exfat_source_bundle || return 1
  fi
}

function require_verified_exfat_source_bundle() {
  local path="${EXFAT_SOURCE_BUNDLE_PATH:-}"
  local expected="${EXFAT_SOURCE_BUNDLE_SHA256:-}"
  [[ "${EXFAT_SOURCE_BUNDLE_VERIFIED:-}" == true &&
    "${expected}" =~ ^[0-9a-f]{64}$ && -n "${path}" && -f "${path}" && ! -L "${path}" ]] || {
    echo "Error: published exfatprogs output requires a verified corresponding-source bundle." >&2
    return 1
  }
  local profiles_dir
  profiles_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
  python3 "${profiles_dir}/ci/verify_exfatprogs_source_bundle.py" "${path}" "${expected}" || {
    echo "Error: published exfatprogs corresponding-source bundle failed strict content validation." >&2
    return 1
  }
}

function enforce_publication_evidence() {
  local output_scope="${1}"

  if [[ "${output_scope}" != 'published' ]]; then
    echo "Error: publication requires the published output scope." >&2
    return 1
  fi
  apply_rom_module_policy || return 1
  enforce_output_policy "${output_scope}"
}

function _locked_input_digest() {
  local input_path="${1}"

  if ! declare -F verify_checked_in_locked_input >/dev/null; then
    source src/verifier.sh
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
  repository_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)" || return 1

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
  repository_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)" || return 1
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
  local lineage_vold_adapter_digest="disabled"
  local adapter_extension_digest="disabled"
  local entry module
  local -A legacy_module_versions=(
    [ALTERINSTALLER]=disabled
    [BCR]=disabled
    [CUSTOTA]=disabled
    [MSD]=disabled
    [OEMUNLOCKONBOOT]=disabled
  )
  local -a module_entries=(
    "afsr:AFSR"
    "alterinstaller:ALTERINSTALLER"
    "bcr:BCR"
    "custota:CUSTOTA"
    "microg:MICROG"
    "msd:MSD"
    "oemunlockonboot:OEMUNLOCKONBOOT"
    "disable-system-updater:DISABLE_SYSTEM_UPDATER"
    "microg-spoof-patch:MICROG_SPOOF_PATCH"
    "lineage-vold-exfat-timeout:LINEAGE_VOLD_EXFAT_TIMEOUT"
    "shizuku:SHIZUKU"
    "snatchlock:SNATCHLOCK"
    "fsck-sysfs-sepolicy:FSCK_SYSFS_SEPOLICY"
    "exfatprogs-fsck:EXFATPROGS_FSCK"
  )

  resolve_rom_profile || return 1
  enforce_output_policy "${OUTPUT_SCOPE}" || return 1
  if [[ "${ADDITIONALS[MSD]}" == true && "${ROM_FAMILY}" == lineageos &&
    "${DEVICE_NAME:-}" == pdx235 ]]; then
    pdx235_msd_enabled=true
  fi

  _require_profile_boolean ADDITIONALS_ROOT "${ADDITIONALS[ROOT]}" || return 1
  _require_profile_boolean ADDITIONALS_DEBUG "${ADDITIONALS[DEBUG]}" || return 1
  _require_profile_boolean ADDITIONALS_BOOT_ANIMATION \
    "${ADDITIONALS[BOOT_ANIMATION]}" || return 1
  for entry in "${module_entries[@]}"; do
    _require_profile_boolean \
      "ADDITIONALS_${entry#*:}" \
      "${ADDITIONALS[${entry#*:}]}" || return 1
  done

  executable_tools_lock_digest="$(_locked_input_digest locks/executable-tools-v1.json)" || {
    echo "Error: the executable-tools lock is not clean and checked in." >&2
    return 1
  }
  build_diagnostics_digest="$(_locked_input_digest src/build_diagnostics.py)" || {
    echo "Error: the build diagnostic guard is not clean and checked in." >&2
    return 1
  }
  for module in ALTERINSTALLER BCR CUSTOTA MSD OEMUNLOCKONBOOT; do
    if [[ "${ADDITIONALS[${module}]}" == true ]]; then
      legacy_module_versions[${module}]="${VERSION[${module}]:-}"
    fi
  done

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
    if [[ "${ROM_FAMILY}" != 'lineageos' || "${DEVICE_NAME:-}" != 'pdx235' ]]; then
      echo "Error: exfatprogs fsck replacement is supported only for LineageOS pdx235." >&2
      return 1
    fi
    if [[ "${OUTPUT_SCOPE}" != 'local-unpublished' && "${OUTPUT_SCOPE}" != 'published' ]]; then
      echo "Error: exfatprogs fsck supports local-unpublished or source-verified published output only." >&2
      return 1
    fi
    if [[ "${OUTPUT_SCOPE}" == published ]]; then
      require_verified_exfat_source_bundle || return 1
    fi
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
    if [[ "${ROM_FAMILY}" != 'lineageos' || "${DEVICE_NAME:-}" != 'pdx235' ]]; then
      echo "Error: fsck sysfs SELinux patching is supported only for LineageOS pdx235." >&2
      return 1
    fi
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
    if [[ "${ROM_FAMILY}" != 'lineageos' ]]; then
      echo "Error: the microG Companion signer patch is supported only by the LineageOS profile." >&2
      return 1
    fi
    if [[ "${ADDITIONALS[MICROG]}" != 'true' ]]; then
      echo "Error: the microG Companion signer patch requires ADDITIONALS[MICROG]=true." >&2
      return 1
    fi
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

  if [[ "${ADDITIONALS[LINEAGE_VOLD_EXFAT_TIMEOUT]}" == 'true' ]]; then
    if [[ "${ROM_FAMILY}" != 'lineageos' ]]; then
      echo "Error: the vold exFAT timeout patch is supported only by the LineageOS profile." >&2
      return 1
    fi
    lineage_vold_adapter_digest="$(_locked_input_digest src/lineage_vold.py)" || {
      echo "Error: the vold exFAT timeout adapter is not clean and checked in." >&2
      return 1
    }
  fi

  if [[ "${ADDITIONALS[BOOT_ANIMATION]}" == 'true' ]]; then
    boot_animation_digest="$(_boot_animation_payload_digest)" || {
      echo "Error: enabled boot animation payload failed validation." >&2
      return 1
    }
  fi

  if [[ "${ADDITIONALS[BOOT_ANIMATION]}" == 'true' ||
    "${ADDITIONALS[DISABLE_SYSTEM_UPDATER]}" == 'true' ||
    "${ADDITIONALS[MICROG_SPOOF_PATCH]}" == 'true' ||
    "${ADDITIONALS[LINEAGE_VOLD_EXFAT_TIMEOUT]}" == 'true' ||
    "${ADDITIONALS[SHIZUKU]}" == 'true' ||
    "${ADDITIONALS[SNATCHLOCK]:-false}" == 'true' ||
    "${ADDITIONALS[FSCK_SYSFS_SEPOLICY]}" == 'true' ||
    "${ADDITIONALS[EXFATPROGS_FSCK]}" == 'true' ||
    "${pdx235_msd_enabled}" == 'true' ||
    "${ADDITIONALS[MICROG]}" == 'true' ]]; then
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

  if [[ "${ADDITIONALS[MICROG]}" == 'true' &&
    "${ROM_FAMILY}" != 'lineageos' ]]; then
    echo "Error: microG is supported only by the LineageOS profile." >&2
    return 1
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
  SELECTION_MODULE_AFSR="${ADDITIONALS[AFSR]}"
  SELECTION_MODULE_ALTERINSTALLER="${ADDITIONALS[ALTERINSTALLER]}"
  SELECTION_MODULE_ALTERINSTALLER_VERSION="${legacy_module_versions[ALTERINSTALLER]}"
  SELECTION_MODULE_BCR="${ADDITIONALS[BCR]}"
  SELECTION_MODULE_BCR_VERSION="${legacy_module_versions[BCR]}"
  SELECTION_MODULE_CUSTOTA="${ADDITIONALS[CUSTOTA]}"
  SELECTION_MODULE_CUSTOTA_VERSION="${legacy_module_versions[CUSTOTA]}"
  SELECTION_MODULE_MICROG="${ADDITIONALS[MICROG]}"
  SELECTION_MODULE_MSD="${ADDITIONALS[MSD]}"
  SELECTION_MODULE_MSD_VERSION="${legacy_module_versions[MSD]}"
  SELECTION_MODULE_OEMUNLOCKONBOOT="${ADDITIONALS[OEMUNLOCKONBOOT]}"
  SELECTION_MODULE_OEMUNLOCKONBOOT_VERSION="${legacy_module_versions[OEMUNLOCKONBOOT]}"
  SELECTION_DISABLE_SYSTEM_UPDATER="${ADDITIONALS[DISABLE_SYSTEM_UPDATER]}"
  SELECTION_MODULE_MICROG_SPOOF_PATCH="${ADDITIONALS[MICROG_SPOOF_PATCH]}"
  SELECTION_MICROG_SPOOF_PATCH_ADAPTER_SHA256="${microg_spoof_patch_adapter_digest}"
  SELECTION_MICROG_SPOOF_PATCH_CERT_SHA256="${microg_spoof_patch_cert_digest}"
  SELECTION_MODULE_LINEAGE_VOLD_EXFAT_TIMEOUT="${ADDITIONALS[LINEAGE_VOLD_EXFAT_TIMEOUT]}"
  SELECTION_LINEAGE_VOLD_ADAPTER_SHA256="${lineage_vold_adapter_digest}"
  SELECTION_MODULE_SHIZUKU="${ADDITIONALS[SHIZUKU]}"
  SELECTION_SHIZUKU_LOCK_SHA256="${shizuku_lock_digest}"
  SELECTION_SHIZUKU_ADAPTER_SHA256="${shizuku_adapter_digest}"
  SELECTION_SHIZUKU_ROOT_MODE="${shizuku_root_mode}"
  SELECTION_SHIZUKU_PROVIDER="${SHIZUKU_PROVIDER:-${MODOS_SHIZUKU_PROVIDER:-official}}"
  SELECTION_MODULE_SNATCHLOCK="${ADDITIONALS[SNATCHLOCK]}"
  SELECTION_SNATCHLOCK_LOCK_SHA256="${snatchlock_lock_digest}"
  SELECTION_SNATCHLOCK_ADAPTER_SHA256="${snatchlock_adapter_digest}"
  SELECTION_MODULE_EXFATPROGS_FSCK="${ADDITIONALS[EXFATPROGS_FSCK]}"
  SELECTION_EXFATPROGS_FSCK_LOCK_SHA256="${exfatprogs_fsck_lock_digest}"
  SELECTION_EXFATPROGS_FSCK_ADAPTER_SHA256="${exfatprogs_fsck_adapter_digest}"
  SELECTION_EXFATPROGS_FSCK_PAYLOAD_SHA256="${exfatprogs_fsck_payload_digest}"
  SELECTION_EXFATPROGS_FSCK_PROVENANCE_SHA256="${exfatprogs_fsck_provenance_digest}"
  SELECTION_MODULE_FSCK_SYSFS_SEPOLICY="${ADDITIONALS[FSCK_SYSFS_SEPOLICY]}"
  SELECTION_FSCK_SYSFS_SEPOLICY_ADAPTER_SHA256="${fsck_sysfs_sepolicy_adapter_digest}"
  SELECTION_MSD_PDX235_POLICY_SHA256="${msd_pdx235_policy_digest}"
  SELECTION_MSD_PDX235_POLICY_ENABLED="${pdx235_msd_enabled}"
  SELECTION_BOOT_ANIMATION="${ADDITIONALS[BOOT_ANIMATION]}"
  SELECTION_BOOT_ANIMATION_SHA256="${boot_animation_digest}"
  SELECTION_ADAPTER_EXTENSION_SHA256="${adapter_extension_digest}"

  MODULE_SELECTION_FINGERPRINT="$(selection_variant_fingerprint)"

  if [[ ! "${MODULE_SELECTION_FINGERPRINT}" =~ ^[0-9a-f]{64}$ ]]; then
    echo "Error: failed to compute the module-selection fingerprint." >&2
    return 1
  fi
  printf '%s\n' "${MODULE_SELECTION_FINGERPRINT}"
}
