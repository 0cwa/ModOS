#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2024-2026 PixeneOS contributors

# Declare associative arrays and variables
declare -A ADDITIONALS
declare -A AVBROOT
declare -A GRAPHENEOS
declare -A KEYS
declare -A MAGISK
declare -A OUTPUTS
declare -A ROM_PROFILE
declare -A VERSION
declare -A DECLARATION_CALLER_PRESENT

_declarations_source_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
source "${_declarations_source_dir}/config_schema.sh" || return 1
source "${_declarations_source_dir}/logger.sh"

config_schema_capture_caller

# Build Specifications
ARCH="x86_64-unknown-linux-gnu" # for Linux
# ARCH="universal-apple-darwin" # for macOS
# ARCH="x86_64-pc-windows-msvc" # for Windows

# Initial setup environment variables
CLEANUP="${CLEANUP:-'false'}"                # Clean up after the script finishes

config_schema_apply_defaults || return 1

MODULE_SELECTION_FINGERPRINT="${MODULE_SELECTION_FINGERPRINT:-}"
RESOLVED_ROOT_MODE="${RESOLVED_ROOT_MODE:-}"
MODULE_SELECTION_FINGERPRINT_ROOTLESS="${MODULE_SELECTION_FINGERPRINT_ROOTLESS:-}"
MODULE_SELECTION_FINGERPRINT_MAGISK="${MODULE_SELECTION_FINGERPRINT_MAGISK:-}"
ROM_OTA_SHA256="${ROM_OTA_SHA256:-}"
ROM_OTA_API_LEVEL="${ROM_OTA_API_LEVEL:-}"
WORKDIR=".tmp"

# GitHub variables
DOMAIN="https://github.com"
# Release asset owner/repository. Resolved at use time so env.toml values loaded
# after this file, GitHub Actions context, and defaults all participate safely.
PIXENEOS_RELEASE_OWNER="${PIXENEOS_RELEASE_OWNER:-}"
PIXENEOS_RELEASE_REPOSITORY="${PIXENEOS_RELEASE_REPOSITORY:-}"
PIXENEOS_RELEASE_BASE_URL="${PIXENEOS_RELEASE_BASE_URL:-}"
PIXENEOS_AVBROOT_SETUP_SOURCE="${PIXENEOS_AVBROOT_SETUP_SOURCE:-}"
# Workflow-only explicit development selector; normal builds leave it empty.
PIXENEOS_DEVELOPMENT_PROFILE="${PIXENEOS_DEVELOPMENT_PROFILE:-}"

# Application version variables
source "${_declarations_source_dir}/modules/versions.sh" || return 1
unset _declarations_source_dir
VERSION[AVBROOT_SETUP]="cb1e3eec40aff7ab8c37ad72b721dd870b70c5cd" # Native adapters, signed microG, reviewed publisher key rotation
VERSION[GRAPHENEOS]="${VERSION[GRAPHENEOS]:-}"
VERSION[MAGISK]="${VERSION[MAGISK]:-}"

# Magisk
MAGISK[URL]="${DOMAIN}/${MAGISK[REPOSITORY]}"

# Keys
KEYS[AVB]="${KEYS[AVB]:-avb.key}"
KEYS[AVB_BASE64]="${KEYS[AVB_BASE64]:-''}"
KEYS[CERT_OTA]="${KEYS[CERT_OTA]:-ota.crt}"
KEYS[CERT_OTA_BASE64]="${KEYS[CERT_OTA_BASE64]:-''}"
KEYS[OTA]="${KEYS[OTA]:-ota.key}"
KEYS[OTA_BASE64]="${KEYS[OTA_BASE64]:-''}"
KEYS[PKMD]="${KEYS[PKMD]:-avb_pkmd.bin}"

# Compatibility keys retained for existing callers. resolve_rom_profile fills
# these through the common ROM capability profile.
# TODO: Track a follow-up issue to rename these GRAPHENEOS keys to ROM-neutral
# names across the OTA fetcher, verifier, workflow exports, and phase 3 tests.
GRAPHENEOS[OTA_BASE_URL]="${GRAPHENEOS[OTA_BASE_URL]:-}"
GRAPHENEOS[UPDATE_CHANNEL]="${GRAPHENEOS[UPDATE_CHANNEL]:-}"
GRAPHENEOS[UPDATE_TYPE]="${GRAPHENEOS[UPDATE_TYPE]:-}"
GRAPHENEOS[OTA_URL]="${GRAPHENEOS[OTA_URL]:-}"
GRAPHENEOS[OTA_TARGET]="${GRAPHENEOS[OTA_TARGET]:-}"

# Tools
ADDITIONALS[AVBROOT]="${ADDITIONALS_AVBROOT:-${ADDITIONALS[AVBROOT]:-true}}" # Android Verified Boot Root
ADDITIONALS[CUSTOTA_TOOL]="${ADDITIONALS_CUSTOTA_TOOL:-${ADDITIONALS[CUSTOTA_TOOL]:-true}}" # Custom OTA Tool
ADDITIONALS[MY_AVBROOT_SETUP]="${ADDITIONALS_MY_AVBROOT_SETUP:-${ADDITIONALS[MY_AVBROOT_SETUP]:-true}}" # My AVBRoot setup
ADDITIONALS[MAS_COMPATIBLE_SEPOLICY]="${ADDITIONALS_MAS_COMPATIBLE_SEPOLICY:-false}" # Compatible SELinux policy

ADDITIONALS[ROOT]="${ADDITIONALS_ROOT:-false}"   # Only Magisk is supported
ADDITIONALS[RETRY]="${ADDITIONALS[RETRY]:-true}" # Auto download signatures
ADDITIONALS[DEBUG]="${ADDITIONALS_DEBUG:-false}" # Enable unauthorized ADB

# Outputs
OUTPUTS[PATCHED_OTA]="${OUTPUTS[PATCHED_OTA]:-}"
OUTPUTS[PATCHED_OTA_ROOTLESS]="${OUTPUTS[PATCHED_OTA_ROOTLESS]:-}"
OUTPUTS[PATCHED_OTA_MAGISK]="${OUTPUTS[PATCHED_OTA_MAGISK]:-}"
OUTPUTS[OTA_METADATA_ROOTLESS]="${OUTPUTS[OTA_METADATA_ROOTLESS]:-}"
OUTPUTS[OTA_METADATA_MAGISK]="${OUTPUTS[OTA_METADATA_MAGISK]:-}"
