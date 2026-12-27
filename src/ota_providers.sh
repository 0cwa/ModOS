#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 PixeneOS contributors

function fetch_grapheneos_ota_metadata() {
  local release_metadata latest_version
  ROM_OTA_API_LEVEL=""

  release_metadata="$(curl -sLf \
    "${ROM_PROFILE[OTA_BASE_URL]}/${DEVICE_NAME}-${GRAPHENEOS[UPDATE_CHANNEL]}")" || {
    echo "Error: failed to fetch GrapheneOS release metadata." >&2
    return 1
  }
  latest_version="${release_metadata%%[[:space:]]*}"
  if [[ ! "${latest_version}" =~ ^[0-9]{8,14}$ ]]; then
    echo "Error: GrapheneOS returned an invalid release version." >&2
    return 1
  fi

  VERSION[GRAPHENEOS]="${latest_version}"
  ROM_OTA_SHA256=""
  GRAPHENEOS[OTA_TARGET]="${DEVICE_NAME}-${GRAPHENEOS[UPDATE_TYPE]}-${latest_version}"
  GRAPHENEOS[OTA_URL]="${ROM_PROFILE[OTA_BASE_URL]}/${GRAPHENEOS[OTA_TARGET]}.zip"
}

function fetch_lineageos_ota_metadata() {
  local release_metadata parsed filename ota_url ota_sha256 ota_api_level latest_version
  local source_filename="" source_series=""
  local endpoint="${ROM_PROFILE[OTA_BASE_URL]}/devices/${DEVICE_NAME}/builds"
  ROM_OTA_API_LEVEL=""

  # Reproduce the physical candidate failure without upgrading Android as well.
  # This reviewed development profile remains restricted to unpublished pdx235.
  case "${PIXENEOS_DEVELOPMENT_PROFILE:-}" in
    care-map-pdx235)
      [[ "${DEVICE_NAME}" == pdx235 ]] || {
        echo 'Error: the frozen care-map source is restricted to pdx235.' >&2
        return 1
      }
      source_filename='lineage-23.2-20261009-nightly-pdx235-signed.zip'
      ;;
    care-map-pdx235-lineage24)
      [[ "${DEVICE_NAME}" == pdx235 &&
        "${GRAPHENEOS[UPDATE_CHANNEL]}" == nightly ]] || {
        echo 'Error: LineageOS 24 care-map source requires pdx235/nightly.' >&2
        return 1
      }
      # Select the newest 24.0 nightly, never the older 23.2 fixture or a
      # future 24.1/25 series without its own compatibility qualification.
      source_series='24.0'
      ;;
  esac

  if [[ "${ROM_FAMILY:-}" == lineageos && "${DEVICE_NAME}" == pdx235 &&
    "${OUTPUT_SCOPE:-}" == published ]]; then
    [[ "${ROM_FAMILY:-}" == lineageos && "${DEVICE_NAME}" == pdx235 &&
      "${GRAPHENEOS[UPDATE_CHANNEL]}" == nightly &&
      -z "${source_filename}" ]] || {
      echo 'Error: pdx235 source selected outside supported publication scope.' >&2
      return 1
    }
    # Published pdx235 builds always use the supported 24.0 nightly series,
    # selected from the official builds API. Its API digest and LineageOS
    # whole-file signature remain mandatory.
    source_series='24.0'
  fi

  release_metadata="$(curl -sLf "${endpoint}")" || {
    echo "Error: failed to fetch LineageOS release metadata." >&2
    return 1
  }
  parsed="$(printf '%s' "${release_metadata}" | python3 -c '
import json
import re
import sys
from urllib.parse import urlsplit

try:
    builds = json.load(sys.stdin)
    channel = sys.argv[1]
    device = sys.argv[2]
    source_filename = sys.argv[3]
    source_series = sys.argv[4]
    def in_approved_series(file):
        return not source_series or re.fullmatch(
            rf"lineage-{re.escape(source_series)}-[0-9]{{8}}-nightly-{re.escape(device)}-signed[.]zip",
            file["filename"],
        ) is not None
    build = max(
        (item for item in builds if item["type"] == channel and
         (not source_filename or any(file["filename"] == source_filename
                                     for file in item["files"])) and
         (not source_series or any(in_approved_series(file)
                                   for file in item["files"]))),
        key=lambda item: item.get("datetime", item.get("date", "")),
    )
    item = next(
        item for item in build["files"]
        if item["filename"].endswith(".zip") and item["type"] == channel
        and (not source_filename or item["filename"] == source_filename)
        and in_approved_series(item)
    )
    filename = item["filename"]
    url = item["url"]
    sha256 = item["sha256"]
    api_level = item["os_sdk_level"]
except (KeyError, IndexError, StopIteration, TypeError, ValueError, json.JSONDecodeError):
    raise SystemExit(1)
if not isinstance(filename, str) or not re.fullmatch(r"[A-Za-z0-9._+-]+[.]zip", filename):
    raise SystemExit(1)
if not isinstance(sha256, str) or not re.fullmatch(r"[0-9a-f]{64}", sha256):
    raise SystemExit(1)
# SDK identity belongs to the selected OTA file, not the build, another file,
# or a version-name guess. bool is an int subclass, so require the exact type.
if type(api_level) is not int or api_level <= 0:
    raise SystemExit(1)
if source_filename and sha256 != "b2b4269738df1d3092de49bde6c7d0ffcb62ae19b342213a819187c30b7ab1f8":
    raise SystemExit(1)
if not re.fullmatch(r"[a-z0-9_]+", device) or f"-{device}-" not in filename:
    raise SystemExit(1)
parts = urlsplit(url)
if (
    parts.scheme != "https"
    or parts.hostname not in {"download.lineageos.org", "mirrorbits.lineageos.org"}
    or parts.username
    or parts.password
):
    raise SystemExit(1)
print(filename)
print(url)
print(sha256)
print(api_level)
' "${GRAPHENEOS[UPDATE_CHANNEL]}" "${DEVICE_NAME}" "${source_filename}" "${source_series}")" || {
    echo "Error: LineageOS returned invalid release metadata." >&2
    return 1
  }
  filename="${parsed%%$'\n'*}"
  parsed="${parsed#*$'\n'}"
  ota_url="${parsed%%$'\n'*}"
  parsed="${parsed#*$'\n'}"
  ota_sha256="${parsed%%$'\n'*}"
  ota_api_level="${parsed#*$'\n'}"
  latest_version="$(printf '%s\n' "${filename}" | sed -nE 's/.*(^|[^0-9])([0-9]{8})([^0-9]|$).*/\2/p')"
  if [[ ! "${latest_version}" =~ ^[0-9]{8}$ ]]; then
    echo "Error: LineageOS filename lacks an unambiguous build date." >&2
    return 1
  fi

  VERSION[GRAPHENEOS]="${latest_version}"
  ROM_OTA_SHA256="${ota_sha256}"
  ROM_OTA_API_LEVEL="${ota_api_level}"
  GRAPHENEOS[OTA_TARGET]="${filename%.zip}"
  GRAPHENEOS[OTA_URL]="${ota_url}"
}

function fetch_rom_ota_metadata() {
  # A failed selection or a provider without SDK metadata must not retain the
  # previous source's SDK. Successful LineageOS selection sets it with its digest.
  ROM_OTA_API_LEVEL=""
  validate_device_name || return 1

  case "${ROM_PROFILE[PROVIDER]}" in
  grapheneos) fetch_grapheneos_ota_metadata ;;
  lineageos) fetch_lineageos_ota_metadata ;;
  *)
    echo "Error: unsupported OTA metadata provider." >&2
    return 1
    ;;
  esac
}

function verify_rom_ota_digest() {
  local ota_path="${1}"
  local actual_digest

  if [[ "${ROM_PROFILE[PROVIDER]}" != 'lineageos' ]]; then
    return 0
  fi
  if [[ ! "${ROM_OTA_SHA256}" =~ ^[0-9a-f]{64}$ ]]; then
    echo "Error: LineageOS OTA metadata lacks a valid SHA-256." >&2
    return 1
  fi
  actual_digest="$(sha256sum -- "${ota_path}" | awk '{print $1}')" || return 1
  if [[ "${actual_digest}" != "${ROM_OTA_SHA256}" ]]; then
    echo "Error: downloaded LineageOS OTA SHA-256 does not match metadata." >&2
    return 1
  fi
}

# Verify the provider digest before atomically promoting the staged archive.
function fetch_ota_archive() (
  local url="$1" ota="$2" temp_ota
  local attempt curl_status transfer http_code bytes_received
  local max_attempts=3

  temp_ota="$(mktemp "${ota}.part.XXXXXX")" || {
    echo "Error: unable to stage OTA download for ${ota}." >&2
    return 1
  }
  trap 'rm -f -- "${temp_ota}"' EXIT

  for ((attempt=1; attempt<=max_attempts; attempt++)); do
    if transfer="$(curl --silent --show-error --fail --location \
      --connect-timeout 30 --max-time 3600 --speed-limit 1024 --speed-time 60 \
      --output "${temp_ota}" --write-out '%{http_code} %{size_download}' -- "${url}")"; then
      verify_rom_ota_digest "${temp_ota}" || return 1
      if ! mv -T -- "${temp_ota}" "${ota}"; then
        echo "Error: unable to finalize OTA download at ${ota}." >&2
        return 1
      fi
      return 0
    else
      curl_status=$?
    fi

    read -r http_code bytes_received <<<"${transfer}"
    printf 'OTA download attempt %d/%d failed (curl %d, HTTP %s, %s bytes received).\n' \
      "${attempt}" "${max_attempts}" "${curl_status}" "${http_code:-unknown}" \
      "${bytes_received:-unknown}" >&2
    # Retry connection, timeout, partial transfer and stream failures, plus
    # transient HTTP responses. Certificate, local I/O and digest failures stop.
    case "${curl_status}:${http_code}" in
      5:*|6:*|7:*|18:*|28:*|52:*|55:*|56:*|92:*|22:408|22:429|22:500|22:502|22:503|22:504) ;;
      *) return 1 ;;
    esac
    (( attempt < max_attempts )) || return 1
    # Start the next transfer with an empty file even if curl never opens it.
    : >"${temp_ota}" || return 1
    echo 'Retrying the same OTA URL from the start.' >&2
    sleep "$((attempt * 5))" || return 1
  done
)
