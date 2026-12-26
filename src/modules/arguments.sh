#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2024-2026 PixeneOS contributors

# Append enabled my-avbroot-setup modules while preserving the historical
# argument order: all module archives first, followed by their signatures.
function append_enabled_module_arguments() {
  apply_rom_module_policy || return 1
  local args_name="${1}"
  local -n args_ref="${args_name}"
  local entry module flag
  local -a enabled_modules=()
  local -a module_entries=(
    "custota:CUSTOTA"
    "msd:MSD"
    "bcr:BCR"
    "oemunlockonboot:OEMUNLOCKONBOOT"
    "alterinstaller:ALTERINSTALLER"
    "disable-system-updater:DISABLE_SYSTEM_UPDATER"
    "microg-spoof-patch:MICROG_SPOOF_PATCH"
    "boot-animation:BOOT_ANIMATION"
    "shizuku:SHIZUKU"
    "snatchlock:SNATCHLOCK"
    "fsck-sysfs-sepolicy:FSCK_SYSFS_SEPOLICY"
    "exfatprogs-fsck:EXFATPROGS_FSCK"
  )

  for entry in "${module_entries[@]}"; do
    module="${entry%%:*}"
    flag="${entry#*:}"

    if [[ "${ADDITIONALS[${flag}]}" == 'true' ]]; then
      enabled_modules+=("${module}")
    fi
  done

  for module in "${enabled_modules[@]}"; do
    if [[ "${module}" == msd && "${ROM_FAMILY}" == lineageos &&
      "${DEVICE_NAME:-}" == pdx235 ]]; then
      args_ref+=("--module-msd-pdx235" "${WORKDIR}/modules/msd.zip")
    else
      args_ref+=("--module-${module}" "${WORKDIR}/modules/${module}.zip")
    fi
  done

  for module in "${enabled_modules[@]}"; do
    if [[ "${module}" == msd && "${ROM_FAMILY}" == lineageos &&
      "${DEVICE_NAME:-}" == pdx235 ]]; then
      args_ref+=("--module-msd-pdx235-sig" "${WORKDIR}/signatures/msd.zip.sig")
    else
      args_ref+=("--module-${module}-sig" "${WORKDIR}/signatures/${module}.zip.sig")
    fi
  done
}
