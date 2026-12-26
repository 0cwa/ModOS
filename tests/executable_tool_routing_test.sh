#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 PixeneOS contributors

set -eo pipefail

source src/util_functions.sh

set -u

TEST_ROOT="$(mktemp -d)"
trap 'rm -rf "${TEST_ROOT}"' EXIT

fail() {
  echo "$*" >&2
  exit 1
}

assert_file_equals() {
  local expected="${1}"
  local path="${2}"
  local actual=""

  if [[ -f "${path}" ]]; then
    actual="$(<"${path}")"
  fi
  [[ "${actual}" == "${expected}" ]] ||
    fail "Expected ${path} to contain '${expected}', got '${actual}'"
}

# Exercise the real inventory, URL builder and retry loop without network access.
test_signed_zip_acquisition_matches_selection_index() (
  WORKDIR="${TEST_ROOT}/signed module inputs"
  ROM_FAMILY=lineageos
  RESOLVED_ROOT_MODE=rootless
  ADDITIONALS[RETRY]=true
  ADDITIONALS[MY_AVBROOT_SETUP]=false
  local signed key
  signed="$(python3 - <<'PYTHON'
import json
from pathlib import Path
entries = json.loads(Path("tools/modules/selection.json").read_text())["modules"]
print(" ".join(sorted(m["helper_id"] for m in entries if m["route"] == "signed-zip")))
PYTHON
  )"
  [[ -n "$signed" ]] || fail "No signed modules in selection index"
  for key in $signed; do ADDITIONALS[${key^^}]=true; done
  local -a downloads=()
  bootstrap_executable_tools() { :; }
  get() {
    local module="$1" version="${VERSION[${1^^}]}"
    local archive="${DOMAIN}/chenxiaolong/${module}/releases/download/v${version}/${module}-${version}-release.zip"
    [[ "$2" == "$archive" && "$3" == "$archive.sig" ]] || fail "Wrong artifact pair for $module"
    downloads+=("$module")
    : >"${WORKDIR}/modules/$module.zip"
    # Missing signature on the first Custota attempt must retry the pair.
    if [[ $module != custota || $RETRY_COUNT != 0 ]]; then
      : >"${WORKDIR}/signatures/$module.zip.sig"
    fi
  }
  check_and_download_dependencies >/dev/null
  local actual
  actual="$(printf '%s\n' "${downloads[@]}" | LC_ALL=C sort | paste -sd ' ' -)"
  [[ "$actual" == "$(printf '%s\n' $signed custota | LC_ALL=C sort | paste -sd ' ' -)" ]] ||
    fail "Unexpected signed module downloads: ${downloads[*]}"
  downloads=()
  check_and_download_dependencies >/dev/null
  [[ ${#downloads[@]} == 0 ]] || fail "Downloaded cached module pairs again"
)

test_executables_are_bootstrapped_once_in_supported_order() (
  local root="${TEST_ROOT}/batch"
  WORKDIR="${root}/work"
  ADDITIONALS[RETRY]="false"
  ADDITIONALS[ROOT]="false"

  make_directories() { mkdir -p "${WORKDIR}"; }
  supported_tools() {
    echo "avbroot disabled-legacy afsr custota-tool enabled-legacy"
  }
  flag_check() {
    case "${1}" in
      disabled-legacy) echo false ;;
      *) echo true ;;
    esac
  }
  bootstrap_executable_tools() { printf '%s\n' "$*" >"${root}/bootstrap"; }
  download_dependencies() { printf '%s\n' "${1}" >>"${root}/downloads"; }
  verify_downloads() { printf '%s\n' "${1}" >>"${root}/verified"; }

  mkdir -p "${root}"
  check_and_download_dependencies >/dev/null

  assert_file_equals "avbroot afsr custota-tool" "${root}/bootstrap"
  assert_file_equals "enabled-legacy" "${root}/downloads"
  assert_file_equals "enabled-legacy" "${root}/verified"
)

test_disabled_executables_are_not_bootstrapped() (
  local root="${TEST_ROOT}/disabled-bootstrap"
  WORKDIR="${root}/work"
  ADDITIONALS[RETRY]="false"
  ADDITIONALS[ROOT]="false"

  make_directories() { mkdir -p "${WORKDIR}"; }
  supported_tools() { echo "avbroot afsr custota-tool"; }
  flag_check() { echo false; }
  bootstrap_executable_tools() { touch "${root}/bootstrap"; }
  download_dependencies() { touch "${root}/legacy-download"; }
  verify_downloads() { touch "${root}/legacy-verify"; }

  mkdir -p "${root}"
  check_and_download_dependencies >/dev/null

  [[ ! -e "${root}/bootstrap" ]] || fail "Disabled executable was bootstrapped"
  [[ ! -e "${root}/legacy-download" ]] ||
    fail "Disabled executable reached legacy acquisition"
  [[ ! -e "${root}/legacy-verify" ]] ||
    fail "Disabled executable reached legacy verification"
)

test_bootstrap_failure_stops_before_legacy_acquisition() (
  local root="${TEST_ROOT}/bootstrap-failure"
  local result
  WORKDIR="${root}/work"
  ADDITIONALS[RETRY]="false"
  ADDITIONALS[ROOT]="false"

  make_directories() { mkdir -p "${WORKDIR}"; }
  supported_tools() { echo "avbroot enabled-legacy"; }
  flag_check() { echo true; }
  bootstrap_executable_tools() { return 42; }
  download_dependencies() { touch "${root}/legacy-download"; }
  verify_downloads() { touch "${root}/legacy-verify"; }

  mkdir -p "${root}"
  set +e
  check_and_download_dependencies >/dev/null
  result=$?
  set -e

  [[ "${result}" -ne 0 ]] || fail "Bootstrap failure was reported as success"
  [[ ! -e "${root}/legacy-download" ]] ||
    fail "Legacy acquisition ran after bootstrap failure"
  [[ ! -e "${root}/legacy-verify" ]] ||
    fail "Legacy verification ran after bootstrap failure"
)

test_env_setup_resolves_only_enabled_executables() (
  local root="${TEST_ROOT}/enabled-env"
  local old_path="/usr/local/bin:/usr/bin"
  local avb_digest="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  local custota_digest="cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
  WORKDIR="${root}/work"
  PATH="${old_path}"
  ADDITIONALS[AVBROOT]="true"
  ADDITIONALS[AFSR]="false"
  ADDITIONALS[CUSTOTA_TOOL]="true"
  PIXENEOS_AFSR_BIN="stale-disabled-value"

  my_avbroot_setup() { :; }
  enable_venv() { :; }
  resolve_executable_tool() {
    printf '%s\n' "${1}" >>"${root}/resolved"
    case "${1}" in
      avbroot) echo "/opt/pixene/by-sha256/${avb_digest}/avbroot" ;;
      custota-tool) echo "/opt/pixene/by-sha256/${custota_digest}/custota-tool" ;;
      *) return 99 ;;
    esac
  }

  mkdir -p "${WORKDIR}/tools/my-avbroot-setup"
  env_setup >/dev/null

  assert_file_equals $'avbroot\ncustota-tool' "${root}/resolved"
  [[ "${PIXENEOS_AVBROOT_BIN}" == "/opt/pixene/by-sha256/${avb_digest}/avbroot" ]] ||
    fail "Enabled avbroot was not exported"
  [[ "${PIXENEOS_CUSTOTA_TOOL_BIN}" == "/opt/pixene/by-sha256/${custota_digest}/custota-tool" ]] ||
    fail "Enabled custota-tool was not exported"
  [[ -z "${PIXENEOS_AFSR_BIN+x}" ]] || fail "Disabled afsr export was retained"
  [[ "${PATH}" == "/opt/pixene/by-sha256/${avb_digest}:/opt/pixene/by-sha256/${custota_digest}:${old_path}" ]] ||
    fail "PATH does not contain only enabled digest-bound directories: ${PATH}"
)

test_env_setup_resolve_failure_is_transactional() (
  local root="${TEST_ROOT}/resolve-failure"
  local old_path="/caller/bin:/usr/bin"
  local old_prefix="/old/pixene/avbroot:/old/pixene/afsr"
  local result
  WORKDIR="${root}/work"
  PATH="${old_prefix}:${old_path}"
  ADDITIONALS[AVBROOT]="true"
  ADDITIONALS[AFSR]="true"
  ADDITIONALS[CUSTOTA_TOOL]="false"
  PIXENEOS_AVBROOT_BIN="/old/pixene/avbroot/avbroot"
  PIXENEOS_AFSR_BIN="/old/pixene/afsr/afsr"
  PIXENEOS_CUSTOTA_TOOL_BIN="stale-disabled-value"
  PIXENEOS_EXECUTABLE_PATH_PREFIX="${old_prefix}"
  PIXENEOS_EXECUTABLE_BASE_PATH="${old_path}"

  my_avbroot_setup() { touch "${root}/helper-mutated"; }
  enable_venv() { touch "${root}/venv-enabled"; }
  resolve_executable_tool() {
    case "${1}" in
      avbroot) echo "/opt/pixene/by-sha256/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/avbroot" ;;
      *) return 55 ;;
    esac
  }

  mkdir -p "${WORKDIR}/tools/my-avbroot-setup"
  set +e
  env_setup >/dev/null
  result=$?
  set -e

  [[ "${result}" -ne 0 ]] || fail "Resolve failure was reported as success"
  [[ "${PATH}" == "${old_path}" ]] || fail "Stale injected PATH survived resolve failure"
  [[ -z "${PIXENEOS_AVBROOT_BIN+x}" ]] ||
    fail "Stale avbroot export survived resolve failure"
  [[ -z "${PIXENEOS_AFSR_BIN+x}" ]] || fail "Stale afsr export survived resolve failure"
  [[ -z "${PIXENEOS_CUSTOTA_TOOL_BIN+x}" ]] ||
    fail "Stale custota-tool export survived resolve failure"
  [[ -z "${PIXENEOS_EXECUTABLE_PATH_PREFIX+x}" ]] ||
    fail "Stale injected PATH tracking survived resolve failure"
  [[ ! -e "${root}/helper-mutated" ]] ||
    fail "Helper source was mutated before all executable resolution succeeded"
  [[ ! -e "${root}/venv-enabled" ]] || fail "Environment setup continued after resolve failure"
)

test_repeated_env_setup_removes_disabled_tool_bindings() (
  local root="${TEST_ROOT}/repeated-env"
  local old_path="/caller/bin:/usr/bin"
  local avb_digest="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  local afsr_digest="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
  WORKDIR="${root}/work"
  PATH="${old_path}"
  ADDITIONALS[AVBROOT]="true"
  ADDITIONALS[AFSR]="true"
  ADDITIONALS[CUSTOTA_TOOL]="false"

  my_avbroot_setup() { :; }
  enable_venv() { :; }
  resolve_executable_tool() {
    case "${1}" in
      avbroot) echo "/opt/pixene/by-sha256/${avb_digest}/avbroot" ;;
      afsr) echo "/opt/pixene/by-sha256/${afsr_digest}/afsr" ;;
      *) return 99 ;;
    esac
  }

  mkdir -p "${WORKDIR}/tools/my-avbroot-setup"
  env_setup >/dev/null
  [[ "${PATH}" == "/opt/pixene/by-sha256/${avb_digest}:/opt/pixene/by-sha256/${afsr_digest}:${old_path}" ]] ||
    fail "Initial executable PATH was not constructed as expected"

  PATH="${PATH}:/caller/added-after-setup"
  ADDITIONALS[AFSR]="false"
  env_setup >/dev/null

  [[ -z "${PIXENEOS_AFSR_BIN+x}" ]] || fail "Disabled afsr export survived repeated setup"
  [[ "${PATH}" == "/opt/pixene/by-sha256/${avb_digest}:${old_path}:/caller/added-after-setup" ]] ||
    fail "Repeated setup retained or duplicated an injected tool directory: ${PATH}"
  [[ "${PIXENEOS_EXECUTABLE_BASE_PATH}" == "${old_path}:/caller/added-after-setup" ]] ||
    fail "Caller base PATH was not preserved"
)

test_runner_constructs_exact_fd_bound_command() (
  local root="${TEST_ROOT}/runner-command"
  WORKDIR="${root}/work"
  local repository_root="$(pwd -P)"

  mkdir -p "${root}"
  python3() { printf '%s\n' "$*" >"${root}/python-args"; }
  run_executable_tool avbroot key generate-key -o "/output/key"

  assert_file_equals \
    "${repository_root}/src/bootstrap_executable_tools.py --workdir ${WORKDIR} run avbroot -- key generate-key -o /output/key" \
    "${root}/python-args"
)

test_helper_runner_prefix_survives_cwd_and_path_changes() (
  local root="${TEST_ROOT}/helper runner"
  local repository_root="$(pwd -P)"
  local prefix
  WORKDIR="${root}/work directory"
  mkdir -p "${WORKDIR}" "${root}/elsewhere"
  prefix="$(executable_tool_runner_prefix_json)"

  python3 - "${prefix}" "${repository_root}" "${WORKDIR}" "${root}/elsewhere" <<'PYTEST'
import json
import os
import subprocess
import sys
prefix = json.loads(sys.argv[1])
assert prefix == [os.path.abspath(sys.executable), "-E", "-s",
                  sys.argv[2] + "/src/bootstrap_executable_tools.py",
                  "--workdir", sys.argv[3], "run"]
# The real bootstrap imports its sibling modules and starts from a foreign cwd
# with no PATH candidates. A relative interpreter/script or bare tool fails.
result = subprocess.run(prefix + ["--help"], cwd=sys.argv[4],
                        env={"PATH": "/nonexistent", "PYTHONPATH": "/nonexistent"},
                        capture_output=True, text=True)
assert result.returncode == 0, result.stderr
assert " tool ..." in result.stdout
PYTEST
)

# Fake the OTA extractor and filesystem reader, not the digest check.
test_nightzuku_checks_both_finished_outputs() (
  WORKDIR="$TEST_ROOT/nightzuku outputs"
  mkdir -p "$WORKDIR"
  ADDITIONALS[BOOT_ANIMATION]=false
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
  if verify_requested_module_outputs; then
    fail "Nightzuku verification accepted an official APK in the Magisk output"
  fi
  printf '%s' nightzuku >"${OUTPUTS[PATCHED_OTA_MAGISK]}"
  verify_requested_module_outputs || fail "Nightzuku verification rejected both reviewed APKs"
)

test_module_output_selection_and_cleanup() (
  WORKDIR="$TEST_ROOT/module outputs"
  mkdir -p "$WORKDIR"
  ADDITIONALS[BOOT_ANIMATION]=true
  ADDITIONALS[SHIZUKU]=false
  OUTPUTS[PATCHED_OTA]="$WORKDIR/single.zip"
  OUTPUTS[PATCHED_OTA_ROOTLESS]="$WORKDIR/rootless.zip"
  OUTPUTS[PATCHED_OTA_MAGISK]="$WORKDIR/magisk.zip"
  verify_boot_animation_ota() {
    echo "$1" >>"$WORKDIR/checked"
    [[ "$1" != "${OUTPUTS[PATCHED_OTA_MAGISK]}" ]]
  }
  for RESOLVED_ROOT_MODE in rootless magisk; do
    : >"$WORKDIR/checked"
    verify_requested_module_outputs || fail "Rejected single $RESOLVED_ROOT_MODE output"
    assert_file_equals "${OUTPUTS[PATCHED_OTA]}" "$WORKDIR/checked"
  done

  RESOLVED_ROOT_MODE=both
  : >"$WORKDIR/checked"
  touch "$WORKDIR"/{rootless,magisk}.zip{,.csig}
  if verify_requested_module_outputs; then
    fail "Accepted a failed Magisk boot animation check"
  fi
  assert_file_equals "$WORKDIR/rootless.zip"$'\n'"$WORKDIR/magisk.zip" "$WORKDIR/checked"
  [[ -f "$WORKDIR/rootless.zip" && -f "$WORKDIR/rootless.zip.csig" &&
     ! -e "$WORKDIR/magisk.zip" && ! -e "$WORKDIR/magisk.zip.csig" ]] ||
    fail "Boot animation failure must remove only the failed OTA and signature"

  RESOLVED_ROOT_MODE=unknown
  : >"$WORKDIR/checked"
  if verify_requested_module_outputs; then fail "Accepted unknown output mode"; fi
  ADDITIONALS[BOOT_ANIMATION]=false
  verify_requested_module_outputs || fail "Disabled checks required an output mode"
  [[ ! -s "$WORKDIR/checked" ]] || fail "Inspected an unexpected output"
)

test_boot_animation_verification_uses_authenticated_runner() (
  local root="${TEST_ROOT}/boot-animation runner"
  WORKDIR="${root}/work"
  mkdir -p "${WORKDIR}"
  local ota="${root}/candidate.zip"
  printf 'OTA fixture' > "${ota}"
  _resolve_boot_animation_payloads
  # The real payload verifier runs; only tool output acquisition is simulated
  # at its existing runner boundary. A pathname-only execution is forbidden.
  resolve_executable_tool() { fail 'Boot animation bypassed authenticated execution'; }
  run_executable_tool() {
    local tool="${1}" command="${2}" directory='' raw='' tree='' flag
    shift 2
    printf '%s\n' "${tool}" >> "${root}/runner-calls"
    while [[ "$#" -gt 0 ]]; do
      flag="${1}"; shift
      case "${flag}" in
        --directory) directory="${1}"; shift ;;
        --output-raw) raw="${1}"; shift ;;
        --output-tree) tree="${1}"; shift ;;
      esac
    done
    case "${tool}:${command}" in
      avbroot:ota) printf 'image fixture' > "${directory}/product.img" ;;
      avbroot:avb) printf 'raw fixture' > "${raw}" ;;
      afsr:unpack)
        mkdir -p "${tree}/media"
        python3 - "${BOOT_ANIMATION_LIGHT_PAYLOAD}" "${BOOT_ANIMATION_DARK_PAYLOAD}" "${tree}" <<'PYTEST'
import importlib.util
from pathlib import Path
import sys
spec = importlib.util.spec_from_file_location('boot', 'src/boot_animation.py')
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
light, dark = module.resolve_runtime_payloads(sys.argv[1], sys.argv[2])
media = Path(sys.argv[3]) / 'media'
(media / 'bootanimation.zip').write_bytes(light)
(media / 'bootanimation-dark.zip').write_bytes(dark)
PYTEST
        ;;
      *) fail 'Unexpected tool request in boot-animation verifier' ;;
    esac
  }
  verify_boot_animation_ota "${ota}" >/dev/null
  assert_file_equals $'avbroot\navbroot\nafsr' "${root}/runner-calls"
  run_executable_tool() { return 66; }
  if verify_boot_animation_ota "${ota}" >/dev/null 2>&1; then
    fail 'Boot-animation verification accepted failed authenticated execution'
  fi
)

test_runner_failure_prevents_generate_keys_fallback_execution() (
  local root="${TEST_ROOT}/generate-keys"
  local result
  WORKDIR="${root}/work"
  PATH="${root}/bin:/usr/bin"

  mkdir -p "${root}/bin"
  printf '#!/usr/bin/env bash\ntouch %q\n' "${root}/executed" >"${root}/bin/avbroot"
  chmod 0755 "${root}/bin/avbroot"
  run_executable_tool() { return 66; }
  base64_encode() { touch "${root}/base64-ran"; }

  set +e
  generate_keys >/dev/null 2>&1
  result=$?
  set -e

  [[ "${result}" -ne 0 ]] || fail "Runner failure was reported as success"
  [[ ! -e "${root}/executed" ]] || fail "PATH fallback ran after runner failure"
  [[ ! -e "${root}/base64-ran" ]] || fail "Key processing continued after runner failure"
)

test_pixene_avbroot_calls_preserve_exact_arguments() (
  local root="${TEST_ROOT}/runner-arguments"
  WORKDIR="${root}/work"
  GRAPHENEOS[OTA_TARGET]="official"
  KEYS[AVB]="${root}/keys/avb.key"
  KEYS[OTA]="${root}/keys/ota.key"
  KEYS[PKMD]="${root}/keys/avb_pkmd.bin"
  KEYS[CERT_OTA]="${root}/keys/ota.crt"

  run_executable_tool() {
    printf '%s\n' "$*" >>"${root}/runner-args"
    if [[ "${1} ${2} ${3}" == "avbroot ota extract" ]]; then
      # The current structured extractor writes the root vbmeta key directly.
      printf 'fixture-root-vbmeta-public-key' >"${WORKDIR}/extracted/avb_pkmd.bin"
    fi
  }
  base64_encode() { :; }
  unzip() { :; }

  mkdir -p "${WORKDIR}/extracted/extracts"
  generate_keys >/dev/null
  extract_official_keys >/dev/null

  assert_file_equals \
    "$(printf '%s\n' \
      "avbroot key generate-key -o ${KEYS[AVB]}" \
      "avbroot key generate-key -o ${KEYS[OTA]}" \
      "avbroot key encode-avb -k ${KEYS[AVB]} -o ${KEYS[PKMD]}" \
      "avbroot key generate-cert -k ${KEYS[OTA]} -o ${KEYS[CERT_OTA]}" \
      "avbroot ota extract --input ${WORKDIR}/official.zip --directory ${WORKDIR}/extracted/extracts --all --public-key-avb ${WORKDIR}/extracted/avb_pkmd.bin")" \
    "${root}/runner-args"
)

test_legacy_acquisition_rejects_locked_executables() (
  local root="${TEST_ROOT}/legacy-guard"
  WORKDIR="${root}/work"
  INTERACTIVE_MODE="false"
  get() { touch "${root}/legacy-get"; }

  mkdir -p "${root}"
  local tool
  for tool in avbroot afsr custota-tool; do
    if url_constructor "${tool}" false >/dev/null 2>&1; then
      fail "Legacy URL construction accepted ${tool}"
    fi
  done
  [[ ! -e "${root}/legacy-get" ]] || fail "Legacy get ran for locked executable"
)

test_direct_legacy_get_and_verify_reject_locked_executables() (
  local root="${TEST_ROOT}/direct-legacy-guards"
  WORKDIR="${root}/work"

  mkdir -p "${WORKDIR}/modules" "${WORKDIR}/signatures" "${WORKDIR}/tools"
  local tool
  for tool in avbroot afsr custota-tool; do
    if get "${tool}" "https://fixtures.invalid/${tool}.zip" \
      "https://fixtures.invalid/${tool}.zip.sig" >/dev/null 2>&1; then
      fail "Direct legacy get accepted ${tool}"
    fi
    if verify_downloads "${tool}" >/dev/null 2>&1; then
      fail "Legacy verification accepted ${tool}"
    fi
  done
  [[ -z "$(find "${WORKDIR}" -type f -print -quit)" ]] ||
    fail "Direct legacy guards created an executable artifact"
)

test_signed_zip_acquisition_matches_selection_index
test_executables_are_bootstrapped_once_in_supported_order
test_disabled_executables_are_not_bootstrapped
test_bootstrap_failure_stops_before_legacy_acquisition
test_env_setup_resolves_only_enabled_executables
test_env_setup_resolve_failure_is_transactional
test_repeated_env_setup_removes_disabled_tool_bindings
test_runner_constructs_exact_fd_bound_command
test_helper_runner_prefix_survives_cwd_and_path_changes
test_boot_animation_verification_uses_authenticated_runner
test_nightzuku_checks_both_finished_outputs
test_module_output_selection_and_cleanup
test_runner_failure_prevents_generate_keys_fallback_execution
test_pixene_avbroot_calls_preserve_exact_arguments
test_legacy_acquisition_rejects_locked_executables
test_direct_legacy_get_and_verify_reject_locked_executables

echo "executable tool routing tests passed"
