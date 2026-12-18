#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2024-2026 PixeneOS contributors

set -eo pipefail

fail() {
  echo "$*" >&2
  exit 1
}

assert_module_config() {
  local module="${1}"
  local scalar="${2}"
  local actual

  actual="$(
    env -u "${scalar}" bash -c '
      source src/declarations.sh
      printf "%s" "${ADDITIONALS[$1]}"
    ' _ "${module}"
  )"
  [[ "${actual}" == "true" ]] ||
    fail "${module}: expected default true, got ${actual}"

  actual="$(
    env "${scalar}=false" bash -c '
      source src/declarations.sh
      printf "%s" "${ADDITIONALS[$1]}"
    ' _ "${module}"
  )"
  [[ "${actual}" == "false" ]] ||
    fail "${module}: expected ${scalar}=false override, got ${actual}"

  actual="$(
    env -u "${scalar}" bash -c '
      declare -A ADDITIONALS
      ADDITIONALS[$1]=false
      source src/declarations.sh
      printf "%s" "${ADDITIONALS[$1]}"
    ' _ "${module}"
  )"
  [[ "${actual}" == "false" ]] ||
    fail "${module}: expected associative-array fallback false, got ${actual}"
}

assert_default_off_module_config() {
  local module="${1}"
  local scalar="${2}"
  local actual

  actual="$(
    env -u "${scalar}" bash -c '
      source src/declarations.sh
      printf "%s" "${ADDITIONALS[$1]}"
    ' _ "${module}"
  )"
  [[ "${actual}" == "false" ]] ||
    fail "${module}: expected default false, got ${actual}"

  actual="$(
    env "${scalar}=true" bash -c '
      source src/declarations.sh
      printf "%s" "${ADDITIONALS[$1]}"
    ' _ "${module}"
  )"
  [[ "${actual}" == "true" ]] ||
    fail "${module}: expected ${scalar}=true override, got ${actual}"

  actual="$(
    env -u "${scalar}" bash -c '
      declare -A ADDITIONALS
      ADDITIONALS[$1]=true
      source src/declarations.sh
      printf "%s" "${ADDITIONALS[$1]}"
    ' _ "${module}"
  )"
  [[ "${actual}" == "true" ]] ||
    fail "${module}: expected associative-array fallback true, got ${actual}"
}

assert_module_config ALTERINSTALLER ADDITIONALS_ALTERINSTALLER
assert_module_config BCR ADDITIONALS_BCR
assert_module_config CUSTOTA ADDITIONALS_CUSTOTA
assert_module_config MSD ADDITIONALS_MSD
assert_module_config OEMUNLOCKONBOOT ADDITIONALS_OEMUNLOCKONBOOT
assert_default_off_module_config \
  FDROID_PRIVILEGED_EXTENSION \
  ADDITIONALS_FDROID_PRIVILEGED_EXTENSION

# Hosted noninteractive runs pass a scalar alias, not a TOML setting.
for variant in official nightzuku; do
  actual="$(env -u SHIZUKU_PROVIDER MODOS_SHIZUKU_PROVIDER="$variant" INTERACTIVE_MODE=false bash -c '
    source src/declarations.sh
    source src/declarations.sh
    printf "%s" "$SHIZUKU_PROVIDER"
  ')"
  [[ "$actual" == "$variant" ]] || fail "hosted provider $variant became $actual"
done

# Fake the OTA extractor and filesystem reader, not the digest check.
(
  source src/util_functions.sh
  WORKDIR="$(mktemp -d)"
  trap 'rm -rf -- "$WORKDIR"' EXIT
  SHIZUKU_PROVIDER=nightzuku
  ADDITIONALS[SHIZUKU]=true
  RESOLVED_ROOT_MODE=both
  OUTPUTS[PATCHED_OTA_ROOTLESS]="$WORKDIR/rootless.zip"
  OUTPUTS[PATCHED_OTA_MAGISK]="$WORKDIR/magisk.zip"
  printf '%s' nightzuku >"${OUTPUTS[PATCHED_OTA_ROOTLESS]}"
  printf '%s' official >"${OUTPUTS[PATCHED_OTA_MAGISK]}"
  hash="$(printf '%s' nightzuku | sha256sum)"
  printf '{"modules":[{"artifacts":[{"id":"manager-apk","sha256":"%s"}]}]}' "${hash%% *}" >"$WORKDIR/lock.json"
  shizuku_provider_lock() { printf '%s\n' "$WORKDIR/lock.json"; }
  run_executable_tool() {
    case "$1" in
      avbroot) cp -- "$5" "$7/product.img" ;;
      afsr) mkdir -p -- "$8/app/Shizuku"; cp -- "$4" "$8/app/Shizuku/Shizuku.apk" ;;
      *) return 1 ;;
    esac
  }
  if verify_requested_nightzuku_outputs; then
    fail "Nightzuku verification accepted an official APK in the Magisk output"
  fi
  printf '%s' nightzuku >"${OUTPUTS[PATCHED_OTA_MAGISK]}"
  verify_requested_nightzuku_outputs || fail "Nightzuku verification rejected both reviewed APKs"
)

echo "declarations configuration tests passed"
