#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 PixeneOS contributors

# Publish a rootless + Magisk pair after both release asset triplets have been
# uploaded and verified. This is intentionally separate from publish_ota.sh so
# the established single-variant path remains unchanged.

set -o nounset -o pipefail -o errexit

# Belt-and-suspenders check: both output flavors must remain unpublished.
_publish_ci_dir="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
source "${_publish_ci_dir}/publish_common.sh"
source "${_publish_ci_dir}/pdx235_release_quarantine.sh"
source "${_publish_ci_dir}/publish_custota_device_alias.sh"
source "${_publish_ci_dir}/companion_continuity.sh"

ROM_FAMILY="${ROM_FAMILY-}"
ROM_PROFILE_PROVIDER="${ROM_PROFILE_PROVIDER-}"
DEVICE_NAME="${DEVICE_NAME-}"
GRAPHENEOS_VERSION="${GRAPHENEOS_VERSION-}"
RELEASE_TYPE="${RELEASE_TYPE-}"
OUTPUT_SCOPE="${OUTPUT_SCOPE-}"

ROOTLESS_OTA_ARTIFACT_PATH="${ROOTLESS_OTA_ARTIFACT_PATH-}"
ROOTLESS_SELECTION_METADATA_PATH="${ROOTLESS_SELECTION_METADATA_PATH-}"
ROOTLESS_OTA_METADATA_PATH="${ROOTLESS_OTA_METADATA_PATH-}"
ROOTLESS_MODULE_SELECTION_FINGERPRINT="${ROOTLESS_MODULE_SELECTION_FINGERPRINT-}"

MAGISK_OTA_ARTIFACT_PATH="${MAGISK_OTA_ARTIFACT_PATH-}"
MAGISK_SELECTION_METADATA_PATH="${MAGISK_SELECTION_METADATA_PATH-}"
MAGISK_OTA_METADATA_PATH="${MAGISK_OTA_METADATA_PATH-}"
MAGISK_MODULE_SELECTION_FINGERPRINT="${MAGISK_MODULE_SELECTION_FINGERPRINT-}"

for field in ROM_FAMILY ROM_PROFILE_PROVIDER DEVICE_NAME GRAPHENEOS_VERSION RELEASE_TYPE OUTPUT_SCOPE; do
  require_value "${field}" "${!field}"
done
require_slug ROM_FAMILY "${ROM_FAMILY}"
require_slug ROM_PROFILE_PROVIDER "${ROM_PROFILE_PROVIDER}"
require_slug DEVICE_NAME "${DEVICE_NAME}"
require_slug GRAPHENEOS_VERSION "${GRAPHENEOS_VERSION}"

case "${RELEASE_TYPE}" in
  default|force-publish) ;;
  *) die "Dual publication requires default or force-publish release type" ;;
esac
[[ "${OUTPUT_SCOPE}" == published ]] ||
  die "Dual OTA publication requires published output scope"
enforce_pdx235_publication_scope \
  "${ROM_FAMILY}" "${DEVICE_NAME}" "${OUTPUT_SCOPE}" \
  "${GRAPHENEOS_UPDATE_CHANNEL-}" "${GRAPHENEOS_VERSION}" || exit 1

validate_publication_variant rootless \
  "${ROOTLESS_OTA_ARTIFACT_PATH}" \
  "${ROOTLESS_SELECTION_METADATA_PATH}" \
  "${ROOTLESS_OTA_METADATA_PATH}" \
  "${ROOTLESS_MODULE_SELECTION_FINGERPRINT}"
validate_publication_variant magisk \
  "${MAGISK_OTA_ARTIFACT_PATH}" \
  "${MAGISK_SELECTION_METADATA_PATH}" \
  "${MAGISK_OTA_METADATA_PATH}" \
  "${MAGISK_MODULE_SELECTION_FINGERPRINT}"

verify_published_release_assets \
  "${GRAPHENEOS_VERSION}" \
  "${ROOTLESS_OTA_ARTIFACT_PATH}" \
  "${ROOTLESS_OTA_ARTIFACT_PATH}.csig" \
  "${ROOTLESS_SELECTION_METADATA_PATH}" \
  "${MAGISK_OTA_ARTIFACT_PATH}" \
  "${MAGISK_OTA_ARTIFACT_PATH}.csig" \
  "${MAGISK_SELECTION_METADATA_PATH}"

prepare_companion_publication_snapshot \
  --rootless "${ROOTLESS_SELECTION_METADATA_PATH}" "${ROOTLESS_OTA_METADATA_PATH}" "${ROOTLESS_OTA_ARTIFACT_PATH}" \
  --magisk "${MAGISK_SELECTION_METADATA_PATH}" "${MAGISK_OTA_METADATA_PATH}" "${MAGISK_OTA_ARTIFACT_PATH}" \
  --release-tag "${GRAPHENEOS_VERSION}" || exit 1

git config user.email "${GIT_COMMIT_EMAIL-}"
git config user.name "${GIT_COMMIT_NAME-}"
current_commit="$(git rev-parse --short HEAD)"

checkout_verified_gh_pages
mkdir -p \
  rootless \
  magisk \
  "variants/${ROM_FAMILY}/rootless" \
  "variants/${ROM_FAMILY}/magisk"

rootless_target="rootless/${DEVICE_NAME}.json"
magisk_target="magisk/${DEVICE_NAME}.json"
rootless_variant="variants/${ROM_FAMILY}/rootless/${DEVICE_NAME}-${ROOTLESS_MODULE_SELECTION_FINGERPRINT}.json"
magisk_variant="variants/${ROM_FAMILY}/magisk/${DEVICE_NAME}-${MAGISK_MODULE_SELECTION_FINGERPRINT}.json"

cp -- "${ROOTLESS_OTA_METADATA_PATH}" "${rootless_target}"
cp -- "${ROOTLESS_OTA_METADATA_PATH}" "${rootless_variant}"
cp -- "${MAGISK_OTA_METADATA_PATH}" "${magisk_target}"
cp -- "${MAGISK_OTA_METADATA_PATH}" "${magisk_variant}"
git add -- "${rootless_target}" "${rootless_variant}" "${magisk_target}" "${magisk_variant}"

# The Sony device reports XQ-DC72 as its OTA pre-device. Custota therefore
# requests XQ-DC72.json, not pdx235.json, for either build flavor.
# Write aliases from the exact canonical, release-asset-verified metadata.
publish_custota_device_alias "${ROM_FAMILY}" "${DEVICE_NAME}" rootless "${rootless_target}"
publish_custota_device_alias "${ROM_FAMILY}" "${DEVICE_NAME}" magisk "${magisk_target}"

commit_and_push_published_metadata \
  "release(${current_commit}): publish ${ROM_FAMILY} ${GRAPHENEOS_VERSION} root pair"

echo "Published paired OTA metadata for ${ROM_FAMILY}/${DEVICE_NAME}."
