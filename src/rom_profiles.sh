#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 PixeneOS contributors

# ROM differences are data consumed by the common build path. Provider-specific
# metadata parsing lives in ota_providers.sh.
declare -gA ROM_PROFILE
# Standalone callers can resolve a profile without loading the TOML schema.
declare -gA TOML_CONFIG_VALUES

_rom_profiles_source_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
source "${_rom_profiles_source_dir}/ci/selection_variant.sh" || return 1
source "${_rom_profiles_source_dir}/ci/pdx235_release_quarantine.sh"
source "${_rom_profiles_source_dir}/ci/pdx235_repaired_helper.sh"
source "${_rom_profiles_source_dir}/development_profile.sh"
source "${_rom_profiles_source_dir}/magisk.sh"
source "${_rom_profiles_source_dir}/modules/inputs.sh" || return 1
source "${_rom_profiles_source_dir}/modules/fingerprint.sh" || return 1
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

# Apply the same eligibility rules before hashing inputs and preparing adapters.
function pdx235_msd_requested() {
  [[ "${ROM_FAMILY}" == lineageos && "${DEVICE_NAME:-}" == pdx235 &&
    "${ADDITIONALS[MSD]}" == true ]]
}

function require_exfatprogs_profile() {
  if [[ "${ROM_FAMILY}" != 'lineageos' || "${DEVICE_NAME:-}" != 'pdx235' ]]; then
    echo "Error: exfatprogs fsck replacement is supported only for LineageOS pdx235." >&2
    return 1
  fi
  if [[ "${OUTPUT_SCOPE:-}" != 'local-unpublished' && "${OUTPUT_SCOPE:-}" != 'published' ]]; then
    echo "Error: exfatprogs fsck supports local-unpublished or source-verified published output only." >&2
    return 1
  fi
  if [[ "${OUTPUT_SCOPE:-}" == published ]]; then
    require_verified_exfat_source_bundle || return 1
  fi
}

function require_fsck_sysfs_profile() {
  if [[ "${ROM_FAMILY}" != 'lineageos' || "${DEVICE_NAME:-}" != 'pdx235' ]]; then
    echo "Error: fsck sysfs SELinux patching is supported only for LineageOS pdx235." >&2
    return 1
  fi
}

function require_microg_spoof_profile() {
  if [[ "${ROM_FAMILY}" != 'lineageos' ]]; then
    echo "Error: the microG Companion signer patch is supported only by the LineageOS profile." >&2
    return 1
  fi
  if [[ "${ADDITIONALS[MICROG]}" != 'true' ]]; then
    echo "Error: the microG Companion signer patch requires ADDITIONALS[MICROG]=true." >&2
    return 1
  fi
}

function require_microg_profile() {
  if [[ "${ROM_FAMILY}" != 'lineageos' ]]; then
    echo "Error: microG is supported only by the LineageOS profile." >&2
    return 1
  fi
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
  # Read the validated TOML input, not a previous ROM's resolved channel.
  # An explicitly empty caller override still selects the family default.
  if [[ -v GRAPHENEOS_UPDATE_CHANNEL ]]; then
    GRAPHENEOS[UPDATE_CHANNEL]="${GRAPHENEOS_UPDATE_CHANNEL:-${ROM_PROFILE[DEFAULT_UPDATE_CHANNEL]}}"
  else
    GRAPHENEOS[UPDATE_CHANNEL]="${TOML_CONFIG_VALUES[update_channel]-${ROM_PROFILE[DEFAULT_UPDATE_CHANNEL]}}"
  fi
  GRAPHENEOS[UPDATE_TYPE]="${ROM_UPDATE_TYPE:-${ROM_PROFILE[DEFAULT_UPDATE_TYPE]}}"
  GRAPHENEOS[OTA_URL]="${GRAPHENEOS[OTA_URL]:-}"
  GRAPHENEOS[OTA_TARGET]="${GRAPHENEOS[OTA_TARGET]:-}"

  if [[ -n "${ADDITIONALS_MAS_COMPATIBLE_SEPOLICY:-}" ]]; then
    ADDITIONALS[MAS_COMPATIBLE_SEPOLICY]="${ADDITIONALS_MAS_COMPATIBLE_SEPOLICY}"
  elif [[ "${ADDITIONALS[MAS_COMPATIBLE_SEPOLICY]:-}" != 'true' &&
    "${ADDITIONALS[MAS_COMPATIBLE_SEPOLICY]:-}" != 'false' ]]; then
    : # Preserve a direct invalid value so the validation below rejects it.
  elif [[ ! -v ADDITIONALS_MAS_COMPATIBLE_SEPOLICY &&
    -v 'TOML_CONFIG_VALUES[compatible_sepolicy_patching]' ]]; then
    ADDITIONALS[MAS_COMPATIBLE_SEPOLICY]="${TOML_CONFIG_VALUES[compatible_sepolicy_patching]}"
  else
    ADDITIONALS[MAS_COMPATIBLE_SEPOLICY]="${ROM_PROFILE[DEFAULT_COMPATIBLE_SEPOLICY]}"
  fi

  # The pdx235 MSD adapter needs the helper's compatible-mode ODM policy
  # collection even when a caller disables compatible policy for other routes.
  if pdx235_msd_requested; then
    ADDITIONALS[MAS_COMPATIBLE_SEPOLICY]=true
  fi

  _require_profile_boolean \
    ADDITIONALS_MAS_COMPATIBLE_SEPOLICY \
    "${ADDITIONALS[MAS_COMPATIBLE_SEPOLICY]}" || return 1
  _require_profile_boolean \
    ROM_PROFILE_CLEAR_VBMETA_FLAGS \
    "${ROM_PROFILE[CLEAR_VBMETA_FLAGS]}" || return 1
  if [[ ! "${GRAPHENEOS[UPDATE_CHANNEL]}" =~ ^[a-z0-9]+([_-][a-z0-9]+)*$ ]]; then
    echo "Error: invalid GRAPHENEOS[UPDATE_CHANNEL]. Omit the channel to use ${ROM_PROFILE[DEFAULT_UPDATE_CHANNEL]} for ${ROM_FAMILY}." >&2
    return 1
  fi
  if [[ ! "${GRAPHENEOS[UPDATE_TYPE]}" =~ ^[a-z0-9]+([_-][a-z0-9]+)*$ ]]; then
    echo "Error: invalid ROM update type." >&2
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
