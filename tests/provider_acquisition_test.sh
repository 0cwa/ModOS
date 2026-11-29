#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2024-2026 PixeneOS contributors

set -euo pipefail

[[ -f src/fetcher.sh ]] || {
  echo "missing OTA fetcher: src/fetcher.sh" >&2
  exit 1
}
source src/fetcher.sh

fail() {
  echo "$*" >&2
  exit 1
}

assert_equals() {
  local expected="${1}"
  local actual="${2}"
  local context="${3}"

  [[ "${actual}" == "${expected}" ]] ||
    fail "${context}: expected ${expected}, got ${actual}"
}

mock_magisk_tags() {
  if [[ "${1:-}" == "ls-remote" ]]; then
    printf '1111111111111111111111111111111111111111\trefs/tags/v28.1\n'
    printf '2222222222222222222222222222222222222222\trefs/tags/v29.0\n'
    return 0
  fi
  fail "unexpected git invocation: $*"
}

reset_acquisition_fixture() {
  unset GRAPHENEOS_VERSION GRAPHENEOS_UPDATE_CHANNEL ROM_UPDATE_TYPE PIXENEOS_DEVELOPMENT_PROFILE
  VERSION[GRAPHENEOS]=""
  VERSION[MAGISK]=""
  GRAPHENEOS[OTA_URL]=""
  GRAPHENEOS[OTA_TARGET]=""
  ROM_OTA_SHA256=""
  ROM_OTA_API_LEVEL=""
  ADDITIONALS_MAS_COMPATIBLE_SEPOLICY=""
}

test_pinned_magisk_version_skips_tag_discovery() (
  reset_acquisition_fixture
  ROM_FAMILY="grapheneos"
  DEVICE_NAME="shiba"
  VERSION[MAGISK]="v30.7"

  git() { fail "pinned Magisk version unexpectedly queried git tags"; }
  curl() {
    local url="${!#}"
    [[ "${url}" == "https://releases.grapheneos.org/shiba-stable" ]] ||
      fail "unexpected GrapheneOS metadata URL: ${url}"
    printf '%s\n' '2026071700 1784260800'
  }

  get_latest_version >/dev/null
  assert_equals "v30.7" "${VERSION[MAGISK]}" "pinned Magisk version"
)

test_grapheneos_text_metadata() (
  reset_acquisition_fixture
  ROM_FAMILY="grapheneos"
  DEVICE_NAME="shiba"
  ROM_OTA_API_LEVEL=37

  git() { mock_magisk_tags "$@"; }
  curl() {
    local url="${!#}"
    [[ "${url}" == "https://releases.grapheneos.org/shiba-stable" ]] ||
      fail "unexpected GrapheneOS metadata URL: ${url}"
    printf '%s\n' '2026071700 1784260800'
  }

  get_latest_version >/dev/null

  assert_equals "2026071700" "${VERSION[GRAPHENEOS]}" \
    "GrapheneOS version"
  assert_equals "shiba-ota_update-2026071700" \
    "${GRAPHENEOS[OTA_TARGET]}" "GrapheneOS OTA target"
  assert_equals \
    "https://releases.grapheneos.org/shiba-ota_update-2026071700.zip" \
    "${GRAPHENEOS[OTA_URL]}" "GrapheneOS OTA URL"
  assert_equals "v29.0" "${VERSION[MAGISK]}" "Magisk version"
  assert_equals "" "${ROM_OTA_SHA256}" "GrapheneOS digest availability"
  assert_equals "" "${ROM_OTA_API_LEVEL}" "GrapheneOS clears prior source SDK"
)

test_lineageos_v2_metadata() (
  reset_acquisition_fixture
  ROM_FAMILY="lineageos"
  DEVICE_NAME="pdx235"

  git() { mock_magisk_tags "$@"; }
  curl() {
    local url="${!#}"
    [[ "${url}" == \
      "https://download.lineageos.org/api/v2/devices/pdx235/builds" ]] ||
      fail "unexpected LineageOS metadata URL: ${url}"
    printf '%s\n' '[
      {
        "date": "2026-07-16",
        "datetime": 1784185320,
        "files": [
          {
            "filename": "lineage-23.2-20260716-nightly-pdx235-signed.zip",
            "os_sdk_level": 36,
            "sha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            "type": "nightly",
            "url": "https://mirrorbits.lineageos.org/full/pdx235/20260716/lineage-23.2-20260716-nightly-pdx235-signed.zip"
          }
        ],
        "type": "nightly",
        "version": "23.2"
      },
      {
        "date": "2026-07-17",
        "datetime": 1784271720,
        "files": [
          {
            "filename": "lineage-23.2-20260717-nightly-pdx235-signed.zip",
            "os_sdk_level": 36,
            "sha256": "df27d06052a79f0acc24e8862b70a0c32f188e4a6f107964c93bdb54ade7accc",
            "type": "nightly",
            "url": "https://mirrorbits.lineageos.org/full/pdx235/20260717/lineage-23.2-20260717-nightly-pdx235-signed.zip"
          },
          {
            "filename": "boot.img",
            "url": "https://mirrorbits.lineageos.org/full/pdx235/20260717/boot.img"
          }
        ],
        "type": "nightly",
        "version": "23.2"
      }
    ]'
  }

  get_latest_version >/dev/null

  assert_equals "20260717" "${VERSION[GRAPHENEOS]}" "LineageOS version"
  assert_equals "lineage-23.2-20260717-nightly-pdx235-signed" \
    "${GRAPHENEOS[OTA_TARGET]}" "LineageOS OTA target"
  assert_equals \
    "https://mirrorbits.lineageos.org/full/pdx235/20260717/lineage-23.2-20260717-nightly-pdx235-signed.zip" \
    "${GRAPHENEOS[OTA_URL]}" "LineageOS OTA URL"
  assert_equals "v29.0" "${VERSION[MAGISK]}" "Magisk version"
  assert_equals \
    "df27d06052a79f0acc24e8862b70a0c32f188e4a6f107964c93bdb54ade7accc" \
    "${ROM_OTA_SHA256}" "LineageOS OTA SHA-256"
  assert_equals 36 "${ROM_OTA_API_LEVEL}" "LineageOS source SDK"
)

test_lineageos_source_sdk_requires_positive_json_integer() (
  reset_acquisition_fixture
  ROM_FAMILY=lineageos
  DEVICE_NAME=pdx235
  local sdk_json

  git() { mock_magisk_tags "$@"; }
  curl() {
    python3 - "${sdk_json}" <<'PY'
import json
import sys

older = {
    "filename": "lineage-23.2-20261009-nightly-pdx235-signed.zip",
    "url": "https://mirrorbits.lineageos.org/full/pdx235/20261009/lineage-23.2-20261009-nightly-pdx235-signed.zip",
    "type": "nightly", "sha256": "a" * 64, "os_sdk_level": 36,
}
selected = {
    "filename": "lineage-24.0-20261106-nightly-pdx235-signed.zip",
    "url": "https://mirrorbits.lineageos.org/full/pdx235/20261106/lineage-24.0-20261106-nightly-pdx235-signed.zip",
    "type": "nightly", "sha256": "b" * 64,
}
if sys.argv[1] != "missing":
    selected["os_sdk_level"] = json.loads(sys.argv[1])
print(json.dumps([
    {"type": "nightly", "datetime": 1, "files": [older]},
    # Neither a build-level value nor another file can supply a missing SDK.
    {"type": "nightly", "datetime": 2, "os_sdk_level": 99, "files": [
        {"filename": "boot.img", "os_sdk_level": 98}, selected,
    ]},
]))
PY
  }

  for sdk_json in 36 37 38; do
    get_latest_version >/dev/null
    assert_equals "${sdk_json}" "${ROM_OTA_API_LEVEL}" 'selected file SDK is preserved'
    assert_equals lineage-24.0-20261106-nightly-pdx235-signed \
      "${GRAPHENEOS[OTA_TARGET]}" 'SDK comes from the selected OTA'
  done
  # Re-sourcing declarations during setup must preserve the selected metadata.
  source src/declarations.sh
  assert_equals 38 "${ROM_OTA_API_LEVEL}" 'selected SDK survives setup declarations'

  for sdk_json in missing null true false '"37"' 37.0 0 -1 '[]' '{}'; do
    ROM_OTA_API_LEVEL=36
    if get_latest_version >/dev/null 2>&1; then
      fail "invalid selected source SDK unexpectedly succeeded: ${sdk_json}"
    fi
    assert_equals "" "${ROM_OTA_API_LEVEL}" \
      "invalid SDK ${sdk_json} must not retain or fall back to API 36"
  done
)

test_lineageos_digest_verification() (
  local ota_path actual

  reset_acquisition_fixture
  ROM_FAMILY="lineageos"
  DEVICE_NAME="pdx235"
  resolve_rom_profile
  ota_path="$(mktemp)"
  trap 'rm -f -- "${ota_path}"' EXIT
  printf '%s' 'fixture OTA bytes' >"${ota_path}"
  actual="$(sha256sum -- "${ota_path}" | awk '{print $1}')"
  ROM_OTA_SHA256="${actual}"
  verify_rom_ota_digest "${ota_path}" ||
    fail "matching LineageOS OTA digest was rejected"

  ROM_OTA_SHA256="$(printf '0%.0s' {1..64})"
  if verify_rom_ota_digest "${ota_path}" >/dev/null 2>&1; then
    fail "mismatched LineageOS OTA digest unexpectedly succeeded"
  fi
)

test_invalid_grapheneos_metadata_fails_closed() (
  reset_acquisition_fixture
  ROM_FAMILY="grapheneos"
  DEVICE_NAME="shiba"
  ROM_OTA_API_LEVEL=37

  git() { mock_magisk_tags "$@"; }
  curl() { printf '%s\n' '<html>not release metadata</html>'; }

  if get_latest_version >/dev/null 2>&1; then
    fail "invalid GrapheneOS metadata unexpectedly succeeded"
  fi
  assert_equals "" "${ROM_OTA_API_LEVEL}" 'failed provider selection clears prior SDK'
)

test_unsafe_grapheneos_device_fails_closed() (
  reset_acquisition_fixture
  ROM_FAMILY="grapheneos"
  DEVICE_NAME="../shiba"
  ROM_OTA_API_LEVEL=37

  git() { mock_magisk_tags "$@"; }
  curl() { fail "unsafe GrapheneOS device reached the network"; }

  if get_latest_version >/dev/null 2>&1; then
    fail "unsafe GrapheneOS device unexpectedly succeeded"
  fi
  assert_equals "" "${ROM_OTA_API_LEVEL}" 'rejected source identity clears prior SDK'
)

test_unsafe_lineageos_metadata_fails_closed() (
  reset_acquisition_fixture
  ROM_FAMILY="lineageos"
  DEVICE_NAME="pdx235"

  git() { mock_magisk_tags "$@"; }
  curl() {
    printf '%s\n' '[{
      "date": "2026-07-17",
      "files": [{
        "filename": "lineage-23.2-20260717-nightly-pdx235-signed.zip",
        "os_sdk_level": 36,
        "sha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
        "type": "nightly",
        "url": "http://mirror.example/lineage-23.2-20260717-nightly-pdx235-signed.zip"
      }],
      "type": "nightly",
      "version": "23.2"
    }]'
  }

  if get_latest_version >/dev/null 2>&1; then
    fail "LineageOS metadata with a non-HTTPS OTA URL unexpectedly succeeded"
  fi
)

test_development_source_does_not_follow_major_upgrade() (
  reset_acquisition_fixture
  ROM_FAMILY=lineageos
  DEVICE_NAME=pdx235
  PIXENEOS_DEVELOPMENT_PROFILE=care-map-pdx235
  git() { mock_magisk_tags "$@"; }
  curl() {
    printf '%s\n' '[
      {"type":"nightly","datetime":1791814447,"files":[{
        "filename":"lineage-24.0-20261012-nightly-pdx235-signed.zip",
        "os_sdk_level":37,
        "type":"nightly","sha256":"29cb72bbdf808807d27f834a889df7a96ad85cdeed42b45dfb6748cdf05c3820",
        "url":"https://mirrorbits.lineageos.org/full/pdx235/20261012/lineage-24.0-20261012-nightly-pdx235-signed.zip"}]},
      {"type":"nightly","datetime":1791520682,"files":[{
        "filename":"lineage-23.2-20261009-nightly-pdx235-signed.zip",
        "os_sdk_level":36,
        "type":"nightly","sha256":"b2b4269738df1d3092de49bde6c7d0ffcb62ae19b342213a819187c30b7ab1f8",
        "url":"https://mirrorbits.lineageos.org/full/pdx235/20261009/lineage-23.2-20261009-nightly-pdx235-signed.zip"}]}]'
  }
  get_latest_version >/dev/null
  assert_equals 20261009 "${VERSION[GRAPHENEOS]}" 'reviewed development source'
  assert_equals lineage-23.2-20261009-nightly-pdx235-signed "${GRAPHENEOS[OTA_TARGET]}" 'development target'
  assert_equals 36 "${ROM_OTA_API_LEVEL}" 'frozen development source SDK'
  unset PIXENEOS_DEVELOPMENT_PROFILE
  get_latest_version >/dev/null
  assert_equals 20261012 "${VERSION[GRAPHENEOS]}" 'ordinary provider still selects latest'
  assert_equals 37 "${ROM_OTA_API_LEVEL}" 'ordinary provider updates SDK with selected source'
)

test_missing_development_source_fails_closed() (
  reset_acquisition_fixture
  ROM_FAMILY=lineageos
  DEVICE_NAME=pdx235
  PIXENEOS_DEVELOPMENT_PROFILE=care-map-pdx235
  git() { mock_magisk_tags "$@"; }
  curl() { printf '%s\n' '[]'; }
  if get_latest_version >/dev/null 2>&1; then
    fail 'missing development fixture unexpectedly fell back to latest'
  fi
)

test_changed_development_source_digest_fails_closed() (
  reset_acquisition_fixture
  ROM_FAMILY=lineageos
  DEVICE_NAME=pdx235
  PIXENEOS_DEVELOPMENT_PROFILE=care-map-pdx235
  git() { mock_magisk_tags "$@"; }
  curl() {
    printf '%s\n' '[{"type":"nightly","files":[{
      "filename":"lineage-23.2-20261009-nightly-pdx235-signed.zip",
      "os_sdk_level":36,
      "type":"nightly","sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
      "url":"https://mirrorbits.lineageos.org/full/pdx235/20261009/lineage-23.2-20261009-nightly-pdx235-signed.zip"}]}]'
  }
  if get_latest_version >/dev/null 2>&1; then
    fail 'changed development fixture digest unexpectedly succeeded'
  fi
)

test_lineage24_development_selects_latest_24_0_not_unreviewed_series() (
  reset_acquisition_fixture
  ROM_FAMILY=lineageos
  DEVICE_NAME=pdx235
  PIXENEOS_DEVELOPMENT_PROFILE=care-map-pdx235-lineage24
  git() { mock_magisk_tags "$@"; }
  curl() {
    printf '%s\n' '[
      {"type":"nightly","datetime":1792137600,"files":[{
        "filename":"lineage-24.1-20261016-nightly-pdx235-signed.zip",
        "os_sdk_level":37,
        "type":"nightly","sha256":"dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd",
        "url":"https://mirrorbits.lineageos.org/full/pdx235/20261016/lineage-24.1-20261016-nightly-pdx235-signed.zip"}]},
      {"type":"nightly","datetime":1792051200,"files":[{
        "filename":"lineage-24.0-20261015-nightly-pdx235-signed.zip",
        "os_sdk_level":37,
        "type":"nightly","sha256":"cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc",
        "url":"https://mirrorbits.lineageos.org/full/pdx235/20261015/lineage-24.0-20261015-nightly-pdx235-signed.zip"}]},
      {"type":"nightly","datetime":1791814447,"files":[{
        "filename":"lineage-24.0-20261012-nightly-pdx235-signed.zip",
        "os_sdk_level":37,
        "type":"nightly","sha256":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
        "url":"https://mirrorbits.lineageos.org/full/pdx235/20261012/lineage-24.0-20261012-nightly-pdx235-signed.zip"}]},
      {"type":"nightly","datetime":1791520682,"files":[{
        "filename":"lineage-23.2-20261009-nightly-pdx235-signed.zip",
        "os_sdk_level":36,
        "type":"nightly","sha256":"b2b4269738df1d3092de49bde6c7d0ffcb62ae19b342213a819187c30b7ab1f8",
        "url":"https://mirrorbits.lineageos.org/full/pdx235/20261009/lineage-23.2-20261009-nightly-pdx235-signed.zip"}]}]'
  }
  get_latest_version >/dev/null
  assert_equals 20261015 "${VERSION[GRAPHENEOS]}" 'LineageOS 24.0 source date'
  assert_equals lineage-24.0-20261015-nightly-pdx235-signed "${GRAPHENEOS[OTA_TARGET]}" 'LineageOS 24.0 target'
  assert_equals cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc "${ROM_OTA_SHA256}" 'LineageOS 24.0 source digest'
  assert_equals 37 "${ROM_OTA_API_LEVEL}" 'LineageOS 24.0 development source SDK'
)

test_lineage24_development_refuses_wrong_series_and_channel() (
  reset_acquisition_fixture
  ROM_FAMILY=lineageos
  DEVICE_NAME=pdx235
  PIXENEOS_DEVELOPMENT_PROFILE=care-map-pdx235-lineage24
  git() { mock_magisk_tags "$@"; }
  curl() {
    printf '%s\n' '[{"type":"nightly","files":[{
      "filename":"lineage-24.1-20261016-nightly-pdx235-signed.zip",
      "os_sdk_level":37,
      "type":"nightly","sha256":"dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd",
      "url":"https://mirrorbits.lineageos.org/full/pdx235/20261016/lineage-24.1-20261016-nightly-pdx235-signed.zip"}]}]'
  }
  if get_latest_version >/dev/null 2>&1; then
    fail 'LineageOS 24.1 was accepted by 24.0 development profile'
  fi
  GRAPHENEOS_UPDATE_CHANNEL=weekly
  if get_latest_version >/dev/null 2>&1; then
    fail 'LineageOS 24.0 development profile accepted non-nightly channel'
  fi
)

test_published_source_uses_current_official_24_0_nightly() (
  reset_acquisition_fixture
  ROM_FAMILY=lineageos
  DEVICE_NAME=pdx235
  OUTPUT_SCOPE=published
  git() { mock_magisk_tags "$@"; }
  curl() {
    printf '%s\n' '[
      {"type":"nightly","datetime":1792425600,"files":[{
        "filename":"lineage-24.0-20261019-nightly-pdx235-signed.zip",
        "os_sdk_level":37,
        "sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
        "type":"nightly","url":"https://mirrorbits.lineageos.org/full/pdx235/20261019/lineage-24.0-20261019-nightly-pdx235-signed.zip"}]},
      {"type":"nightly","datetime":1791814447,"files":[{
        "filename":"lineage-24.0-20261012-nightly-pdx235-signed.zip",
        "os_sdk_level":37,
        "sha256":"29cb72bbdf808807d27f834a889df7a96ad85cdeed42b45dfb6748cdf05c3820",
        "type":"nightly","url":"https://mirrorbits.lineageos.org/full/pdx235/20261012/lineage-24.0-20261012-nightly-pdx235-signed.zip"}]},
      {"type":"nightly","datetime":1792512000,"files":[{
        "filename":"lineage-24.1-20261020-nightly-pdx235-signed.zip",
        "os_sdk_level":37,
        "sha256":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
        "type":"nightly","url":"https://mirrorbits.lineageos.org/full/pdx235/20261020/lineage-24.1-20261020-nightly-pdx235-signed.zip"}]}]'
  }
  get_latest_version >/dev/null
  assert_equals 20261019 "${VERSION[GRAPHENEOS]}" 'newest approved 24.0 nightly'
  assert_equals lineage-24.0-20261019-nightly-pdx235-signed "${GRAPHENEOS[OTA_TARGET]}" '24.0 source target'
  assert_equals aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa "${ROM_OTA_SHA256}" 'official source digest'
  assert_equals 37 "${ROM_OTA_API_LEVEL}" 'published source SDK'
  enforce_pdx235_supported_source || fail 'newest 24.0 nightly unexpectedly rejected'
)


test_published_scope_rejects_non_nightly() (
  reset_acquisition_fixture
  ROM_FAMILY=lineageos
  DEVICE_NAME=pdx235
  GRAPHENEOS_UPDATE_CHANNEL=weekly
  resolve_rom_profile
  if enforce_pdx235_publication_scope lineageos pdx235 published; then
    fail 'published scope unexpectedly accepted a non-nightly channel'
  fi
)

test_ota_transfer() (
  local scenario="$1" expected_calls="$2" expected_message="${3:-}"
  local scratch ota result=0
  scratch="$(mktemp -d)"
  trap 'rm -rf -- "${scratch}"' EXIT
  WORKDIR="${scratch}"
  ROM_PROFILE[PROVIDER]=lineageos
  GRAPHENEOS[OTA_TARGET]=lineage-24.0-20261127-nightly-pdx235-signed
  GRAPHENEOS[OTA_URL]="https://mirrorbits.lineageos.org/full/pdx235/20261127/${GRAPHENEOS[OTA_TARGET]}.zip"
  ota="${WORKDIR}/${GRAPHENEOS[OTA_TARGET]}.zip"
  printf 'complete OTA fixture' >"${scratch}/fixture"
  ROM_OTA_SHA256="$(sha256sum <"${scratch}/fixture")"
  ROM_OTA_SHA256="${ROM_OTA_SHA256%% *}"
  : >"${scratch}/attempts"

  sleep() { printf '%s\n' "$1" >>"${scratch}/delays"; }
  curl() {
    local arg output call
    assert_equals "${GRAPHENEOS[OTA_URL]}" "${!#}" 'transfer URL'
    while (( $# )); do
      arg="$1"
      shift
      if [[ "${arg}" == --output ]]; then
        output="$1"
        break
      fi
    done
    [[ "${output}" == "${ota}".part.* && -f "${output}" && ! -s "${output}" ]] ||
      fail 'transfer must start with an empty staged file'
    printf '%s\n' "${output}" >>"${scratch}/attempts"
    call="$(wc -l <"${scratch}/attempts")"
    case "${scenario}:${call}" in
      recover:1|exhausted:*) printf 'partial' >"${output}"; printf '200 7'; return 18 ;;
      recover:2) printf '503 0'; return 22 ;;
      missing:*) printf '404 0'; return 22 ;;
      tls:*) printf '000 0'; return 60 ;;
      local-io:*) printf '200 0'; return 23 ;;
      digest:*) printf 'wrong bytes' >"${output}"; printf '200 11'; return 0 ;;
    esac
    cp -- "${scratch}/fixture" "${output}"
    printf '200 20'
  }

  case "${scenario}" in
    finalize) mkdir -- "${ota}" ;;
    cached) cp -- "${scratch}/fixture" "${ota}" ;;
    bad-cache) printf 'existing corrupt cache' >"${ota}" ;;
  esac
  download_ota >"${scratch}/out" 2>&1 || result=$?
  assert_equals "${expected_calls}" "$(wc -l <"${scratch}/attempts")" "${scenario} attempt count"
  [[ -z "$(find "${scratch}" -name '*.part.*' -print)" ]] || fail "${scenario} left a partial file"
  if [[ -z "${expected_message}" ]]; then
    assert_equals 0 "${result}" "${scenario} exit status"
    cmp -- "${scratch}/fixture" "${ota}"
  else
    assert_equals 1 "${result}" "${scenario} exit status"
    grep -Fq -- "${expected_message}" "${scratch}/out" || fail "${scenario} diagnostic missing"
    [[ "${scenario}" == finalize || "${scenario}" == bad-cache || ! -e "${ota}" ]] ||
      fail "${scenario} populated the cache"
  fi
  if ((expected_calls == 3)); then
    assert_equals $'5\n10' "$(cat "${scratch}/delays")" "${scenario} retry delays"
  fi
)


test_pinned_magisk_version_skips_tag_discovery
test_grapheneos_text_metadata
test_lineageos_v2_metadata
test_lineageos_source_sdk_requires_positive_json_integer
test_lineageos_digest_verification
test_invalid_grapheneos_metadata_fails_closed
test_unsafe_grapheneos_device_fails_closed
test_unsafe_lineageos_metadata_fails_closed

test_development_source_does_not_follow_major_upgrade
test_lineage24_development_selects_latest_24_0_not_unreviewed_series
test_lineage24_development_refuses_wrong_series_and_channel
test_published_source_uses_current_official_24_0_nightly
test_published_scope_rejects_non_nightly
test_missing_development_source_fails_closed
test_changed_development_source_digest_fails_closed
test_ota_transfer recover 3
test_ota_transfer exhausted 3 'attempt 3/3 failed (curl 18, HTTP 200, 7 bytes received)'
test_ota_transfer missing 1 'curl 22, HTTP 404'
test_ota_transfer tls 1 'curl 60, HTTP 000'
test_ota_transfer local-io 1 'curl 23, HTTP 200'
test_ota_transfer digest 1 'SHA-256 does not match metadata'
test_ota_transfer finalize 1 'unable to finalize OTA download'
test_ota_transfer cached 0
test_ota_transfer bad-cache 0 'SHA-256 does not match metadata'

echo "Provider acquisition tests passed"
