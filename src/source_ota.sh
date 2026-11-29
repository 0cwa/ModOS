#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later

function require_grapheneos_source_trust() {
  local DEVICE_NAME="${1}"
  local trust_dir="trust/grapheneos/${DEVICE_NAME}"

  validate_device_name || return 1
  if ! verify_checked_in_locked_input "${trust_dir}/ota.x509.pem" ||
    ! verify_checked_in_locked_input "${trust_dir}/avb-public-key.bin"; then
    echo "Error: no reviewed GrapheneOS source signing pins for ${DEVICE_NAME}. Select a device with reviewed pins or disable the requested locked catalog modules." >&2
    return 1
  fi
}

function validate_grapheneos_catalog_source() {
  if [[ "${ROM_FAMILY}" == grapheneos ]] && locked_catalog_requested; then
    require_grapheneos_source_trust "${DEVICE_NAME}"
  fi
}

# The catalog needs the SDK of the exact GrapheneOS archive it will patch.
# Keep the download cache outside the verification and patching boundary.
function inspect_grapheneos_source_ota() {
  local ota="${1}" cert="${2}" avb_key="${3}" expected_digest="${4}"
  local device="${5}" build="${6}"
  local sdk

  run_executable_tool avbroot ota verify --input "${ota}" \
    --cert-ota "${cert}" --public-key-avb "${avb_key}" >&2 || {
    echo 'Error: upstream GrapheneOS OTA authentication failed.' >&2
    return 1
  }
  sdk="$(python3 src/source_ota_metadata.py "${ota}" "${device}" "${build}")" || return 1
  require_source_ota_digest "${ota}" "${expected_digest}" || return 1
  printf '%s\n' "${sdk}"
}

function require_source_ota_digest() {
  local ota="${1}" expected_digest="${2}" actual_digest

  if [[ -f "${ota}" && ! -L "${ota}" ]] &&
    actual_digest="$(sha256sum <"${ota}")" &&
    [[ "${actual_digest%% *}" == "${expected_digest}" ]]; then
    return 0
  fi
  echo 'Error: GrapheneOS source OTA changed after staging.' >&2
  return 1
}

function patch_authenticated_grapheneos_source() {
  local trust_dir ota_dir archive digest status=0
  local ROM_OTA_API_LEVEL=''

  require_grapheneos_source_trust "${DEVICE_NAME}" || return 1
  trust_dir="trust/grapheneos/${DEVICE_NAME}"
  if [[ ! "${VERSION[GRAPHENEOS]}" =~ ^[0-9]{8,14}$ ||
    "${GRAPHENEOS[OTA_TARGET]}" != "${DEVICE_NAME}-ota_update-${VERSION[GRAPHENEOS]}" ]]; then
    echo 'Error: GrapheneOS source OTA target does not match the selected device and build.' >&2
    return 1
  fi

  if [[ ! -f "${1}" ]]; then
    echo 'Error: selected GrapheneOS source OTA is missing or is not a regular file.' >&2
    return 1
  fi
  ota_dir="$(mktemp -d "${WORKDIR}/source-ota.XXXXXX")" || return 1
  archive="${ota_dir}/${GRAPHENEOS[OTA_TARGET]}.zip"
  if cp --reflink=auto -- "${1}" "${archive}" && chmod 400 -- "${archive}" &&
    digest="$(sha256sum <"${archive}")" &&
    ROM_OTA_API_LEVEL="$(inspect_grapheneos_source_ota "${archive}" \
      "${trust_dir}/ota.x509.pem" "${trust_dir}/avb-public-key.bin" "${digest%% *}" \
      "${DEVICE_NAME}" "${VERSION[GRAPHENEOS]}")"; then
    echo "Authenticated GrapheneOS source OTA SDK level: ${ROM_OTA_API_LEVEL}"
    patch_ota_with_source "${archive}" "${trust_dir}/avb-public-key.bin" \
      "${trust_dir}/ota.x509.pem" "${digest%% *}" || status=$?
  else
    status=1
  fi
  rm -f -- "${archive}" && rmdir -- "${ota_dir}" || return 1
  return "${status}"
}
