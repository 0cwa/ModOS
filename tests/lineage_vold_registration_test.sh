#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Exercise helper registration and the callable module API of the vold exFAT
# timeout patch. No Java, network or artifact is involved.
set -eo pipefail
source src/util_functions.sh
set -u

fixture_root="$(mktemp -d)"
trap 'rm -rf "${fixture_root}"' EXIT
WORKDIR="${fixture_root}/work"
helper_root="${fixture_root}/helper"
real_python="$(command -v python3)"
ROM_FAMILY=lineageos

ADDITIONALS[LINEAGE_VOLD_EXFAT_TIMEOUT]=false
prepare_lineage_vold_exfat_timeout_module "${helper_root}"
[[ ! -e "${helper_root}" && ! -e "${WORKDIR}" ]]

ADDITIONALS[LINEAGE_VOLD_EXFAT_TIMEOUT]=true
ROM_FAMILY=grapheneos
if prepare_lineage_vold_exfat_timeout_module 2>/dev/null; then
  echo "Error: GrapheneOS must be rejected" >&2
  exit 1
fi
[[ ! -e "${WORKDIR}" ]]
ROM_FAMILY=lineageos
prepare_lineage_vold_exfat_timeout_module "${helper_root}"
prepare_lineage_vold_exfat_timeout_module "${helper_root}"
[[ ! -e "${helper_root}" && "${PIXENEOS_ROM_FAMILY}" == lineageos ]]
python3 tools/modules/check_selection.py
[[ -f "${WORKDIR}/modules/lineage-vold-exfat-timeout.zip" ]]
[[ -f "${WORKDIR}/signatures/lineage-vold-exfat-timeout.zip.sig" ]]

# The module is part of the standard enabled-module argument list.
declare -a module_args=()
apply_rom_module_policy() { :; }
append_enabled_module_arguments module_args
printf '%s\n' "${module_args[@]}" | grep -Fxq -- '--module-lineage-vold-exfat-timeout'
printf '%s\n' "${module_args[@]}" | grep -Fxq -- '--module-lineage-vold-exfat-timeout-sig'

echo "vold exFAT timeout helper registration behavior passed"
