#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2024-2026 PixeneOS contributors

set -eo pipefail

source src/util_functions.sh

set -u

TEST_ROOT="$(mktemp -d)"
trap 'rm -rf "${TEST_ROOT}"' EXIT

declare -a CAPTURED_ARGS=()
declare -a EXPECTED_ARGS=()
declare -a PREPARE_STAGES=()
PREPARE_FAILURE=""
PDX235_MSD_PREPARE_COUNT=0
LOCKED_INPUTS_VALID="true"
DIAGNOSTICS_STATUS=0
declare -a DIAGNOSTIC_ARGS=()

python() {
  local stage

  if [[ "${1}" == src/build_diagnostics.py ]]; then
    DIAGNOSTIC_ARGS=("$@")
    while [[ "${1}" != -- ]]; do shift; done
    shift
    [[ "${1}" == python ]] || fail "unexpected helper interpreter"
    shift
    CAPTURED_ARGS=("$@")
    return "${DIAGNOSTICS_STATUS}"
  fi

  if [[ "${1}" == */module-tool.py ]]; then
    if [[ "${2}" == "artifacts" ]]; then
      stage="artifacts-${3}"
    else
      stage="${2}"
    fi
    PREPARE_STAGES+=("${stage}")
    [[ "${stage}" != "${PREPARE_FAILURE}" ]]
    return
  fi

  CAPTURED_ARGS=("$@")
}

python3() {
  if [[ "${1:-}" == src/exfatprogs_fsck.py && "${2:-}" == verify-package ]]; then
    return 0
  fi
  command python3 "$@"
}

verify_checked_in_locked_input() {
  [[ "${LOCKED_INPUTS_VALID}" == "true" ]]
}

# Catalog routing fixtures supply an SDK directly. The authenticated GrapheneOS
# boundary, including the source passed to the helper, is exercised separately.
patch_authenticated_grapheneos_source() {
  patch_ota_with_source "${1}" "${WORKDIR}/extracted/avb_pkmd.bin" \
    "${WORKDIR}/extracted/ota/META-INF/com/android/otacert"
}

# Capture extension routing here; the dedicated builder tests exercise the
# real clean-commit staging boundary separately.
prepare_adapter_extension() {
  if [[ "${ADDITIONALS[BOOT_ANIMATION]}" == true ||
    "${ADDITIONALS[DISABLE_SYSTEM_UPDATER]}" == true ||
    "${ADDITIONALS[SHIZUKU]}" == true ||
    "${ADDITIONALS[SNATCHLOCK]}" == true ||
    "${ADDITIONALS[FSCK_SYSFS_SEPOLICY]}" == true ||
    "${ADDITIONALS[EXFATPROGS_FSCK]}" == true ||
    ("${ADDITIONALS[MSD]}" == true && "${ROM_FAMILY}" == lineageos &&
      "${DEVICE_NAME}" == pdx235) ]]; then
    ADAPTER_EXTENSION_PATH="${WORKDIR}/adapter-extension/adapter-extension.toml"
  else
    ADAPTER_EXTENSION_PATH=''
  fi
}

prepare_pdx235_msd_module() {
  PDX235_MSD_PREPARE_COUNT=$((PDX235_MSD_PREPARE_COUNT + 1))
  [[ "${PREPARE_FAILURE}" != pdx235-msd ]]
}

# This suite verifies orchestration/argv ordering without a full signed OTA.
# Actual independent publisher/SPKI/ZIP-byte checks run in the separate
# pdx235_source_publisher_test.sh and production policy.
declare -a PUBLISHER_CHECKS=()
PUBLISHER_CHECK_FAILURE=false
source_care_map_require_lineageos_pdx235_publisher() {
  if [[ "$1" == 'lineageos' && "$2" == 'pdx235' ]]; then
    PUBLISHER_CHECKS+=("$1|$2|$3|$4")
    [[ "${PUBLISHER_CHECK_FAILURE}" != 'true' ]]
  fi
}

deactivate() {
  :
}

setup_debug_module() {
  :
}

verify_requested_root_outputs() {
  :
}

verify_requested_boot_animation_outputs() {
  :
}

generate_custota_variant_sidecars() {
  : # Capture patch argv without requiring signed OTA fixtures in paired tests.
}

fail() {
  echo "$*" >&2
  exit 1
}

assert_array_equals() {
  local expected_name="${1}"
  local actual_name="${2}"
  local context="${3}"
  local -n expected_ref="${expected_name}"
  local -n actual_ref="${actual_name}"
  local index

  if [[ "${#expected_ref[@]}" -ne "${#actual_ref[@]}" ]]; then
    printf '%s: expected %d arguments, got %d\n' \
      "${context}" "${#expected_ref[@]}" "${#actual_ref[@]}" >&2
    printf 'Expected: %q\n' "${expected_ref[@]}" >&2
    printf 'Actual:   %q\n' "${actual_ref[@]}" >&2
    exit 1
  fi

  for index in "${!expected_ref[@]}"; do
    if [[ "${expected_ref[${index}]}" != "${actual_ref[${index}]}" ]]; then
      printf '%s: argument %d differs: expected %q, got %q\n' \
        "${context}" "${index}" "${expected_ref[${index}]}" "${actual_ref[${index}]}" >&2
      exit 1
    fi
  done
}

assert_contains() {
  local expected="${1}"
  local context="${2}"
  local value

  for value in "${CAPTURED_ARGS[@]}"; do
    [[ "${value}" == "${expected}" ]] && return 0
  done

  fail "${context}: expected argument not found: ${expected}"
}

assert_not_contains() {
  local unexpected="${1}"
  local context="${2}"
  local value

  for value in "${CAPTURED_ARGS[@]}"; do
    if [[ "${value}" == "${unexpected}" ]]; then
      fail "${context}: unexpected argument found: ${unexpected}"
    fi
  done
}

assert_pair() {
  local option="${1}"
  local expected_value="${2}"
  local context="${3}"
  local index

  for index in "${!CAPTURED_ARGS[@]}"; do
    if [[ "${CAPTURED_ARGS[${index}]}" == "${option}" ]]; then
      [[ "${CAPTURED_ARGS[$((index + 1))]:-}" == "${expected_value}" ]] ||
        fail "${context}: ${option} has the wrong value"
      return 0
    fi
  done
  fail "${context}: missing ${option}"
}

assert_prepare_stages() {
  local context="${1}"
  shift
  local -a expected=("$@")
  local index

  [[ "${#expected[@]}" -eq "${#PREPARE_STAGES[@]}" ]] ||
    fail "${context}: expected stages [${expected[*]}], got [${PREPARE_STAGES[*]}]"
  for index in "${!expected[@]}"; do
    [[ "${expected[${index}]}" == "${PREPARE_STAGES[${index}]}" ]] ||
      fail "${context}: preparation order differs"
  done
}

reset_fixture() {
  local case_name="${1}"

  WORKDIR="${TEST_ROOT}/${case_name}"
  mkdir -p \
    "${WORKDIR}/extracted/extracts" \
    "${WORKDIR}/extracted/ota/META-INF/com/android" \
    "${WORKDIR}/tools/my-avbroot-setup"
  touch \
    "${WORKDIR}/extracted/avb_pkmd.bin" \
    "${WORKDIR}/extracted/ota/META-INF/com/android/otacert" \
    "${WORKDIR}/tools/my-avbroot-setup/module-tool.py"

  ROM_FAMILY="grapheneos"
  DEVICE_NAME="shiba"
  OUTPUT_SCOPE="local-unpublished"
  GRAPHENEOS[OTA_TARGET]="fixture-ota"
  ROM_OTA_API_LEVEL=""
  OUTPUTS[PATCHED_OTA]="${WORKDIR}/patched.zip"
  KEYS[AVB]="${WORKDIR}/keys/avb.key"
  KEYS[OTA]="${WORKDIR}/keys/ota.key"
  KEYS[CERT_OTA]="${WORKDIR}/keys/ota.crt"
  KEYS[PKMD]="${WORKDIR}/keys/avb_pkmd.bin"
  MAGISK[PREINIT]="sda10"
  INTERACTIVE_MODE="true"
  VIRTUAL_ENV="fixture"
  ADAPTER_EXTENSION_PATH=''

  ADDITIONALS[CUSTOTA]="true"
  ADDITIONALS[MSD]="true"
  ADDITIONALS[BCR]="true"
  ADDITIONALS[OEMUNLOCKONBOOT]="true"
  ADDITIONALS[ALTERINSTALLER]="true"
  ADDITIONALS[DISABLE_SYSTEM_UPDATER]="false"
  ADDITIONALS[MICROG_SPOOF_PATCH]="false"
  ADDITIONALS[BOOT_ANIMATION]="false"
  ADDITIONALS[FSCK_SYSFS_SEPOLICY]="false"
  ADDITIONALS[EXFATPROGS_FSCK]="false"
  ADDITIONALS[FDROID_PRIVILEGED_EXTENSION]="false"
  ADDITIONALS[MICROG]="false"
  ADDITIONALS[SHIZUKU]="false"
  ADDITIONALS[SNATCHLOCK]="false"
  ADDITIONALS[DEBUG]="false"
  ADDITIONALS[MAS_COMPATIBLE_SEPOLICY]="false"
  ADDITIONALS[ROOT]="false"
  ROOT_MODE=""
  RESOLVED_ROOT_MODE=""

  LOCKED_INPUTS_VALID="true"
  PREPARE_FAILURE=""

  CAPTURED_ARGS=()
  PREPARE_STAGES=()
  PUBLISHER_CHECKS=()
  PUBLISHER_CHECK_FAILURE=false
  DIAGNOSTICS_STATUS=0
  DIAGNOSTIC_ARGS=()
}

set_default_expected_args() {
  EXPECTED_ARGS=(
    "${WORKDIR}/tools/my-avbroot-setup/patch.py"
    "--release-url" "$(release_location_for_output "${OUTPUTS[PATCHED_OTA]}")"
    "--tool-runner-prefix-json" "$(executable_tool_runner_prefix_json)"
    "--input" "${WORKDIR}/fixture-ota.zip"
    "--output" "${WORKDIR}/patched.zip"
    "--verify-public-key-avb" "${WORKDIR}/extracted/avb_pkmd.bin"
    "--verify-cert-ota" "${WORKDIR}/extracted/ota/META-INF/com/android/otacert"
    "--sign-key-avb" "${WORKDIR}/keys/avb.key"
    "--sign-key-ota" "${WORKDIR}/keys/ota.key"
    "--sign-cert-ota" "${WORKDIR}/keys/ota.crt"
    "--pass-avb-env-var" "PASSPHRASE_AVB"
    "--pass-ota-env-var" "PASSPHRASE_OTA"
    "--module-custota" "${WORKDIR}/modules/custota.zip"
    "--module-msd" "${WORKDIR}/modules/msd.zip"
    "--module-oemunlockonboot" "${WORKDIR}/modules/oemunlockonboot.zip"
    "--module-alterinstaller" "${WORKDIR}/modules/alterinstaller.zip"
    "--module-custota-sig" "${WORKDIR}/signatures/custota.zip.sig"
    "--module-msd-sig" "${WORKDIR}/signatures/msd.zip.sig"
    "--module-oemunlockonboot-sig" "${WORKDIR}/signatures/oemunlockonboot.zip.sig"
    "--module-alterinstaller-sig" "${WORKDIR}/signatures/alterinstaller.zip.sig"
    "--patch-arg=--rootless"
  )
}

remove_expected_modules() {
  local module
  local value
  local remove
  local -a filtered=()
  local -a modules=("$@")

  for value in "${EXPECTED_ARGS[@]}"; do
    remove="false"
    for module in "${modules[@]}"; do
      if [[ "${value}" == "--module-${module}" ||
        "${value}" == "${WORKDIR}/modules/${module}.zip" ||
        "${value}" == "--module-${module}-sig" ||
        "${value}" == "${WORKDIR}/signatures/${module}.zip.sig" ]]; then
        remove="true"
        break
      fi
    done

    if [[ "${remove}" == "false" ]]; then
      filtered+=("${value}")
    fi
  done

  EXPECTED_ARGS=("${filtered[@]}")
}

run_patch() {
  patch_ota >/dev/null
}

test_default_arguments() {
  reset_fixture default
  set_default_expected_args
  run_patch
  assert_array_equals EXPECTED_ARGS CAPTURED_ARGS "default module selection"
}

test_each_module_can_be_disabled() {
  local entry module flag
  local -a entries=(
    "custota:CUSTOTA"
    "msd:MSD"
    "bcr:BCR"
    "oemunlockonboot:OEMUNLOCKONBOOT"
    "alterinstaller:ALTERINSTALLER"
  )

  for entry in "${entries[@]}"; do
    module="${entry%%:*}"
    flag="${entry#*:}"
    reset_fixture "disable-${module}"
    ADDITIONALS[${flag}]="false"
    set_default_expected_args
    remove_expected_modules "${module}"
    run_patch
    assert_array_equals EXPECTED_ARGS CAPTURED_ARGS "disable ${module}"
  done
}

test_all_modules_can_be_disabled() {
  local flag
  local -a modules=(custota msd bcr oemunlockonboot alterinstaller)
  local -a flags=(CUSTOTA MSD BCR OEMUNLOCKONBOOT ALTERINSTALLER)

  reset_fixture disable-all
  for flag in "${flags[@]}"; do
    ADDITIONALS[${flag}]="false"
  done
  set_default_expected_args
  remove_expected_modules "${modules[@]}"
  run_patch
  assert_array_equals EXPECTED_ARGS CAPTURED_ARGS "disable all modules"
}

test_bcr_selection_follows_rom_family() (
  local family selected
  for family in grapheneos lineageos; do
    for selected in true false; do
      reset_fixture "bcr-${family}-${selected}"
      ROM_FAMILY="${family}"
      ADDITIONALS[BCR]="${selected}"
      run_patch
      if [[ "${family}" == lineageos && "${selected}" == true ]]; then
        assert_pair --module-bcr "${WORKDIR}/modules/bcr.zip" 'LineageOS BCR archive'
        assert_pair --module-bcr-sig "${WORKDIR}/signatures/bcr.zip.sig" 'LineageOS BCR signature'
      else
        assert_not_contains --module-bcr "${family} BCR exclusion"
        assert_not_contains --module-bcr-sig "${family} BCR signature exclusion"
        [[ "${ADDITIONALS[BCR]}" == false ]] || fail "${family} BCR selection was not disabled"
      fi
    done
  done

  # Also cover callers that use the argument builder directly, without first
  # resolving a ROM profile or invoking patch_ota.
  reset_fixture bcr-direct-arguments
  CAPTURED_ARGS=()
  append_enabled_module_arguments CAPTURED_ARGS
  assert_not_contains --module-bcr 'direct GrapheneOS argument builder'
  assert_not_contains --module-bcr-sig 'direct GrapheneOS signature builder'
)

test_bcr_dependency_acquisition_uses_effective_selection() (
  local family selected expected
  local -a events=()
  supported_tools() { printf 'bcr\n'; }
  is_locked_executable_tool() { return 1; }
  root_mode_includes_magisk() { return 1; }
  make_directories() { events+=(directories); }
  download_dependencies() { events+=("download:${1}"); }
  verify_downloads() { events+=("verify:${1}"); }

  for family in grapheneos lineageos; do
    for selected in true false; do
      reset_fixture "bcr-download-${family}-${selected}"
      ROM_FAMILY="${family}"
      ADDITIONALS[BCR]="${selected}"
      ADDITIONALS[RETRY]=false
      events=()
      check_and_download_dependencies >/dev/null
      expected=directories
      if [[ "${family}" == lineageos && "${selected}" == true ]]; then
        expected+=' download:bcr verify:bcr'
      fi
      [[ "${events[*]}" == "${expected}" ]] ||
        fail "${family}/${selected} BCR download events: ${events[*]}"
    done
  done
)

test_invalid_bcr_fails_before_build_side_effects() (
  local family invalid
  local -a events=()
  make_directories() { events+=(directories); }
  base64_decode() { events+=(signing-keys); }
  for family in grapheneos lineageos; do
    for invalid in '' yes 1; do
      reset_fixture "bcr-invalid-${family}-${invalid:-empty}"
      ROM_FAMILY="${family}"
      ROM_PROFILE[PROVIDER]="${family}" # Cached profile must not bypass revalidation.
      ADDITIONALS[BCR]="${invalid}"
      INTERACTIVE_MODE=false
      events=()
      if check_and_download_dependencies >/dev/null 2>&1; then
        fail "${family} accepted invalid BCR before downloads"
      fi
      [[ "${#events[@]}" == 0 ]] || fail 'invalid BCR created dependency directories'
      if run_patch >/dev/null 2>&1; then
        fail "${family} accepted invalid BCR before patching"
      fi
      [[ "${#events[@]}" == 0 ]] || fail 'invalid BCR accessed signing keys'
      [[ "${#CAPTURED_ARGS[@]}" == 0 ]] || fail 'invalid BCR invoked the helper'
      if append_enabled_module_arguments CAPTURED_ARGS >/dev/null 2>&1; then
        fail "${family} direct argument builder accepted invalid BCR"
      fi
      [[ "${#CAPTURED_ARGS[@]}" == 0 ]] || fail 'invalid BCR appended module arguments'
    done
  done
)

test_adapter_failure_stops_remaining_preparation() (
  reset_fixture adapter-failure
  ADDITIONALS[BOOT_ANIMATION]=true
  ADDITIONALS[DISABLE_SYSTEM_UPDATER]=true
  local stages=()
  prepare_boot_animation_module() { stages+=(animation); return 1; }
  prepare_disable_system_updater_module() { stages+=(updater); }
  append_enabled_module_arguments() { stages+=(arguments); }
  if run_patch >/dev/null 2>&1; then
    fail 'failed adapter preparation did not stop patch_ota'
  fi
  [[ "${stages[*]}" == animation ]] || fail "unexpected preparation order: ${stages[*]}"
  [[ "${#CAPTURED_ARGS[@]}" == 0 ]] || fail 'helper ran after adapter failure'
)

test_module_argument_failure_prevents_helper_execution() (
  reset_fixture module-argument-failure
  append_enabled_module_arguments() { return 1; }
  if run_patch >/dev/null 2>&1; then
    fail 'module argument failure did not stop patch_ota'
  fi
  [[ "${#CAPTURED_ARGS[@]}" == 0 ]] || fail 'helper ran after module argument failure'
)

test_special_cases_remain_available() {
  reset_fixture compatible-sepolicy
  ADDITIONALS[MAS_COMPATIBLE_SEPOLICY]="true"
  run_patch
  assert_contains "--compatible-sepolicy" "compatible SELinux"
  assert_contains "--patch-arg=--rootless" "compatible SELinux"

  reset_fixture root
  ADDITIONALS[ROOT]="true"
  run_patch
  assert_contains "--patch-arg=--magisk" "root"
  assert_contains "${WORKDIR}/modules/magisk.apk" "root"
  assert_contains "--patch-arg=--magisk-preinit-device" "root"
  assert_contains "sda10" "root"
  assert_not_contains "--patch-arg=--rootless" "root"

  reset_fixture debug
  ADDITIONALS[DEBUG]="true"
  run_patch
  assert_contains "--module-debug" "debug"
  assert_contains "${WORKDIR}/modules/dummy.zip" "debug"
  assert_contains "--module-debug-sig" "debug"
  assert_contains "${WORKDIR}/modules/dummy.zip.sig" "debug"
  assert_contains "--patch-arg=--rootless" "debug"
}

test_pdx235_msd_uses_the_signed_adapter_and_odm_collection() (
  reset_fixture pdx235-msd-adapter
  ROM_FAMILY=lineageos
  DEVICE_NAME=pdx235
  ADDITIONALS[MSD]=true
  ADDITIONALS[MAS_COMPATIBLE_SEPOLICY]=false

  resolve_rom_profile
  [[ "${ADDITIONALS[MAS_COMPATIBLE_SEPOLICY]}" == true ]] ||
    fail 'pdx235 MSD compatible policy collection'
  run_patch
  assert_contains '--module-msd-pdx235' 'pdx235 MSD module option'
  assert_contains '--module-msd-pdx235-sig' 'pdx235 MSD signature option'
  assert_not_contains '--module-msd' 'pdx235 must not invoke stock MSD policy patching'
  assert_contains '--compatible-sepolicy' 'pdx235 ODM policy collection'
  [[ "${PDX235_MSD_PREPARE_COUNT}" == 1 ]] ||
    fail 'pdx235 MSD policy tool was not prepared exactly once'
)

test_disable_system_updater_module_is_optional() {
  reset_fixture disable-system-updater-enabled
  ADDITIONALS[DISABLE_SYSTEM_UPDATER]="true"
  prepare_disable_system_updater_module() { :; }

  run_patch
  assert_pair     "--module-disable-system-updater"     "${WORKDIR}/modules/disable-system-updater.zip"     "disable system updater"
  assert_pair     "--module-disable-system-updater-sig"     "${WORKDIR}/signatures/disable-system-updater.zip.sig"     "disable system updater"
}

test_microg_spoof_patch_module_is_optional() {
  reset_fixture microg-spoof-patch-enabled
  ADDITIONALS[MICROG_SPOOF_PATCH]="true"
  prepare_microg_spoof_patch_module() { :; }

  run_patch
  assert_pair     "--module-microg-spoof-patch"     "${WORKDIR}/modules/microg-spoof-patch.zip"     "microg spoof patch"
  assert_pair     "--module-microg-spoof-patch-sig"     "${WORKDIR}/signatures/microg-spoof-patch.zip.sig"     "microg spoof patch"
}

test_boot_animation_module_is_optional_and_ordered() {
  local index archive_index=-1 signature_index=-1 extension_index=-1 rootless_index=-1
  reset_fixture boot-animation-enabled
  ADDITIONALS[BOOT_ANIMATION]="true"
  prepare_boot_animation_module() { :; }
  run_patch
  assert_pair "--module-boot-animation" "${WORKDIR}/modules/boot-animation.zip" \
    "boot-animation archive"
  assert_pair "--module-boot-animation-sig" "${WORKDIR}/signatures/boot-animation.zip.sig" \
    "boot-animation signature"
  assert_pair "--adapter-extension" "${WORKDIR}/adapter-extension/adapter-extension.toml" \
    "boot-animation trusted adapter extension"
  for index in "${!CAPTURED_ARGS[@]}"; do
    case "${CAPTURED_ARGS[${index}]}" in
      --module-boot-animation) archive_index=${index} ;;
      --module-boot-animation-sig) signature_index=${index} ;;
      --adapter-extension) extension_index=${index} ;;
      --patch-arg=--rootless) rootless_index=${index} ;;
    esac
  done
  ((archive_index >= 0 && archive_index < signature_index &&
    signature_index < extension_index && extension_index < rootless_index)) ||
    fail "boot-animation extension and legacy argument ordering changed"
}

enable_microg_fixture() {
  ADDITIONALS[MICROG]="true"
  ROM_FAMILY="lineageos"
  DEVICE_NAME="pdx235"
  ROM_OTA_API_LEVEL=36
  OUTPUT_SCOPE="local-unpublished"
  ROOT_MODE=""
  RESOLVED_ROOT_MODE=""
  mkdir -p "${WORKDIR}/tools/my-avbroot-setup/locks"
  cat >"${WORKDIR}/tools/my-avbroot-setup/locks/microg-${VERSION[MICROG]}.json" <<'JSON'
{"schema_version":1,"modules":[{"id":"microg","version":"fixture","artifacts":[]}]}
JSON
  python3 - "${WORKDIR}/tools/my-avbroot-setup/locks/microg-${VERSION[MICROG]}-modos.json" <<'PY'
import json, sys
sys.path.insert(0, 'src')
from microg_spoof_patch import certificate_sha256, load_certificate_der
signer = certificate_sha256(load_certificate_der('custom/microg-companion-signer/cert.pem'))
with open(sys.argv[1], 'w') as stream:
    json.dump({'schema_version': 1, 'modules': [{'id': 'microg', 'version': 'fixture', 'artifacts': [{
        'id': 'companion-apk', 'apk': {'package_name': 'com.android.vending',
                                    'signer_sha256': signer}}]}]}, stream)
PY
}

test_microg_locked_preparation_and_arguments() {
  reset_fixture microg-enabled
  enable_microg_fixture

  run_patch

  assert_pair "--module-lock" "${WORKDIR}/locked-profiles/selected-modules.json" "microG"
  assert_pair     "--module-profile"     "${WORKDIR}/locked-profiles/selected-modules.toml"     "microG"
  assert_pair "--module-cache" "${WORKDIR}/locked-artifacts" "microG"
  assert_pair     "--patch-report"     "${WORKDIR}/patched.zip.microg-patch-report.json"     "microG"
  assert_not_contains "--allow-source-care-map-mismatch" "pdx235 microG cannot authorize unreviewed source"
  assert_not_contains "--module-microg" "microG legacy module"
  assert_prepare_stages "microG preparation" lock resolve artifacts-fetch artifacts-verify

  grep -Fxq 'rom_family = "lineageos"' "${WORKDIR}/locked-profiles/selected-modules.toml" ||
    fail "microG profile did not bind LineageOS"
  grep -Fxq "selective_signature_spoofing = true"     "${WORKDIR}/locked-profiles/selected-modules.toml" ||
    fail "microG profile lacks restricted spoofing capability"
  grep -Fxq "product_priv_app = true"     "${WORKDIR}/locked-profiles/selected-modules.toml" ||
    fail "microG profile lacks product priv-app capability"
  grep -Fxq "api_level = 36" "${WORKDIR}/locked-profiles/selected-modules.toml" ||
    fail "microG profile lost the fixture's source SDK"
}

test_microg_signer_patch_selects_the_modos_companion_lock() {
  reset_fixture microg-modos-lock
  enable_microg_fixture
  ADDITIONALS[MICROG_SPOOF_PATCH]="true"
  prepare_microg_spoof_patch_module() { :; }

  run_patch

  assert_pair "--module-lock" "${WORKDIR}/locked-profiles/selected-modules.json" "ModOS Companion lock"
  assert_pair "--module-profile" "${WORKDIR}/locked-profiles/selected-modules.toml" "ModOS Companion lock"
  assert_pair "--module-microg-spoof-patch" "${WORKDIR}/modules/microg-spoof-patch.zip" "signer patch"
}

test_microg_signer_mismatch_stops_before_artifact_fetch() (
  reset_fixture microg-signer-mismatch
  enable_microg_fixture
  ADDITIONALS[MICROG_SPOOF_PATCH]=true
  local cert="${WORKDIR}/other-cert.der"
  python3 - "${cert}" <<'PY'
import sys
from pathlib import Path
Path(sys.argv[1]).write_bytes(b'\x30' + b'other-certificate' * 8)
PY
  MICROG_COMPANION_CERT="${cert}"
  local -a args=()
  if prepare_locked_catalog_modules args "${WORKDIR}/tools/my-avbroot-setup" >/dev/null 2>&1; then
    fail 'a Companion certificate different from the installed APK was accepted'
  fi
  assert_prepare_stages 'signer mismatch must not acquire artifacts'
  [[ "${#args[@]}" == 0 && ! -e "${WORKDIR}/locked-profiles" ]] ||
    fail 'signer mismatch prepared an invalid image configuration'
)


test_scheduled_microg_and_exfat_share_one_checked_profile() {
  reset_fixture scheduled-microg-exfat
  enable_microg_fixture
  ADDITIONALS[EXFATPROGS_FSCK]=true
  ROOT_MODE=both
  DEVICE_NAME=pdx235
  OUTPUTS[PATCHED_OTA_MAGISK]="${WORKDIR}/patched-magisk.zip"
  run_patch

  assert_pair --module-lock "${WORKDIR}/locked-profiles/selected-modules.json" \
    'scheduled microG and exfat lock'
  assert_pair --module-profile "${WORKDIR}/locked-profiles/selected-modules.toml" \
    'scheduled microG and exfat profile'
  assert_pair --adapter-extension "${WORKDIR}/adapter-extension/adapter-extension.toml" \
    'scheduled exfat catalog extension'
  assert_prepare_stages 'scheduled microG and exfat resolution' \
    lock lock resolve artifacts-fetch artifacts-verify artifacts-fetch artifacts-verify
  python3 - "${WORKDIR}/locked-profiles/selected-modules.json" \
    "${WORKDIR}/locked-profiles/selected-modules.toml" <<'PY'
import json
from pathlib import Path
import sys
import tomllib

lock = json.loads(Path(sys.argv[1]).read_text())
profile = tomllib.loads(Path(sys.argv[2]).read_text())
assert [module['id'] for module in lock['modules']] == ['exfatprogs-fsck', 'microg']
assert profile['enabled_modules'] == ['exfatprogs-fsck', 'microg']
assert profile['api_level'] == 36
assert profile['root_mode'] == 'rootless'
assert profile['output_scope'] == 'local-unpublished'
assert profile['capabilities']['selective_signature_spoofing'] is True
assert profile['capabilities']['product_priv_app'] is True
PY
}

test_microg_profile_uses_selected_source_sdk() (
  reset_fixture microg-source-sdk
  enable_microg_fixture
  curl() {
    printf '%s\n' '[{"type":"nightly","files":[{
      "filename":"lineage-24.0-20261106-nightly-pdx235-signed.zip",
      "url":"https://mirrorbits.lineageos.org/full/pdx235/20261106/lineage-24.0-20261106-nightly-pdx235-signed.zip",
      "type":"nightly","sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
      "os_sdk_level":37}]}]'
  }

  resolve_rom_profile
  fetch_rom_ota_metadata
  run_patch
  assert_prepare_stages 'microG selected SDK preparation' lock resolve artifacts-fetch artifacts-verify
  assert_pair --module-profile "${WORKDIR}/locked-profiles/selected-modules.toml" 'microG selected SDK'
  python3 - "${WORKDIR}/locked-profiles/selected-modules.toml" <<'PY'
from pathlib import Path
import sys
import tomllib

profile = tomllib.loads(Path(sys.argv[1]).read_text())
assert type(profile['api_level']) is int and profile['api_level'] == 37, profile
assert profile['rom_family'] == 'lineageos', profile
assert profile['root_mode'] == 'rootless', profile
PY
)

test_microg_rejects_missing_or_invalid_source_sdk() {
  local api_level index=0
  for api_level in '' 0 -1 true false 37.0 ' 37' '37 ' 037 '+37' $'37\n'; do
    reset_fixture "microg-invalid-source-sdk-${index}"
    enable_microg_fixture
    ROM_OTA_API_LEVEL="${api_level}"
    assert_patch_fails_before_execution "invalid microG source SDK: ${api_level}"
    assert_prepare_stages 'invalid SDK prevents locked artifact acquisition'
    [[ ! -e "${WORKDIR}/locked-profiles/selected-modules.toml" ]] ||
      fail 'invalid source SDK produced a microG profile'
    index=$((index + 1))
  done
}

test_disabled_microg_does_not_require_source_sdk() {
  reset_fixture no-microg-source-sdk
  unset ROM_OTA_API_LEVEL
  local -a args=()
  prepare_locked_catalog_modules args "${WORKDIR}/tools/my-avbroot-setup"
  assert_prepare_stages 'disabled locked modules do not acquire artifacts'
  [[ "${#args[@]}" -eq 0 && ! -e "${WORKDIR}/locked-profiles" ]] ||
    fail 'disabled microG created a profile or changed patch arguments'
}

enable_shizuku_fixture() {
  ADDITIONALS[SHIZUKU]="true"
  ROOT_MODE="rootless"
  RESOLVED_ROOT_MODE=""
  ROM_OTA_API_LEVEL=36
}

test_shizuku_prepares_for_supported_rom_profiles_and_provider_devices() {
  local profile family device
  local -a cases=(
    "grapheneos bramble"
    "grapheneos shiba"
    "lineageos pdx235"
    "lineageos provider_device"
  )

  for profile in "${cases[@]}"; do
    family="${profile%% *}"
    device="${profile#* }"
    reset_fixture "shizuku-${family}-${device}"
    enable_shizuku_fixture
    ROM_FAMILY="${family}"
    DEVICE_NAME="${device}"

    run_patch

    assert_pair "--module-shizuku" "${WORKDIR}/modules/shizuku.zip" \
      "Shizuku ${ROM_FAMILY}/${DEVICE_NAME} selection"
    assert_pair "--module-shizuku-sig" "${WORKDIR}/signatures/shizuku.zip.sig" \
      "Shizuku ${ROM_FAMILY}/${DEVICE_NAME} signature"
    assert_pair "--adapter-extension" "${WORKDIR}/adapter-extension/adapter-extension.toml" \
      "Shizuku trusted adapter extension"
    assert_prepare_stages "Shizuku ${ROM_FAMILY}/${DEVICE_NAME} preparation" \
      lock resolve artifacts-fetch artifacts-verify
  done
}

test_shizuku_magisk_composes_rooted_catalog_profile() {
  reset_fixture shizuku-magisk-catalog
  enable_shizuku_fixture
  ROOT_MODE=magisk
  run_patch
  grep -Fxq 'root_mode = "rooted"' "${WORKDIR}/locked-profiles/selected-modules.toml" ||
    fail 'Magisk selection did not compose a rooted catalog profile'
  [[ "${PIXENEOS_SHIZUKU_ROOT_MODE}" == rootless ]] ||
    fail 'Magisk OTA must use the automatic Shizuku shell service'
  assert_contains --patch-arg=--magisk 'Magisk selection retained the root patch route'
}

test_shizuku_paired_otas_share_shell_service() {
  local family device
  for family in grapheneos lineageos; do
    reset_fixture "shizuku-pair-${family}"
    enable_shizuku_fixture
    ROOT_MODE="both"
    ROM_FAMILY="${family}"
    device=shiba
    [[ "${family}" != lineageos ]] || device=pdx235
    DEVICE_NAME="${device}"
    OUTPUTS[PATCHED_OTA_MAGISK]="${WORKDIR}/patched-magisk.zip"
    run_patch
    [[ "${PIXENEOS_SHIZUKU_ROOT_MODE}" == rootless ]] ||
      fail "${family} paired OTA must use the automatic Shizuku shell service"
    grep -Fxq 'root_mode = "rootless"' "${WORKDIR}/locked-profiles/selected-modules.toml" ||
      fail "${family} paired OTA did not resolve a rootless catalog profile"
    assert_pair "--module-shizuku" "${WORKDIR}/modules/shizuku.zip" "shared Shizuku payload"
    assert_pair "--secondary-output" "${OUTPUTS[PATCHED_OTA_MAGISK]}" "paired Magisk OTA"
    assert_not_contains '--patch-arg=--magisk' 'primary OTA stays rootless'
    assert_contains '--secondary-patch-arg=--magisk' 'secondary OTA still patches Magisk'
  done
}

test_snatchlock_pilot_uses_locked_apk_only_for_local_output() {
  reset_fixture snatchlock-local
  ADDITIONALS[SNATCHLOCK]=true
  ROM_OTA_API_LEVEL=36
  run_patch

  assert_pair "--module-snatchlock" "${WORKDIR}/modules/snatchlock.zip" "SnatchLock marker"
  assert_pair "--module-snatchlock-sig" "${WORKDIR}/signatures/snatchlock.zip.sig" "SnatchLock signature marker"
  assert_pair "--adapter-extension" "${WORKDIR}/adapter-extension/adapter-extension.toml" "SnatchLock trusted extension"
  assert_prepare_stages "SnatchLock verification" lock resolve artifacts-fetch artifacts-verify
  grep -Fxq 'snatchlock' "${WORKDIR}/locked-profiles/selected-modules.txt" ||
    fail "SnatchLock was omitted from the locked catalog profile"

  reset_fixture snatchlock-published
  ADDITIONALS[SNATCHLOCK]=true
  ROM_OTA_API_LEVEL=36
  OUTPUT_SCOPE=published
  if patch_ota >"${WORKDIR}/rejected.log" 2>&1; then
    fail "published output accepted the SnatchLock pilot"
  fi
  grep -q 'SnatchLock preload pilot requires local-unpublished' "${WORKDIR}/rejected.log" ||
    fail "SnatchLock rejected published output for the wrong reason"
  [[ "${#PREPARE_STAGES[@]}" -eq 0 ]] || fail "published SnatchLock started catalog verification"
}

test_lineage_both_modes_clear_vbmeta_flags() {
  reset_fixture lineage-paired-clear-flags
  ROM_FAMILY="lineageos"
  DEVICE_NAME="pdx235"
  ROOT_MODE="both"
  RESOLVED_ROOT_MODE=""
  MAGISK[PREINIT]="sda47"
  ROM_PROFILE[CLEAR_VBMETA_FLAGS]="true"
  OUTPUTS[PATCHED_OTA_MAGISK]="${WORKDIR}/patched-magisk.zip"
  run_patch
  assert_contains "--patch-arg=--clear-vbmeta-flags" "Lineage rootless vbmeta flags"
  assert_contains "--secondary-patch-arg=--clear-vbmeta-flags" "Lineage Magisk vbmeta flags"
  assert_pair "--secondary-output" "${OUTPUTS[PATCHED_OTA_MAGISK]}" "paired Lineage output"

  reset_fixture graphene-paired-no-clear
  ROM_FAMILY="grapheneos"
  DEVICE_NAME="shiba"
  ROOT_MODE="both"
  RESOLVED_ROOT_MODE=""
  MAGISK[PREINIT]="sda47"
  ROM_PROFILE[CLEAR_VBMETA_FLAGS]="false"
  OUTPUTS[PATCHED_OTA_MAGISK]="${WORKDIR}/patched-magisk.zip"
  run_patch
  assert_not_contains "--patch-arg=--clear-vbmeta-flags" "Graphene rootless vbmeta flags"
  assert_not_contains "--secondary-patch-arg=--clear-vbmeta-flags" "Graphene Magisk vbmeta flags"
}

test_care_map_compatibility_scope() {
  # The exception is a SOURCE policy, not a microG capability. Neither
  # pdx235 rootless nor microG builds have a reviewed source pin yet.
  reset_fixture lineage-pdx235-no-microg
  ROM_FAMILY="lineageos"
  DEVICE_NAME="pdx235"
  run_patch
  assert_not_contains "--allow-source-care-map-mismatch" "unreviewed pdx235 source (microG off)"

  reset_fixture lineage-non-pdx235
  ROM_FAMILY="lineageos"
  DEVICE_NAME="other_device"
  run_patch
  assert_not_contains "--allow-source-care-map-mismatch" "other LineageOS devices must not bypass care-map enforcement"

  reset_fixture graphene-pdx235
  ROM_FAMILY="grapheneos"
  DEVICE_NAME="pdx235"
  run_patch
  assert_not_contains "--allow-source-care-map-mismatch" "GrapheneOS must retain strict verification"
}

test_pdx235_publisher_preflight() {
  reset_fixture lineage-publisher-required
  ROM_FAMILY=lineageos
  DEVICE_NAME=pdx235
  run_patch
  [[ "${#PUBLISHER_CHECKS[@]}" -eq 1 ]] ||
    fail "pdx235 did not independently preflight the source publisher once"
  [[ "${PUBLISHER_CHECKS[0]}" == "lineageos|pdx235|${WORKDIR}/fixture-ota.zip|${WORKDIR}/extracted/ota/META-INF/com/android/otacert" ]] ||
    fail "pdx235 preflight received wrong source ZIP or extracted certificate"

  reset_fixture lineage-publisher-rejected
  ROM_FAMILY=lineageos
  DEVICE_NAME=pdx235
  PUBLISHER_CHECK_FAILURE=true
  assert_patch_fails_before_execution "untrusted LineageOS publisher certificate"
  [[ "${#PUBLISHER_CHECKS[@]}" -eq 1 ]] ||
    fail "untrusted-publisher case never invoked the independent gate"

  reset_fixture other-lineage-publisher-not-forced
  ROM_FAMILY=lineageos
  DEVICE_NAME=other_device
  run_patch
  [[ "${#PUBLISHER_CHECKS[@]}" -eq 0 ]] ||
    fail "source publisher guard changed a non-pdx235 path"
}

# A local ZIP/sidecar must not make pdx235 patch_ota return success without
# authenticating the current source and freshly verifying the signed output.
test_pdx235_existing_output_prevents_patch_skip() {
  reset_fixture lineage-stale-primary
  ROM_FAMILY=lineageos
  DEVICE_NAME=pdx235
  touch -- "${OUTPUTS[PATCHED_OTA]}"
  assert_patch_fails_before_execution "pdx235 stale primary OTA cannot skip patch"

  reset_fixture lineage-stale-secondary
  ROM_FAMILY=lineageos
  DEVICE_NAME=pdx235
  ROOT_MODE=both
  MAGISK[PREINIT]=sda47
  OUTPUTS[PATCHED_OTA_MAGISK]="${WORKDIR}/patched-magisk.zip"
  touch -- "${OUTPUTS[PATCHED_OTA_MAGISK]}.csig"
  assert_patch_fails_before_execution "pdx235 stale secondary signature cannot skip patch"
}

# Even when the helper patch invocation returned successfully, a failed
# secondary root/AVB postflight must terminate before generating any sidecar.
test_pdx235_secondary_verification_failure_blocks_sidecars() (
  reset_fixture lineage-secondary-verification-failure
  ROM_FAMILY=lineageos
  DEVICE_NAME=pdx235
  ROOT_MODE=both
  MAGISK[PREINIT]=sda47
  OUTPUTS[PATCHED_OTA_MAGISK]="${WORKDIR}/patched-magisk.zip"
  verify_requested_root_outputs() {
    return 1
  }
  generate_custota_variant_sidecars() {
    touch -- "${WORKDIR}/unexpected-publishable-sidecar"
    return 0
  }
  if patch_ota >/dev/null 2>&1; then
    fail "failed secondary root verifier allowed paired patch completion"
  fi
  [[ "${#CAPTURED_ARGS[@]}" -ne 0 ]] ||
    fail "secondary verification failure test did not reach helper boundary"
  [[ ! -e "${WORKDIR}/unexpected-publishable-sidecar" ]] ||
    fail "sidecar generated after secondary verification failure"
)

test_module_verification_failure_blocks_sidecars() (
  reset_fixture module-verification-failure
  ROOT_MODE=both
  MAGISK[PREINIT]=sda10
  OUTPUTS[PATCHED_OTA_MAGISK]="${WORKDIR}/patched-magisk.zip"
  verify_requested_nightzuku_outputs() { touch "${WORKDIR}/verified"; return 1; }
  generate_custota_variant_sidecars() { touch "${WORKDIR}/unexpected-sidecar"; }
  if patch_ota >/dev/null 2>&1; then
    fail "Failed module verification allowed patch completion"
  fi
  [[ -e "${WORKDIR}/verified" && ! -e "${WORKDIR}/unexpected-sidecar" ]] ||
    fail "Module verification must run before sidecar generation"
)

test_diagnostic_report_routing() (
  reset_fixture "diagnostic paths"
  local source="${WORKDIR}/source ota.zip"
  local -a helper=(python "path with spaces/patch.py" -- --output "${OUTPUTS[PATCHED_OTA]}")
  local -a common=(src/build_diagnostics.py --source-ota "$source" --output-ota "${OUTPUTS[PATCHED_OTA]}")
  local -a expected
  unset MODOS_BUILD_DIAGNOSTICS_DIR
  ADDITIONALS[MSD]=false
  ADDITIONALS[MICROG]=false
  RESOLVED_ROOT_MODE=magisk
  run_patch_helper_with_diagnostics "$source" "${helper[@]}"
  expected=("${common[@]}" --report "$WORKDIR/diagnostics/build-diagnostics.json"
    --summary "$WORKDIR/diagnostics/build-diagnostics.md" -- "${helper[@]}")
  assert_array_equals expected DIAGNOSTIC_ARGS "single OTA without module reports"

  ROM_FAMILY=lineageos
  DEVICE_NAME=pdx235
  RESOLVED_ROOT_MODE=both
  OUTPUTS[PATCHED_OTA_MAGISK]="$WORKDIR/secondary ota.zip"
  ADDITIONALS[MSD]=true
  ADDITIONALS[MICROG]=true
  MODOS_BUILD_DIAGNOSTICS_DIR="$WORKDIR/custom reports"
  run_patch_helper_with_diagnostics "$source" "${helper[@]}"
  local -a paired=("${common[@]}" --report "$MODOS_BUILD_DIAGNOSTICS_DIR/build-diagnostics.json"
    --summary "$MODOS_BUILD_DIAGNOSTICS_DIR/build-diagnostics.md"
    --output-ota "${OUTPUTS[PATCHED_OTA_MAGISK]}" --msd-selected)
  expected=("${paired[@]}" --bind-microg-report "${OUTPUTS[PATCHED_OTA]}.microg-patch-report.json" -- "${helper[@]}")
  assert_array_equals expected DIAGNOSTIC_ARGS "paired pdx235 module reports"

  DEVICE_NAME=other
  run_patch_helper_with_diagnostics "$source" "${helper[@]}"
  expected=("${paired[@]}" -- "${helper[@]}")
  assert_array_equals expected DIAGNOSTIC_ARGS "microG binding is device-specific"
)

test_diagnostic_failure_blocks_postflight_and_sidecars() (
  reset_fixture diagnostic-failure
  ROOT_MODE=both
  MAGISK[PREINIT]=sda10
  OUTPUTS[PATCHED_OTA_MAGISK]="${WORKDIR}/patched-magisk.zip"
  DIAGNOSTICS_STATUS=47
  verify_requested_root_outputs() { touch "${WORKDIR}/unexpected-postflight"; }
  generate_custota_variant_sidecars() { touch "${WORKDIR}/unexpected-sidecar"; }
  local status=0
  patch_ota >/dev/null 2>&1 || status=$?
  [[ "$status" == "$DIAGNOSTICS_STATUS" ]] || fail "Diagnostic status lost, got $status"
  if compgen -G "$WORKDIR/helper-scratch.*" >/dev/null; then
    fail "Empty scratch retained after diagnostic failure"
  fi
  [[ "${#DIAGNOSTIC_ARGS[@]}" -gt 0 ]] || fail 'Diagnostic guard was not invoked'
  [[ ! -e "${WORKDIR}/unexpected-postflight" && ! -e "${WORKDIR}/unexpected-sidecar" ]] ||
    fail 'Postprocessing ran after diagnostic failure'
  local diagnostic_argv="${WORKDIR}/diagnostic-argv"
  printf '%s\n' "${DIAGNOSTIC_ARGS[@]}" >"${diagnostic_argv}"
  grep -Fxq "${WORKDIR}/fixture-ota.zip" "${diagnostic_argv}" || fail 'Source diagnostic path missing'
  grep -Fxq "${OUTPUTS[PATCHED_OTA_MAGISK]}" "${diagnostic_argv}" || fail 'Secondary diagnostic path missing'
  grep -Fxq -- '--msd-selected' "${diagnostic_argv}" || fail 'Selected MSD coverage was not required'
)

test_existing_grapheneos_output_cannot_bypass_diagnostics() (
  reset_fixture grapheneos-stale-diagnostic-output
  touch -- "${OUTPUTS[PATCHED_OTA]}"
  assert_patch_fails_before_execution 'GrapheneOS output from a failed guard cannot be reused'
)

# Exercise an actual Python child: its temporary directory must live below
# WORKDIR and the caller's temporary-directory preference must remain intact.
test_helper_uses_build_filesystem_scratch() (
  reset_fixture 'helper scratch environment'
  ADDITIONALS[MSD]=false
  local caller_tmpdir="${TEST_ROOT}/caller-tmp"
  mkdir -p "${caller_tmpdir}"
  export TMPDIR="${caller_tmpdir}"
  cat > "${WORKDIR}/tools/my-avbroot-setup/patch.py" <<'PYTHON'
import json, os, pathlib, stat, sys, tempfile
output = pathlib.Path(sys.argv[sys.argv.index('--output') + 1])
scratch = pathlib.Path(os.environ['TMPDIR'])
with tempfile.TemporaryDirectory() as child:
    receipt = {'scratch': str(scratch), 'child': child,
               'mode': stat.S_IMODE(scratch.stat().st_mode)}
output.with_suffix('.scratch.json').write_text(json.dumps(receipt))
for option in ('--input', '--output'):
    print('[INFO] Verifying OTA: ' + sys.argv[sys.argv.index(option) + 1])
    print(' 1.000s  INFO OK!')
PYTHON
  python() { command python3 "$@"; }
  patch_ota >/dev/null
  [[ "${TMPDIR}" == "${caller_tmpdir}" ]] || fail 'Helper changed caller TMPDIR'
  python3 - "${WORKDIR}" "${OUTPUTS[PATCHED_OTA]%.*}.scratch.json" <<'PYTHON'
import json, pathlib, sys
workdir = pathlib.Path(sys.argv[1]).resolve()
receipt = json.loads(pathlib.Path(sys.argv[2]).read_text())
scratch = pathlib.Path(receipt['scratch'])
assert scratch.is_absolute() and scratch.parent == workdir
assert pathlib.Path(receipt['child']).parent == scratch
assert receipt['mode'] == 0o700
assert not scratch.exists(), 'Empty helper scratch parent was retained'
PYTHON
)

assert_patch_fails_before_execution() {
  local context="${1}"

  if patch_ota >/dev/null 2>&1; then
    fail "${context}: patch unexpectedly succeeded"
  fi
  [[ "${#CAPTURED_ARGS[@]}" -eq 0 ]] ||
    fail "${context}: patch command was executed"
}

test_fdroid_extension_request_is_rejected() (
  reset_fixture retired-fdroid
  ADDITIONALS[FDROID_PRIVILEGED_EXTENSION]=true
  assert_patch_fails_before_execution "retired F-Droid extension"
  assert_prepare_stages "retired F-Droid extension"
)

test_unlocked_modules_preserve_extraction_order() (
  local event_log
  local -a expected_events=(extract)
  local -a actual_events=()

  reset_fixture unlocked-extraction
  set_default_expected_args
  rm -f -- \
    "${WORKDIR}/extracted/avb_pkmd.bin" \
    "${WORKDIR}/extracted/ota/META-INF/com/android/otacert"
  event_log="${WORKDIR}/events"

  extract_official_keys() {
    printf '%s
' extract >>"${event_log}"
    mkdir -p -- "${WORKDIR}/extracted/ota/META-INF/com/android"
    touch -- \
      "${WORKDIR}/extracted/avb_pkmd.bin" \
      "${WORKDIR}/extracted/ota/META-INF/com/android/otacert"
  }

  run_patch
  mapfile -t actual_events <"${event_log}"
  assert_array_equals \
    expected_events actual_events "unlocked modules extraction order"
  assert_array_equals \
    EXPECTED_ARGS CAPTURED_ARGS "unlocked modules missing-key arguments"
)

test_shizuku_preparation_stages_fail_closed() {
  local failure

  for failure in lock resolve artifacts-fetch artifacts-verify; do
    reset_fixture "shizuku-fail-${failure}"
    enable_shizuku_fixture
    PREPARE_FAILURE="${failure}"
    assert_patch_fails_before_execution "failed ${failure}"
    case "${failure}" in
    lock)
      assert_prepare_stages "failed lock verification" lock
      ;;
    resolve)
      assert_prepare_stages "failed resolve" lock resolve
      ;;
    artifacts-fetch)
      assert_prepare_stages \
        "failed fetch" lock resolve artifacts-fetch
      ;;
    artifacts-verify)
      assert_prepare_stages \
        "failed verify" lock resolve artifacts-fetch artifacts-verify
      ;;
    esac
  done
}

test_default_arguments
test_each_module_can_be_disabled
test_all_modules_can_be_disabled
test_bcr_selection_follows_rom_family
test_bcr_dependency_acquisition_uses_effective_selection
test_invalid_bcr_fails_before_build_side_effects
test_adapter_failure_stops_remaining_preparation
test_module_argument_failure_prevents_helper_execution
test_special_cases_remain_available
test_pdx235_msd_uses_the_signed_adapter_and_odm_collection
test_disable_system_updater_module_is_optional
test_microg_spoof_patch_module_is_optional
test_boot_animation_module_is_optional_and_ordered
test_microg_locked_preparation_and_arguments
test_microg_signer_patch_selects_the_modos_companion_lock
test_microg_signer_mismatch_stops_before_artifact_fetch

test_scheduled_microg_and_exfat_share_one_checked_profile
test_microg_profile_uses_selected_source_sdk
test_microg_rejects_missing_or_invalid_source_sdk
test_disabled_microg_does_not_require_source_sdk
test_shizuku_prepares_for_supported_rom_profiles_and_provider_devices
test_shizuku_magisk_composes_rooted_catalog_profile
test_shizuku_paired_otas_share_shell_service
test_snatchlock_pilot_uses_locked_apk_only_for_local_output
test_lineage_both_modes_clear_vbmeta_flags
test_care_map_compatibility_scope
test_pdx235_publisher_preflight
test_pdx235_existing_output_prevents_patch_skip
test_pdx235_secondary_verification_failure_blocks_sidecars
test_module_verification_failure_blocks_sidecars
test_diagnostic_report_routing
test_diagnostic_failure_blocks_postflight_and_sidecars
test_existing_grapheneos_output_cannot_bypass_diagnostics
test_helper_uses_build_filesystem_scratch
test_fdroid_extension_request_is_rejected
test_unlocked_modules_preserve_extraction_order
test_shizuku_preparation_stages_fail_closed

echo "module selection tests passed"
