#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 PixeneOS contributors

# Registered by config_schema.sh in historical TOML order.
_config_schema_define afsr 'ADDITIONALS[AFSR]' build boolean \
  ADDITIONALS array AFSR ADDITIONALS_AFSR true true caller-or-existing-or-default
_config_schema_define alterinstaller 'ADDITIONALS[ALTERINSTALLER]' build boolean \
  ADDITIONALS array ALTERINSTALLER ADDITIONALS_ALTERINSTALLER true true caller-or-existing-or-default
# The requested default retains BCR on LineageOS; the resolved ROM policy
# excludes it from GrapheneOS before acquisition, patching and fingerprinting.
_config_schema_define bcr 'ADDITIONALS[BCR]' build boolean \
  ADDITIONALS array BCR ADDITIONALS_BCR true true caller-or-existing-or-default
_config_schema_define custota 'ADDITIONALS[CUSTOTA]' build boolean \
  ADDITIONALS array CUSTOTA ADDITIONALS_CUSTOTA true true caller-or-existing-or-default
_config_schema_define msd 'ADDITIONALS[MSD]' build boolean \
  ADDITIONALS array MSD ADDITIONALS_MSD true true caller-or-existing-or-default
_config_schema_define oemunlockonboot 'ADDITIONALS[OEMUNLOCKONBOOT]' build boolean \
  ADDITIONALS array OEMUNLOCKONBOOT ADDITIONALS_OEMUNLOCKONBOOT true true caller-or-existing-or-default
_config_schema_define microg 'ADDITIONALS[MICROG]' build boolean \
  ADDITIONALS array MICROG ADDITIONALS_MICROG false true caller-or-existing-or-default
_config_schema_define disable_system_updater 'ADDITIONALS[DISABLE_SYSTEM_UPDATER]' build boolean \
  ADDITIONALS array DISABLE_SYSTEM_UPDATER ADDITIONALS_DISABLE_SYSTEM_UPDATER false true caller-or-existing-or-default
_config_schema_define microg_spoof_patch 'ADDITIONALS[MICROG_SPOOF_PATCH]' build boolean \
  ADDITIONALS array MICROG_SPOOF_PATCH ADDITIONALS_MICROG_SPOOF_PATCH false true caller-or-existing-or-default
_config_schema_define boot_animation 'ADDITIONALS[BOOT_ANIMATION]' build boolean \
  ADDITIONALS array BOOT_ANIMATION ADDITIONALS_BOOT_ANIMATION true true caller-or-existing-or-default
_config_schema_define compatible_sepolicy_patching 'ADDITIONALS[MAS_COMPATIBLE_SEPOLICY]' build boolean \
  ADDITIONALS array MAS_COMPATIBLE_SEPOLICY ADDITIONALS_MAS_COMPATIBLE_SEPOLICY false true caller-or-existing-or-default
# Read legacy false values so existing configuration files can still be built.
_config_schema_define fdroid_privileged_extension \
  'ADDITIONALS[FDROID_PRIVILEGED_EXTENSION]' build boolean \
  ADDITIONALS array FDROID_PRIVILEGED_EXTENSION \
  ADDITIONALS_FDROID_PRIVILEGED_EXTENSION false false caller-or-existing-or-default
_config_schema_define shizuku 'ADDITIONALS[SHIZUKU]' build boolean \
  ADDITIONALS array SHIZUKU ADDITIONALS_SHIZUKU true true caller-or-existing-or-default
_config_schema_define shizuku_provider SHIZUKU_PROVIDER build string \
  SHIZUKU_PROVIDER scalar '' MODOS_SHIZUKU_PROVIDER official true caller-or-default
_config_schema_define snatchlock 'ADDITIONALS[SNATCHLOCK]' build boolean \
  ADDITIONALS array SNATCHLOCK ADDITIONALS_SNATCHLOCK false true caller-or-existing-or-default
_config_schema_define exfatprogs_fsck 'ADDITIONALS[EXFATPROGS_FSCK]' build boolean \
  ADDITIONALS array EXFATPROGS_FSCK ADDITIONALS_EXFATPROGS_FSCK false true caller-or-existing-or-default
_config_schema_define fsck_sysfs_sepolicy 'ADDITIONALS[FSCK_SYSFS_SEPOLICY]' build boolean \
  ADDITIONALS array FSCK_SYSFS_SEPOLICY ADDITIONALS_FSCK_SYSFS_SEPOLICY false true caller-or-existing-or-default
