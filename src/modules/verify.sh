#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2024-2026 PixeneOS contributors

# Inspect finished images before the paired outputs get publication sidecars.
function verify_requested_module_outputs() {
  verify_requested_boot_animation_outputs || return 1
  verify_requested_nightzuku_outputs || return 1
}

function _module_output_paths() {
  local -n paths="$1"
  case "${RESOLVED_ROOT_MODE}" in
    rootless|magisk) paths=("${OUTPUTS[PATCHED_OTA]}") ;;
    both) paths=("${OUTPUTS[PATCHED_OTA_ROOTLESS]}" "${OUTPUTS[PATCHED_OTA_MAGISK]}") ;;
    *)
      echo "Error: cannot verify $2 for root mode: ${RESOLVED_ROOT_MODE}" >&2
      return 1
      ;;
  esac
}

# The configured provider and APK on disk must agree. Check the finished
# product image, not just the input lock or the module-selection fingerprint.
function verify_requested_nightzuku_outputs() (
  [[ "${ADDITIONALS[SHIZUKU]}" == true && "${SHIZUKU_PROVIDER}" == nightzuku ]] || return 0
  local lock expected temp_dir ota_path apk actual
  local -a ota_paths=()
  lock="$(shizuku_provider_lock)" || return 1
  expected="$(python3 - "$lock" <<'PYLOCK'
import json
import re
import sys
with open(sys.argv[1], encoding="utf-8") as stream:
    lock = json.load(stream)
(apk,) = (a for module in lock["modules"] for a in module["artifacts"] if a["id"] == "manager-apk")
assert re.fullmatch(r"[a-f0-9]{64}", apk["sha256"])
print(apk["sha256"])
PYLOCK
  )" || return 1
  _module_output_paths ota_paths Nightzuku || return 1

  for ota_path in "${ota_paths[@]}"; do
    temp_dir="$(mktemp -d "${WORKDIR}/nightzuku-verify.XXXXXX")" || return 1
    trap 'rm -rf -- "${temp_dir}"' EXIT
    apk="${temp_dir}/fs_tree/app/Shizuku/Shizuku.apk"
    if ! run_executable_tool avbroot ota extract --input "${ota_path}" \
      --directory "${temp_dir}" --partition product >/dev/null ||
      ! run_executable_tool afsr unpack --input "${temp_dir}/product.img" \
        --output-metadata "${temp_dir}/fs_metadata.toml" --output-tree "${temp_dir}/fs_tree" ||
      [[ ! -f "${apk}" || -L "${apk}" ]] ||
      ! actual="$(sha256sum -- "${apk}")" || [[ "${actual%% *}" != "${expected}" ]]; then
      echo "Error: refusing to publish an OTA without the selected Nightzuku APK: ${ota_path}" >&2
      return 1
    fi
    echo "Verified locked Nightzuku APK in finished OTA: ${ota_path}"
    rm -rf -- "${temp_dir}"
    trap - EXIT
  done
)

function verify_boot_animation_ota() {
  local ota_path="${1}"
  local temp_dir payload_path dark_payload_path ota_abs
  local extract_dir unpack_dir image_path raw_image

  [[ -f "${ota_path}" ]] || {
    echo "Error: missing OTA for boot-animation inspection: ${ota_path}" >&2
    return 1
  }

  _resolve_boot_animation_payloads || return 1
  payload_path="${BOOT_ANIMATION_LIGHT_PAYLOAD}"
  dark_payload_path="${BOOT_ANIMATION_DARK_PAYLOAD}"
  temp_dir="$(mktemp -d "${WORKDIR}/boot-animation-verify.XXXXXX")" || return 1
  temp_dir="$(realpath -- "${temp_dir}")" || return 1
  ota_abs="$(realpath -- "${ota_path}")" || {
    rm -rf -- "${temp_dir}"
    return 1
  }

  extract_dir="${temp_dir}/extract-product"
  unpack_dir="${temp_dir}/unpack-product"
  mkdir -p -- "${extract_dir}" "${unpack_dir}" || {
    rm -rf -- "${temp_dir}"
    return 1
  }

  if ! run_executable_tool avbroot ota extract \
    --input "${ota_abs}" \
    --directory "${extract_dir}" \
    --partition product >/dev/null; then
    rm -rf -- "${temp_dir}"
    return 1
  fi

  image_path="${extract_dir}/product.img"
  [[ -s "${image_path}" ]] || {
    echo "Error: boot-animation verification did not extract product.img." >&2
    rm -rf -- "${temp_dir}"
    return 1
  }
  image_path="$(realpath -- "${image_path}")" || {
    rm -rf -- "${temp_dir}"
    return 1
  }

  raw_image="${unpack_dir}/raw.img"
  if ! run_executable_tool avbroot avb unpack --quiet \
    --input "${image_path}" \
    --output-info "${unpack_dir}/avb.toml" \
    --output-raw "${raw_image}" ||
    ! run_executable_tool afsr unpack --input "${raw_image}" \
      --output-metadata "${unpack_dir}/fs_metadata.toml" \
      --output-tree "${unpack_dir}/fs_tree"; then
    rm -rf -- "${temp_dir}"
    return 1
  fi

  if ! python3 src/boot_animation.py verify-runtime \
    "${payload_path}" \
    "${dark_payload_path}" \
    "${unpack_dir}/fs_tree/media/bootanimation.zip" \
    "${unpack_dir}/fs_tree/media/bootanimation-dark.zip"; then
    rm -rf -- "${temp_dir}"
    return 1
  fi

  rm -rf -- "${temp_dir}"
  echo "Verified custom boot animation in finished OTA product image: ${ota_path}"
}

function verify_requested_boot_animation_outputs() {
  local -a ota_paths=()
  local ota_path

  [[ "${ADDITIONALS[BOOT_ANIMATION]}" == 'true' ]] || return 0

  _module_output_paths ota_paths "boot animation" || return 1

  for ota_path in "${ota_paths[@]}"; do
    if ! verify_boot_animation_ota "${ota_path}"; then
      rm -f -- "${ota_path}" "${ota_path}.csig"
      echo "Error: refusing to keep or publish an OTA without verified custom boot animation." >&2
      return 1
    fi
  done
}
