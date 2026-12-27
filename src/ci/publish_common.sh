#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 PixeneOS contributors

# Shared publication validation, release-asset verification, and gh-pages commit
# helpers used by both single-variant (publish_ota.sh) and paired
# (publish_ota_pair.sh) OTA publishers.

_publish_common_dir="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)" || return 1

die() {
  echo "::error::$*" >&2
  return 1
}

require_value() {
  local name="${1}"
  local value="${2-}"

  [[ -n "${value}" && "${value}" != *$'\n'* && "${value}" != *$'\r'* ]] ||
    die "${name} is required and must not contain line breaks"
}

require_slug() {
  local name="${1}"
  local value="${2}"

  [[ "${value}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] ||
    die "${name} contains unsupported characters"
}

require_regular_file() {
  local name="${1}"
  local path="${2}"

  [[ -f "${path}" ]] || die "Missing ${name}: ${path}"
  [[ -s "${path}" ]] || die "Empty ${name}: ${path}"
}

validate_publication_variant() {
  local flavor="${1}"
  local artifact="${2}"
  local selection="${3}"
  local metadata="${4}"
  local fingerprint="${5}"
  local require_canonical_metadata="${6:-false}"
  local artifact_name selection_name metadata_name

  [[ "${flavor}" == rootless || "${flavor}" == magisk ]] ||
    die "Unsupported ROM flavor: ${flavor}"
  require_value "${flavor} OTA artifact" "${artifact}"
  require_value "${flavor} selection metadata" "${selection}"
  require_value "${flavor} OTA metadata" "${metadata}"
  require_value "${flavor} fingerprint" "${fingerprint}"
  [[ "${fingerprint}" =~ ^[0-9a-f]{64}$ ]] ||
    die "${flavor} fingerprint must be SHA-256"

  artifact_name="$(basename -- "${artifact}")"
  selection_name="$(basename -- "${selection}")"
  metadata_name="$(basename -- "${metadata}")"
  [[ "${artifact_name}" == "${artifact}" ]] ||
    die "${flavor} artifact must be in the current workspace"
  [[ "${selection_name}" == "${selection}" ]] ||
    die "${flavor} selection metadata must be in the current workspace"
  [[ "${metadata_name}" == "${metadata}" ]] ||
    die "${flavor} OTA metadata must be in the current workspace"
  if [[ "${require_canonical_metadata}" == true ]]; then
    [[ "${metadata_name}" == "${DEVICE_NAME}.json" ]] ||
      die "OTA_METADATA_PATH must be the canonical device metadata path"
  fi
  [[ "${selection_name}" == "${artifact_name}.selection.json" ]] ||
    die "${flavor} selection metadata does not belong to its OTA"

  require_regular_file "${flavor} OTA artifact" "${artifact}"
  require_regular_file "${flavor} OTA signature" "${artifact}.csig"
  require_regular_file "${flavor} selection metadata" "${selection}"
  require_regular_file "${flavor} generated device metadata" "${metadata}"

  # The selection document is the canonical local proof that the release asset
  # belongs to this resolved variant. Do not reconstruct these fields here.
  jq -e \
    --arg artifact "${artifact_name}" \
    --arg device "${DEVICE_NAME}" \
    --arg family "${ROM_FAMILY}" \
    --arg version "${GRAPHENEOS_VERSION}" \
    --arg fingerprint "${fingerprint}" \
    --arg scope "${OUTPUT_SCOPE}" '
      type == "object" and
      .schema_version == 2 and
      .artifact_name == $artifact and
      .device == $device and
      .rom_family == $family and
      .grapheneos_version == $version and
      .module_selection_fingerprint == $fingerprint and
      .output_scope == $scope
    ' "${selection}" >/dev/null ||
    die "${flavor} selection metadata does not match the resolved variant"
}

verify_published_release_assets() {
  local release_tag="${1}"
  shift
  local asset_names expected_asset

  # The release action must have completed before this step. Verify all assets
  # by exact name before checking out gh-pages or changing either OTA pointer.
  asset_names="$(gh release view "${release_tag}" --json assets --jq '.assets[].name')" ||
    die "Could not verify release assets for ${release_tag}"
  for expected_asset in "$@"; do
    grep -Fxq -- "${expected_asset}" <<<"${asset_names}" ||
      die "Release is missing expected asset: ${expected_asset}"
  done
  if [[ "${ADDITIONALS_EXFATPROGS_FSCK:-false}" == true ]]; then
    require_value EXFAT_SOURCE_BUNDLE_NAME "${EXFAT_SOURCE_BUNDLE_NAME-}"
    require_value EXFAT_SOURCE_BUNDLE_SHA256 "${EXFAT_SOURCE_BUNDLE_SHA256-}"
    bash "${_publish_common_dir}/verify_release_asset.sh" \
      "${release_tag}" "${EXFAT_SOURCE_BUNDLE_NAME}" "${EXFAT_SOURCE_BUNDLE_SHA256}"
  fi
}

checkout_verified_gh_pages() {
  git checkout gh-pages
  if [[ -n "${COMPANION_FEED_SNAPSHOT:-}" ]]; then
    [[ "$(git rev-parse HEAD)" == "${COMPANION_FEED_SNAPSHOT}" ]] ||
      die 'Canonical feed commit changed before publication'
  fi
}

commit_and_push_published_metadata() {
  local commit_message="${1}"
  local marker_file

  if [[ "${RELEASE_TYPE}" == force-publish ]]; then
    marker_file="force-publish/${DEVICE_NAME}.marker"
    mkdir -p -- "$(dirname -- "${marker_file}")"
    printf 'force-publish run %s (attempt %s)\n' \
      "${GITHUB_RUN_ID-unknown}" "${GITHUB_RUN_ATTEMPT-unknown}" >"${marker_file}"
    git add -- "${marker_file}"
  fi

  if ! git diff-index --quiet HEAD; then
    git commit -m "${commit_message}"
    git push origin gh-pages
  fi
}
