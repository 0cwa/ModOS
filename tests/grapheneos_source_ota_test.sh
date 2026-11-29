#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later

set -eo pipefail
source src/util_functions.sh
set -u

test_dir="$(mktemp -d)"
trap 'rm -rf -- "${test_dir}"' EXIT

fail() { echo "${*}" >&2; exit 1; }

python3 - "${test_dir}" <<'PY'
from pathlib import Path
import sys
import zipfile

root = Path(sys.argv[1])


def field(number, value):
    assert len(value) < 128
    return bytes((number << 3 | 2, len(value))) + value


def fixture(name, device=b'shiba', build=b'2026111800', sdk=b'37', modern=True):
    postcondition = field(1, device) + field(3, build)
    if sdk is not None:
        postcondition += field(5, sdk)
    with zipfile.ZipFile(root / (name + '.zip'), 'w') as archive:
        # A conflicting SDK in the legacy representation must be ignored.
        archive.writestr('META-INF/com/android/metadata', 'post-sdk-level=36\n')
        if modern:
            archive.writestr('META-INF/com/android/metadata.pb', field(6, postcondition))


fixture('valid')
fixture('missing-sdk', sdk=None)
fixture('malformed-sdk', sdk=b'3x')
fixture('wrong-device', device=b'husky')
fixture('wrong-build', build=b'2026111700')
fixture('legacy-only', modern=False)
fixture('different-bytes', sdk=b'38')
PY

# Reuse the production provider/patch routing and protobuf reader. The fixture
# ZIPs have no payload, so mock the cryptographic verifier and patch backend.
run_case() (
  local name="${1}" fixture="${2}" error="${3:-}" expected_sdk="${4:-37}"
  WORKDIR="${test_dir}/${name}"
  mkdir -p -- "${WORKDIR}"
  ROM_FAMILY=grapheneos
  DEVICE_NAME=shiba
  ROOT_MODE=both
  MAGISK[PREINIT]=sda10
  INTERACTIVE_MODE=true
  CLEANUP=true
  VIRTUAL_ENV=fixture
  resolve_rom_profile
  GRAPHENEOS[OTA_TARGET]='shiba-ota_update-2026111800'
  GRAPHENEOS[OTA_URL]='https://releases.grapheneos.org/shiba-ota_update-2026111800.zip'
  VERSION[GRAPHENEOS]=2026111800
  ROM_OTA_API_LEVEL=99 # A stale SDK must have no effect on GrapheneOS builds.
  ADDITIONALS[SHIZUKU]=true
  ADDITIONALS[MICROG]=false
  ADDITIONALS[SNATCHLOCK]=false
  ADDITIONALS[EXFATPROGS_FSCK]=false
  ADDITIONALS[BOOT_ANIMATION]=false
  ADDITIONALS[DISABLE_SYSTEM_UPDATER]=false
  ADDITIONALS[MICROG_SPOOF_PATCH]=false
  OUTPUTS[PATCHED_OTA]="${WORKDIR}/patched.zip"
  OUTPUTS[PATCHED_OTA_MAGISK]="${WORKDIR}/patched-magisk.zip"
  OUTPUTS[OTA_METADATA_ROOTLESS]="${WORKDIR}/rootless.json"
  OUTPUTS[OTA_METADATA_MAGISK]="${WORKDIR}/magisk.json"
  download="${WORKDIR}/${GRAPHENEOS[OTA_TARGET]}.zip"
  cp -- "${test_dir}/${fixture}.zip" "${download}"

  helper_repository_preflight() { :; }
  generate_ota_info() { :; }
  env_setup() { :; }
  helper_contract_preflight() { :; }
  prepare_adapter_extension() { :; }
  prepare_shizuku_module() { :; }
  verify_requested_root_outputs() { :; }
  verify_requested_boot_animation_outputs() { :; }
  generate_custota_variant_sidecars() { :; }
  deactivate() { :; }
  extract_official_keys() { fail 'read publisher identity from incoming ZIP'; }

  run_executable_tool() {
    [[ "$#" == 9 && "$1 $2 $3 $4" == 'avbroot ota verify --input' &&
      "$6 $7 $8 $9" == '--cert-ota trust/grapheneos/shiba/ota.x509.pem --public-key-avb trust/grapheneos/shiba/avb-public-key.bin' ]] ||
      fail "unexpected verifier invocation: $*"
    [[ "$5" == "${WORKDIR}"/source-ota.*/"${GRAPHENEOS[OTA_TARGET]}.zip" &&
      "$(stat -c '%a' -- "$(dirname -- "$5")")" == 700 && "$(stat -c '%a' -- "$5")" == 400 ]] ||
      fail 'verifier input was not privately staged'
    printf '%s\n' "$5" >"${WORKDIR}/verified-path"
    printf 'verify\n' >>"${WORKDIR}/events"
    if [[ "${name}" == publisher ]]; then
      return 1
    fi
    if [[ "${name}" == replaced-during-verify ]]; then
      cp --remove-destination -- "${test_dir}/different-bytes.zip" "$5"
    fi
  }

  prepare_locked_catalog_modules() {
    [[ "${ROM_OTA_API_LEVEL}" == "${expected_sdk}" ]] || fail "unexpected SDK ${ROM_OTA_API_LEVEL}"
    printf 'catalog\n' >>"${WORKDIR}/events"
    case "${name}" in
      replaced-after-catalog)
        cp --remove-destination -- "${test_dir}/different-bytes.zip" \
          "$(<"${WORKDIR}/verified-path")"
        ;;
      replaced-download)
        cp --remove-destination -- "${test_dir}/different-bytes.zip" "${download}"
        ;;
    esac
  }

  run_patch_helper_with_diagnostics() {
    [[ "$1" == "$(<"${WORKDIR}/verified-path")" ]] || fail 'patch input differs from verified path'
    cmp -- "$1" "${test_dir}/${fixture}.zip" || fail 'patch input differs from verified bytes'
    [[ " $* " == *" --input $1 "* &&
      " $* " == *' --verify-cert-ota trust/grapheneos/shiba/ota.x509.pem '* &&
      " $* " == *' --verify-public-key-avb trust/grapheneos/shiba/avb-public-key.bin '* &&
      " $* " == *' --patch-arg=--rootless '* &&
      " $* " == *' --secondary-patch-arg=--magisk '* ]] || fail 'unexpected helper arguments'
    printf 'patch\n' >>"${WORKDIR}/events"
  }

  if [[ -z "${error}" ]]; then
    create_and_make_release >"${WORKDIR}/log" 2>&1 || fail "$(<"${WORKDIR}/log")"
    [[ "$(<"${WORKDIR}/events")" == $'verify\ncatalog\npatch' ]] || fail 'unexpected patch ordering'
  else
    if create_and_make_release >"${WORKDIR}/log" 2>&1; then
      fail "${name}: invalid source was accepted"
    fi
    grep -Fq "${error}" "${WORKDIR}/log" || fail "$(<"${WORKDIR}/log")"
    local stages=verify
    [[ "${name}" != replaced-after-catalog ]] || stages=$'verify\ncatalog'
    [[ "$(<"${WORKDIR}/events")" == "${stages}" ]] || fail "${name}: source reached an unexpected stage"
  fi
  [[ ! -e "$(<"${WORKDIR}/verified-path")" ]] || fail 'staged OTA was not removed'
)

run_case valid valid
run_case alternate-sdk different-bytes '' 38
run_case publisher valid 'upstream GrapheneOS OTA authentication failed'
run_case missing-sdk missing-sdk 'missing or malformed OTA postcondition SDK level'
run_case malformed-sdk malformed-sdk 'missing or malformed OTA postcondition SDK level'
run_case wrong-device wrong-device 'OTA postcondition does not match the selected device'
run_case wrong-build wrong-build 'OTA postcondition does not match the selected build'
run_case legacy-only legacy-only 'expected one bounded META-INF/com/android/metadata.pb entry'
run_case replaced-during-verify valid 'source OTA changed after staging'
run_case replaced-after-catalog valid 'source OTA changed after staging'
run_case replaced-download valid

# The real entry point must reject a requested module for an unpinned target
# before consulting the provider. Replace curl with an observable failure.
(
  curl() { touch "${test_dir}/provider-contacted"; return 1; }
  export -f curl
  export test_dir
  if INTERACTIVE_MODE=false ROM_FAMILY=grapheneos DEVICE_NAME=husky ROOT_MODE=rootless \
    ADDITIONALS_SHIZUKU=true bash src/main.sh >"${test_dir}/preflight.log" 2>&1; then
    fail 'an unpinned GrapheneOS Shizuku build was accepted'
  fi
  grep -Fq 'no reviewed GrapheneOS source signing pins for husky' "${test_dir}/preflight.log" ||
    fail "$(<"${test_dir}/preflight.log")"
  [[ ! -e "${test_dir}/provider-contacted" ]] || fail 'preflight contacted the OTA provider'
)

# Exercise the matrix's actual Bash body, including the env.toml fallback.
matrix_script="$(awk '
  /name: Resolve device matrix/ { matrix = 1 }
  matrix && /^  release:/ { exit }
  matrix && /run: \|/ { body = 1; next }
  body { sub(/^          /, ""); print }
' .github/workflows/multi-release.yml)"
export GITHUB_OUTPUT="${test_dir}/matrix-output"
DEVICES_INPUT='' ROOT_INPUT=false ROOT_MODE_INPUT='' SHIZUKU_INPUT=false bash -c "${matrix_script}"
grep -Fxq 'devices=[{"device":"shiba","preinit":"sda10"}]' "${GITHUB_OUTPUT}" || fail 'wrong default matrix'
DEVICES_INPUT=shiba ROOT_INPUT=false ROOT_MODE_INPUT='' SHIZUKU_INPUT=true bash -c "${matrix_script}"
if DEVICES_INPUT='shiba, husky' ROOT_INPUT=false ROOT_MODE_INPUT='' SHIZUKU_INPUT=true \
  bash -c "${matrix_script}" >"${test_dir}/matrix.log" 2>&1; then
  fail 'mixed graph accepted an explicit Shizuku selection'
fi
grep -Fq 'no reviewed GrapheneOS source signing pins for husky' "${test_dir}/matrix.log" ||
  fail "$(<"${test_dir}/matrix.log")"
DEVICES_INPUT='shiba, husky' ROOT_INPUT=false ROOT_MODE_INPUT='' SHIZUKU_INPUT=false bash -c "${matrix_script}"

echo 'GrapheneOS source OTA fixture tests passed.'
