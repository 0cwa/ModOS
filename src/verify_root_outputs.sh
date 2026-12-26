#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2024-2026 PixeneOS contributors

# Inspect the finished boot images before generating publication sidecars.
function extract_ota_boot_target() {
  local ota_path="${1}"
  local directory="${2}"
  local partitions target image_path

  [[ -f "${ota_path}" ]] || {
    echo "Error: missing OTA for boot-target inspection: ${ota_path}" >&2
    return 1
  }

  partitions="$(run_executable_tool avbroot ota list --input "${ota_path}")" ||
    return 1
  if grep -Fxq -- 'init_boot' <<<"${partitions}"; then
    target='init_boot'
  elif grep -Fxq -- 'boot' <<<"${partitions}"; then
    target='boot'
  else
    echo "Error: OTA has no boot or init_boot partition: ${ota_path}" >&2
    return 1
  fi

  mkdir -p -- "${directory}" || return 1
  if ! run_executable_tool avbroot ota extract \
    --input "${ota_path}" \
    --directory "${directory}" \
    --partition "${target}" >/dev/null; then
    return 1
  fi

  image_path="${directory}/${target}.img"
  [[ -s "${image_path}" ]] || {
    echo "Error: boot-target inspection did not extract ${target}.img." >&2
    return 1
  }

  printf '%s\n' "${target}"
}

function verify_magisk_ota() {
  local ota_path="${1}"
  local expected_preinit="${2}"
  local temp_dir target image_path magisk_info

  temp_dir="$(mktemp -d "${WORKDIR}/magisk-verify.XXXXXX")" || return 1
  target="$(extract_ota_boot_target "${ota_path}" "${temp_dir}")" || {
    rm -rf -- "${temp_dir}"
    return 1
  }
  image_path="${temp_dir}/${target}.img"

  if ! magisk_info="$(run_executable_tool avbroot boot magisk-info \
    --image "${image_path}" 2>&1)"; then
    echo "Error: OTA labeled as Magisk has no detectable Magisk boot patch." >&2
    rm -rf -- "${temp_dir}"
    return 1
  fi
  if ! grep -Fxq -- "PREINITDEVICE=${expected_preinit}" <<<"${magisk_info}"; then
    echo "Error: Magisk OTA does not contain the expected PREINITDEVICE=${expected_preinit}." >&2
    rm -rf -- "${temp_dir}"
    return 1
  fi

  # Magisk metadata alone cannot distinguish a stale APK/version. Compare the
  # actual init and compressed runtime payloads to the verified selected APK.
  if ! run_executable_tool avbroot boot unpack \
    --input "${image_path}" \
    --output-header "${temp_dir}/boot.toml" \
    --output-ramdisk-prefix "${temp_dir}/ramdisk." \
    --no-output-kernel --no-output-second --no-output-recovery-dtbo \
    --no-output-dtb --no-output-vts-signature --no-output-bootconfig --quiet ||
    ! run_executable_tool avbroot cpio unpack \
      --input "${temp_dir}/ramdisk.0" \
      --output-info "${temp_dir}/cpio.toml" \
      --output-tree "${temp_dir}/tree" --quiet ||
    ! run_magisk_artifact verify-ramdisk \
      --apk "${WORKDIR}/modules/magisk.apk" --ramdisk-dir "${temp_dir}/tree" \
      --cpio-info "${temp_dir}/cpio.toml"; then
    echo "Error: finished Magisk boot payload does not match the selected APK." >&2
    rm -rf -- "${temp_dir}"
    return 1
  fi
  rm -rf -- "${temp_dir}"

  echo "Verified Magisk boot-patch evidence in ${ota_path} (${target}, ${VERSION[MAGISK]}, PREINITDEVICE=${expected_preinit})."
}

function verify_paired_root_outputs() {
  local rootless_ota="${1}"
  local magisk_ota="${2}"
  local temp_dir rootless_dir magisk_dir
  local rootless_target magisk_target rootless_image magisk_image
  local rootless_digest magisk_digest

  temp_dir="$(mktemp -d "${WORKDIR}/root-pair-verify.XXXXXX")" || return 1
  rootless_dir="${temp_dir}/rootless"
  magisk_dir="${temp_dir}/magisk"

  rootless_target="$(extract_ota_boot_target "${rootless_ota}" "${rootless_dir}")" || {
    rm -rf -- "${temp_dir}"
    return 1
  }
  magisk_target="$(extract_ota_boot_target "${magisk_ota}" "${magisk_dir}")" || {
    rm -rf -- "${temp_dir}"
    return 1
  }

  if [[ "${rootless_target}" != "${magisk_target}" ]]; then
    echo "Error: paired outputs selected different Magisk boot targets: rootless=${rootless_target}, magisk=${magisk_target}." >&2
    rm -rf -- "${temp_dir}"
    return 1
  fi

  rootless_image="${rootless_dir}/${rootless_target}.img"
  magisk_image="${magisk_dir}/${magisk_target}.img"
  rootless_digest="$(sha256sum -- "${rootless_image}" | awk '{print $1}')"
  magisk_digest="$(sha256sum -- "${magisk_image}" | awk '{print $1}')"

  if [[ "${rootless_digest}" == "${magisk_digest}" ]]; then
    echo "Error: paired rootless and Magisk outputs have identical ${magisk_target} images." >&2
    rm -rf -- "${temp_dir}"
    return 1
  fi

  if run_executable_tool avbroot boot magisk-info \
    --image "${rootless_image}" >/dev/null 2>&1; then
    echo "Error: paired rootless output unexpectedly contains Magisk boot evidence." >&2
    rm -rf -- "${temp_dir}"
    return 1
  fi

  rm -rf -- "${temp_dir}"
  echo "Verified paired boot targets differ and the rootless ${rootless_target} has no Magisk evidence."
}

function verify_requested_root_outputs() {
  local magisk_ota

  case "${RESOLVED_ROOT_MODE}" in
    rootless)
      return 0
      ;;
    magisk)
      magisk_ota="${OUTPUTS[PATCHED_OTA]}"
      ;;
    both)
      magisk_ota="${OUTPUTS[PATCHED_OTA_MAGISK]}"
      ;;
    *)
      echo "Error: cannot verify unknown resolved root mode: ${RESOLVED_ROOT_MODE}" >&2
      return 1
      ;;
  esac

  if ! verify_magisk_ota "${magisk_ota}" "${MAGISK[PREINIT]}"; then
    rm -f -- "${magisk_ota}" "${magisk_ota}.csig"
    echo "Error: refusing to keep or publish an OTA without verified Magisk boot-patch evidence." >&2
    return 1
  fi

  if [[ "${RESOLVED_ROOT_MODE}" == both ]] &&
    ! verify_paired_root_outputs "${OUTPUTS[PATCHED_OTA_ROOTLESS]}" "${magisk_ota}"; then
    rm -f -- "${magisk_ota}" "${magisk_ota}.csig"
    echo "Error: refusing to keep or publish an invalid rootless/Magisk output pair." >&2
    return 1
  fi
}
