#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2024-2026 PixeneOS contributors

# Contains the functions to fetch the required files. In short, this takes care of downloading the OTA, Magisk, and other dependencies.

source src/declarations.sh
source src/rom_profiles.sh
source src/ota_providers.sh
source src/magisk.sh

# Resolve the ROM version plus the configured Magisk compatibility version
function get_latest_version() {
  local selected_magisk_version="${VERSION[MAGISK]:-}"

  if [[ -z "${selected_magisk_version}" ]]; then
    # An empty override must not float to an unreviewed/pre-release Git tag.
    # Rootless metadata resolution also needs no connection to Magisk upstream.
    selected_magisk_version="$(config_schema_default magisk_version)"
  fi

  resolve_rom_profile || return 1

  if [[ "${GRAPHENEOS[UPDATE_TYPE]}" == "install" ]]; then
    echo -e "The update type is set to \`install\` which is not supported by AVBRoot.\nExiting..."
    exit 1
  fi

  fetch_rom_ota_metadata || return 1
  echo -e "${ROM_FAMILY} OTA target: \`${GRAPHENEOS[OTA_TARGET]}\`\nOTA URL: ${GRAPHENEOS[OTA_URL]}\n"

  if [[ -z "${selected_magisk_version}" ]]; then
    echo -e "Failed to resolve the Magisk version."
    exit 1
  fi
  if [[ ! "${selected_magisk_version}" =~ ^v[0-9]+([.][0-9A-Za-z_-]+)*$ ]]; then
    echo -e "Invalid Magisk version tag: ${selected_magisk_version}"
    exit 1
  fi

  VERSION[MAGISK]="${selected_magisk_version}"
}

# Getter function to download the magisk, modules, signatures and tools
function get() {
  local filename="${1}"
  local url="${2}"
  local signature_url="${3:-}"

  echo "Downloading \`${filename}\`..."

  if [[ "${filename}" == "afsr" || "${filename}" == "avbroot" || "${filename}" == "custota-tool" ]]; then
    echo "Error: executable tools require immutable-lock bootstrap verification." >&2
    return 1
  fi

  if [[ "${filename}" == "magisk" ]]; then
    echo "Error: Magisk requires digest-verified acquisition through run_magisk_artifact." >&2
    return 1
  fi

  # `my-avbroot-setup` is a special case as it is a git repository
  if [[ "${filename}" == "my-avbroot-setup" ]]; then
    git clone "${url}" "${WORKDIR}/tools/${filename}" && git -C "${WORKDIR}/tools/${filename}" checkout "${VERSION[AVBROOT_SETUP]}"
  else
    local suffix="zip"

    # Download the files directly to modules directory
    curl -sLf "${url}" --output "${WORKDIR}/modules/${filename}.${suffix}"

    if [[ "${filename}" != "my-avbroot-setup" ]]; then
      # Download signatures
      if [ -n "${signature_url}" ]; then
        echo "Downloading signature for \`${filename}\`..."
        curl -sLf "${signature_url}" --output "${WORKDIR}/signatures/${filename}.zip.sig"
      fi

    fi
  fi
  echo -e "\`${filename}\` downloaded."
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

# Download the selected OTA or verify the cached copy.
function download_ota() {
  local ota

  # Set the URLs if not set
  if [[ -z "${GRAPHENEOS[OTA_URL]}" || -z "${GRAPHENEOS[OTA_TARGET]}" ]]; then
    get_latest_version || return 1
  fi
  ota="${WORKDIR}/${GRAPHENEOS[OTA_TARGET]}.zip"

  # Download if not downloaded already
  if [ ! -f "${ota}" ]; then
    echo -e "Downloading OTA from: ${GRAPHENEOS[OTA_URL]}...\nPlease be patient while the download happens."
    fetch_ota_archive "${GRAPHENEOS[OTA_URL]}" "${ota}" || return 1
    echo -e "OTA downloaded to: \`${ota}\`\n"
  else
    echo -e "OTA is already downloaded in: \`${ota}\`\n"
    verify_rom_ota_digest "${ota}"
  fi
}
