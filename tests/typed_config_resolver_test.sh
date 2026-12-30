#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2024-2026 PixeneOS contributors

set -euo pipefail

REPO_ROOT="$(pwd -P)"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf -- "${TEST_ROOT}"' EXIT

source src/util_functions.sh

fail() {
  echo "$*" >&2
  exit 1
}

assert_equals() {
  local expected="${1}"
  local actual="${2}"
  local context="${3}"
  [[ "${actual}" == "${expected}" ]] ||
    fail "${context}: expected <${expected}>, got <${actual}>"
}

assert_rejected() {
  local config="${1}"
  local case_name="${2}"
  local tmpdir="${TEST_ROOT}/${case_name}"
  local status=0
  mkdir -p "${tmpdir}"
  printf '%s\n' "${config}" >"${tmpdir}/env.toml"
  (cd "${tmpdir}" && check_toml_env >/dev/null 2>&1) || status=$?
  [[ "${status}" -ne 0 ]] || fail "${case_name}: malformed config was accepted"
}

test_current_legacy_env() (
  local tmpdir="${TEST_ROOT}/legacy"
  mkdir -p "${tmpdir}"
  printf '%s\n' \
    '[device]' \
    'DEVICE_NAME = "legacy-device"' \
    "'GRAPHENEOS[UPDATE_CHANNEL]' = \"stable\"" \
    'ROOT = "true"' \
    "'ADDITIONALS[AFSR]' = \"false\"" \
    'PIXENEOS_RELEASE_BASE_URL = "https://example.test/releases"' \
    >"${tmpdir}/env.toml"

  (
    cd "${tmpdir}"
    check_toml_env >/dev/null
    assert_equals legacy-device "${DEVICE_NAME}" "legacy device"
    assert_equals stable "${GRAPHENEOS[UPDATE_CHANNEL]}" "legacy update channel"
    assert_equals true "${ADDITIONALS[ROOT]}" "legacy root"
    assert_equals false "${ADDITIONALS[AFSR]}" "legacy AFSR"
    assert_equals https://example.test/releases "${PIXENEOS_RELEASE_BASE_URL}" \
      "legacy release URL"
  )
)

test_section_semantics() (
  local tmpdir="${TEST_ROOT}/sections"
  mkdir -p "${tmpdir}"
  printf '%s\n' \
    '[device]' \
    'DEVICE_NAME = "section-device"' \
    'ROM_FAMILY = "grapheneos"' \
    "'GRAPHENEOS[UPDATE_CHANNEL]' = \"beta\"" \
    '[build]' \
    'ROOT = false' \
    'ROOT_MODE = "both"' \
    "'ADDITIONALS[MICROG]' = true" \
    "'ADDITIONALS[DISABLE_SYSTEM_UPDATER]' = true" \
    "'ADDITIONALS[AFSR]' = false" \
    "'ADDITIONALS[BOOT_ANIMATION]' = false" \
    'MAGISK_PREINIT = "sda10"' \
    'MAGISK_VERSION = "v31.1"' \
    'MAGISK_APK_SHA256 = "89cefac0a318afa39fb3880c45c87b036c05bc1ebf02a7a715b7f8d7c26ac6e7"' \
    'FORCE_UPDATE = true' \
    '[github]' \
    'PIXENEOS_RELEASE_OWNER = ""' \
    'PIXENEOS_RELEASE_REPOSITORY = "fixture"' \
    >"${tmpdir}/env.toml"

  (
    cd "${tmpdir}"
    check_toml_env >/dev/null
    assert_equals section-device "${DEVICE_NAME}" "device section"
    assert_equals grapheneos "${ROM_FAMILY}" "device ROM family"
    assert_equals beta "${GRAPHENEOS[UPDATE_CHANNEL]}" "device channel"
    assert_equals false "${ADDITIONALS[ROOT]}" "build root"
    assert_equals both "${ROOT_MODE}" "build root mode"
    assert_equals v31.1 "${VERSION[MAGISK]}" "build Magisk version"
    assert_equals 89cefac0a318afa39fb3880c45c87b036c05bc1ebf02a7a715b7f8d7c26ac6e7 \
      "${MAGISK_APK_SHA256}" "build Magisk APK digest"
    assert_equals true "${ADDITIONALS[MICROG]}" "build microG"
    assert_equals true "${ADDITIONALS[DISABLE_SYSTEM_UPDATER]}" "build updater removal"
    assert_equals false "${ADDITIONALS[AFSR]}" "build AFSR"
    assert_equals false "${ADDITIONALS[BOOT_ANIMATION]}" "build custom animation opt-out"
    assert_equals true "${FORCE_UPDATE}" "build force update"
    assert_equals '' "${PIXENEOS_RELEASE_OWNER}" "explicit empty GitHub value"
    assert_equals true "${TOML_CONFIG_PRESENT[release_owner]}" \
      "explicit empty presence"
  )
)

test_local_update_channel() (
  local config="${TEST_ROOT}/channel.toml"
  unset GRAPHENEOS_UPDATE_CHANNEL
  printf '%s\n' '[device]' 'DEVICE_NAME = "shiba"' 'ROM_FAMILY = "grapheneos"' \
    "'GRAPHENEOS[UPDATE_CHANNEL]' = \"beta\"" >"${config}"
  check_toml_env "${config}" >/dev/null

  # main.sh resolves the profile before get_latest_version resolves it again.
  curl() {
    assert_equals "https://releases.grapheneos.org/shiba-beta" "${!#}" "local metadata request"
    printf '%s\n' '2026071700 1784260800'
  }
  resolve_rom_profile
  get_latest_version >/dev/null
  assert_equals beta "${GRAPHENEOS[UPDATE_CHANNEL]}" "selected channel"

  GRAPHENEOS_UPDATE_CHANNEL=alpha
  resolve_rom_profile
  assert_equals alpha "${GRAPHENEOS[UPDATE_CHANNEL]}" "caller overrides TOML"
  GRAPHENEOS_UPDATE_CHANNEL=''
  resolve_rom_profile
  assert_equals stable "${GRAPHENEOS[UPDATE_CHANNEL]}" "empty caller uses the ROM default"
  unset GRAPHENEOS_UPDATE_CHANNEL

  printf '%s\n' '[device]' "'GRAPHENEOS[UPDATE_CHANNEL]' = \"bad channel\"" >"${config}"
  check_toml_env "${config}" >/dev/null
  if resolve_rom_profile; then
    fail "invalid local channel silently fell back to the default"
  fi

  # Reload the shipped example after an explicit selection. It should leave
  # the channel to the ROM even when a caller changes the target.
  check_toml_env "${REPO_ROOT}/env.toml" >/dev/null
  resolve_rom_profile
  assert_equals stable "${GRAPHENEOS[UPDATE_CHANNEL]}" "GrapheneOS example channel"

  local channel
  channel="$(env ROM_FAMILY=lineageos DEVICE_NAME=pdx235 bash -euo pipefail -c '
    source src/util_functions.sh
    check_toml_env >/dev/null
    resolve_rom_profile
    printf "%s" "${GRAPHENEOS[UPDATE_CHANNEL]}"
  ')"
  assert_equals nightly "${channel}" "LineageOS override of the shipped example"
)

test_local_compatible_sepolicy() (
  local config="${TEST_ROOT}/policy.toml"
  unset ADDITIONALS_MAS_COMPATIBLE_SEPOLICY
  printf '%s\n' '[device]' 'DEVICE_NAME = "pdx235"' 'ROM_FAMILY = "lineageos"' \
    '[build]' "'ADDITIONALS[MSD]' = false" "'ADDITIONALS[MAS_COMPATIBLE_SEPOLICY]' = false" >"${config}"
  check_toml_env "${config}" >/dev/null
  resolve_rom_profile
  assert_equals false "${ADDITIONALS[MAS_COMPATIBLE_SEPOLICY]}" "LineageOS explicit opt-out"

  ADDITIONALS[MSD]=true
  resolve_rom_profile
  assert_equals true "${ADDITIONALS[MAS_COMPATIBLE_SEPOLICY]}" "pdx235 MSD requires compatible policy"
  ADDITIONALS[MSD]=false
  resolve_rom_profile
  assert_equals false "${ADDITIONALS[MAS_COMPATIBLE_SEPOLICY]}" "restore recipe after MSD override"

  printf '%s\n' '[device]' 'DEVICE_NAME = "shiba"' 'ROM_FAMILY = "grapheneos"' \
    '[build]' "'ADDITIONALS[MAS_COMPATIBLE_SEPOLICY]' = true" >"${config}"
  check_toml_env "${config}" >/dev/null
  resolve_rom_profile
  assert_equals true "${ADDITIONALS[MAS_COMPATIBLE_SEPOLICY]}" "GrapheneOS explicit opt-in"
  ADDITIONALS_MAS_COMPATIBLE_SEPOLICY=false resolve_rom_profile
  assert_equals false "${ADDITIONALS[MAS_COMPATIBLE_SEPOLICY]}" "caller overrides recipe"
  resolve_rom_profile
  assert_equals true "${ADDITIONALS[MAS_COMPATIBLE_SEPOLICY]}" "restore recipe after caller override"
  printf '%s\n' '[device]' 'ROM_FAMILY = "grapheneos"' >"${config}"
  check_toml_env "${config}" >/dev/null
  resolve_rom_profile
  assert_equals false "${ADDITIONALS[MAS_COMPATIBLE_SEPOLICY]}" "omission restores GrapheneOS default"
)

test_precedence_and_omission() (
  local tmpdir="${TEST_ROOT}/precedence"
  mkdir -p "${tmpdir}"
  printf '%s\n' '[build]' "'ADDITIONALS[AFSR]' = false" >"${tmpdir}/env.toml"

  (
    cd "${tmpdir}"
    check_toml_env >/dev/null
    assert_equals false "$(toml_resolve_value afsr declaration-default)" \
      "validated config over declaration default"
  )

  rm -f "${tmpdir}/env.toml"
  (
    cd "${tmpdir}"
    check_toml_env >/dev/null
    assert_equals declaration-default "$(toml_resolve_value afsr declaration-default)" \
      "omitted input preserves declaration default"
    assert_equals true "$(toml_resolve_value boot_animation)" \
      "omitted boot animation must use default-on contract"
    [[ -z "${TOML_CONFIG_PRESENT[afsr]+x}" ]] ||
      fail "omitted AFSR was reported as present"
  )

  printf '%s\n' '[build]' "'ADDITIONALS[AFSR]' = true" >"${tmpdir}/env.toml"
  env REPO_ROOT="${REPO_ROOT}" CONFIG_ROOT="${tmpdir}" \
    ADDITIONALS_AFSR=false bash -c '
      source "${REPO_ROOT}/src/util_functions.sh"
      cd "${CONFIG_ROOT}"
      check_toml_env >/dev/null
      [[ "$(toml_resolve_value afsr declaration-default)" == false ]]
    '
)

test_rejections() {
  assert_rejected '[unknown]'$'\n''ROOT = false' unknown-section
  assert_rejected '[build]'$'\n''UNKNOWN = false' unknown-key
  assert_rejected '[build]'$'\n''ROOT = "yes"' malformed-boolean
  assert_rejected '[build]'$'\n''ROOT = false'$'\n''ROOT = true' duplicate-key
  assert_rejected '[device]'$'\n''DEVICE_NAME = true' unquoted-string
  assert_rejected '[device]'$'\n''DEVICE_NAME = "unterminated' malformed-string
}

test_local_default_matches_shared_scheduled_settings() (
  local key
  local -A shiba=()

  check_toml_env "${REPO_ROOT}/.github/schedules/grapheneos-shiba.toml" >/dev/null
  for key in "${!TOML_CONFIG_VALUES[@]}"; do
    if [[ "${CONFIG_SCHEMA_SECTION[${key}]}" == build && "${key}" != magisk_preinit ]]; then
      shiba[${key}]="${TOML_CONFIG_VALUES[${key}]}"
    fi
  done

  check_toml_env "${REPO_ROOT}/.github/schedules/lineageos-pdx235.toml" >/dev/null
  local -A shared=()
  for key in "${!shiba[@]}"; do
    if toml_config_has "${key}" && [[ "${TOML_CONFIG_VALUES[${key}]}" == "${shiba[${key}]}" ]]; then
      shared[${key}]="${shiba[${key}]}"
    fi
  done

  # Hosted OTAs deliberately select Nightzuku; local builds still opt in.
  unset 'shared[shizuku_provider]'
  check_toml_env "${REPO_ROOT}/env.toml" >/dev/null
  assert_equals official "$(config_schema_resolve_value shizuku_provider)" "local Shizuku provider"
  for key in "${!shared[@]}"; do
    assert_equals "${shared[${key}]}" "$(config_schema_resolve_value "${key}")" "shared build setting ${key}"
  done

  resolve_root_mode >/dev/null
  assert_equals shiba "${DEVICE_NAME}" "local default device"
  assert_equals shiba:sda10 "${DEVICES}" "multi-device fallback uses the reviewed device"
  assert_equals sda10 "${MAGISK[PREINIT]}" "local shiba preinit device"
  assert_equals both "${RESOLVED_ROOT_MODE}" "local OTA pair"
  assert_equals true "${ADDITIONALS[SHIZUKU]}" "local Shizuku selection"
  assert_equals false "${ADDITIONALS[SNATCHLOCK]}" "local SnatchLock pilot is opt-in"
  assert_equals true "${ADDITIONALS[DISABLE_SYSTEM_UPDATER]}" "local stock updater removal"
  assert_equals local-unpublished "${OUTPUT_SCOPE}" "local output scope"
)

test_shizuku_default_and_override() (
  TOML_CONFIG_PRESENT=()
  TOML_CONFIG_VALUES=()
  DECLARATION_CALLER_PRESENT=()
  unset ADDITIONALS_SHIZUKU
  assert_equals true "$(config_schema_resolve_value shizuku)" "unattended Shizuku default"
  ADDITIONALS_SHIZUKU=false
  DECLARATION_CALLER_PRESENT[shizuku]=true
  assert_equals false "$(config_schema_resolve_value shizuku)" "explicit Shizuku opt-out"
)

test_current_legacy_env
test_section_semantics
test_local_update_channel
test_local_compatible_sepolicy
test_precedence_and_omission
test_rejections
test_local_default_matches_shared_scheduled_settings
test_shizuku_default_and_override

echo "typed config resolver tests passed"
