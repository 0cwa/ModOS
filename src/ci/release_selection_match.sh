#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2024-2026 PixeneOS contributors

# GitHub release API validation and schema-v2 selection metadata matching for
# variant-aware existing-build preflight checks.

fetch_and_validate_release_assets() {
  local repository="${1}"
  local version="${2}"
  local response_file="${3}"
  local repo_url="https://api.github.com/repos/${repository}/releases/tags/${version}?per_page=100"

  if ! curl --silent --show-error --location --fail --retry 2 --retry-delay 1 \
    --output "${response_file}" "${repo_url}"; then
    die "GitHub release API request failed"
  fi

  if ! jq -e 'type == "object" and has("assets") and (.assets | type == "array")' \
    "${response_file}" >/dev/null; then
    die "GitHub release API returned malformed or incomplete JSON"
  fi

  if jq -e 'has("message") or has("documentation_url") or has("errors")' \
    "${response_file}" >/dev/null; then
    die "GitHub release API returned an error response"
  fi

  if ! jq -e 'all(.assets[]; type == "object" and (.name | type == "string") and
    (.name | (length > 0 and (contains("\n") | not) and (contains("\r") | not))))' \
    "${response_file}" >/dev/null; then
    die "GitHub release API returned an invalid asset entry"
  fi

  if ! jq -e '([.assets[].name] | unique | length) == (.assets | length)' \
    "${response_file}" >/dev/null; then
    die "GitHub release API returned duplicate asset names"
  fi
}

find_matching_release_triplet() {
  local response_file="${1}"
  local repository="${2}"
  local device="${3}"
  local version="${4}"
  local rom_family="${5}"
  local output_scope="${6}"
  local expected_variant="${7}"
  local artifact_prefix="${8}"
  local source_sha="${9}"
  local source_target="${10}"
  local build_commit="${11}"
  local artifact_suffix_pattern='^[0-9a-f]{7,}(-dirty)?\.zip$'
  local -a candidate_metadata=()
  local metadata_asset canonical_metadata_url metadata_url metadata_file artifact_name
  local matching_count=0

  matching_artifact=''
  matching_metadata=''

  mapfile -t candidate_metadata < <(
    jq -r --arg token "${expected_variant}" '
      .assets[].name
      | select(endswith(".selection.json"))
      | select(contains("-" + $token + "-"))
    ' "${response_file}"
  )

  if (( ${#candidate_metadata[@]} == 0 )); then
    continue_with_build "No selection metadata asset contains the expected identity."
  fi

  for metadata_asset in "${candidate_metadata[@]}"; do
    canonical_metadata_url="https://github.com/${repository}/releases/download/${version}/${metadata_asset}"
    metadata_url="$(jq -r --arg name "${metadata_asset}" '
      .assets[] | select(.name == $name) | .browser_download_url // empty
    ' "${response_file}")"
    [[ "${metadata_url}" == "${canonical_metadata_url}" ]] ||
      die "Selection metadata asset has no canonical download URL: ${metadata_asset}"

    metadata_file="$(mktemp)"
    if ! curl --silent --show-error --location --fail --retry 2 --retry-delay 1 \
      --output "${metadata_file}" "${metadata_url}"; then
      rm -f -- "${metadata_file}"
      die "Selection metadata download failed: ${metadata_asset}"
    fi

    if ! jq -e '
      type == "object" and
      .schema_version == 2 and
      (.device | type == "string") and
      (.rom_family | type == "string") and
      (.grapheneos_version | type == "string") and
      (.output_scope | type == "string") and
      (.module_selection_fingerprint | type == "string") and
      (.artifact_name | type == "string") and
      (try (.artifact_name | endswith(".zip")) catch false)
    ' "${metadata_file}" >/dev/null; then
      if ! jq -e 'type == "object"' "${metadata_file}" >/dev/null 2>&1; then
        rm -f -- "${metadata_file}"
        die "Selection metadata is not valid JSON: ${metadata_asset}"
      fi
      rm -f -- "${metadata_file}"
      continue_with_build "Selection metadata is missing the required identity fields."
    fi

    artifact_name="$(jq -r \
      --arg metadata_asset "${metadata_asset}" \
      --arg device "${device}" \
      --arg version "${version}" \
      --arg family "${rom_family}" \
      --arg scope "${output_scope}" \
      --arg expected "${expected_variant}" \
      --arg prefix "${artifact_prefix}" \
      --arg suffix_pattern "${artifact_suffix_pattern}" \
      --arg source_sha "${source_sha}" \
      --arg source_target "${source_target}" \
      --arg build_commit "${build_commit}" '
        if .device == $device and
          .rom_family == $family and
          .grapheneos_version == $version and
          .output_scope == $scope and
          .module_selection_fingerprint == $expected and
          (if $family == "lineageos" and $device == "pdx235"
           then .source_ota_sha256 == $source_sha and
                .source_ota_target == $source_target and
                .modos_commit == $build_commit
           else true end) and
          .artifact_name == ($metadata_asset | sub("\\.selection\\.json$"; "")) and
          (.artifact_name | startswith($prefix)) and
          ((.artifact_name | ltrimstr($prefix)) | test($suffix_pattern))
        then .artifact_name else empty end
      ' "${metadata_file}")"
    rm -f -- "${metadata_file}"

    if [[ -n "${artifact_name}" ]]; then
      matching_count=$((matching_count + 1))
      matching_artifact="${artifact_name}"
      matching_metadata="${metadata_asset}"
    fi
  done

  if (( matching_count > 1 )); then
    die "Multiple selection metadata assets match the expected variant"
  fi
  if (( matching_count == 0 )); then
    continue_with_build "Selection metadata does not confirm the requested variant."
  fi

  if ! jq -e --arg name "${matching_artifact}" \
    'any(.assets[]; .name == $name)' "${response_file}" >/dev/null; then
    continue_with_build "${matching_artifact} is missing."
  fi
  if ! jq -e --arg name "${matching_artifact}.csig" \
    'any(.assets[]; .name == $name)' "${response_file}" >/dev/null; then
    continue_with_build "${matching_artifact}.csig is missing."
  fi
  if ! jq -e --arg name "${matching_artifact}.selection.json" \
    'any(.assets[]; .name == $name)' "${response_file}" >/dev/null; then
    continue_with_build "${matching_artifact}.selection.json is missing."
  fi
}
