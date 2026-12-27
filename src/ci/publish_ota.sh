#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 PixeneOS contributors

# Publish already-generated OTA metadata after the release asset triplet has
# been verified. This helper deliberately consumes resolved values from the
# build workflow; it does not load configuration or derive selection identity.
#
# Required publication inputs:
#   ROM_FAMILY               resolved ROM family/profile family
#   ROM_PROFILE_PROVIDER     resolved provider from the ROM profile
#   ROM_FLAVOR               resolved OTA flavor (magisk or rootless)
#   DEVICE_NAME              resolved device code name
#   MODULE_SELECTION_FINGERPRINT
#   GRAPHENEOS_VERSION       release version/tag
#   RELEASE_TYPE             default or force-publish
#   OUTPUT_SCOPE             published, or local-unpublished for a no-op
#   OTA_ARTIFACT_PATH        generated OTA asset path
#   SELECTION_METADATA_PATH  generated selection metadata path
#   OTA_METADATA_PATH        generated provider-neutral device metadata path
#
# GIT_COMMIT_EMAIL and GIT_COMMIT_NAME are used only when a publication is
# requested. GitHub CLI authentication/repository context is supplied by the
# workflow (GH_TOKEN/GITHUB_REPOSITORY).

set -o nounset -o pipefail -o errexit

# Recheck the same supported publication scope when invoked directly.
_publish_ci_dir="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
source "${_publish_ci_dir}/publish_common.sh"
source "${_publish_ci_dir}/pdx235_release_quarantine.sh"
source "${_publish_ci_dir}/publish_custota_device_alias.sh"
source "${_publish_ci_dir}/companion_continuity.sh"

ROM_FAMILY="${ROM_FAMILY-}"
ROM_PROFILE_PROVIDER="${ROM_PROFILE_PROVIDER-}"
ROM_FLAVOR="${ROM_FLAVOR-}"
DEVICE_NAME="${DEVICE_NAME-}"
MODULE_SELECTION_FINGERPRINT="${MODULE_SELECTION_FINGERPRINT-}"
GRAPHENEOS_VERSION="${GRAPHENEOS_VERSION-}"
RELEASE_TYPE="${RELEASE_TYPE-}"
OUTPUT_SCOPE="${OUTPUT_SCOPE-}"
OTA_ARTIFACT_PATH="${OTA_ARTIFACT_PATH-}"
SELECTION_METADATA_PATH="${SELECTION_METADATA_PATH-}"
OTA_METADATA_PATH="${OTA_METADATA_PATH-}"

require_value RELEASE_TYPE "${RELEASE_TYPE}"
require_value OUTPUT_SCOPE "${OUTPUT_SCOPE}"
case "${RELEASE_TYPE}" in
  default|force-publish) ;;
  build-only)
    [[ "${OUTPUT_SCOPE}" == 'local-unpublished' ]] ||
      die "build-only publication requires local-unpublished output"
    echo "Build-only output is local-unpublished; OTA publication skipped."
    exit 0
    ;;
  *) die "Unsupported RELEASE_TYPE: ${RELEASE_TYPE}" ;;
esac

if [[ "${OUTPUT_SCOPE}" == 'local-unpublished' ]]; then
  echo "Local-unpublished output; OTA publication skipped."
  exit 0
fi
[[ "${OUTPUT_SCOPE}" == 'published' ]] ||
  die "OTA publication requires published output scope"
enforce_pdx235_publication_scope \
  "${ROM_FAMILY}" "${DEVICE_NAME}" "${OUTPUT_SCOPE}" \
  "${GRAPHENEOS_UPDATE_CHANNEL-}" "${GRAPHENEOS_VERSION}" || exit 1

for field in \
  ROM_FAMILY \
  ROM_PROFILE_PROVIDER \
  ROM_FLAVOR \
  DEVICE_NAME \
  MODULE_SELECTION_FINGERPRINT \
  GRAPHENEOS_VERSION \
  OTA_ARTIFACT_PATH \
  SELECTION_METADATA_PATH \
  OTA_METADATA_PATH; do
  require_value "${field}" "${!field}"
done

require_slug ROM_FAMILY "${ROM_FAMILY}"
require_slug ROM_PROFILE_PROVIDER "${ROM_PROFILE_PROVIDER}"
require_slug DEVICE_NAME "${DEVICE_NAME}"
require_slug GRAPHENEOS_VERSION "${GRAPHENEOS_VERSION}"

validate_publication_variant \
  "${ROM_FLAVOR}" \
  "${OTA_ARTIFACT_PATH}" \
  "${SELECTION_METADATA_PATH}" \
  "${OTA_METADATA_PATH}" \
  "${MODULE_SELECTION_FINGERPRINT}" \
  true

verify_published_release_assets \
  "${GRAPHENEOS_VERSION}" \
  "${OTA_ARTIFACT_PATH}" \
  "${OTA_ARTIFACT_PATH}.csig" \
  "${SELECTION_METADATA_PATH}"
echo "Verified release assets for ${GRAPHENEOS_VERSION}."

prepare_companion_publication_snapshot "--${ROM_FLAVOR}" \
  "${SELECTION_METADATA_PATH}" "${OTA_METADATA_PATH}" "${OTA_ARTIFACT_PATH}" \
  --release-tag "${GRAPHENEOS_VERSION}" || exit 1

git config user.email "${GIT_COMMIT_EMAIL-}"
git config user.name "${GIT_COMMIT_NAME-}"
current_commit="$(git rev-parse --short HEAD)"

checkout_verified_gh_pages
target_file="${ROM_FLAVOR}/${DEVICE_NAME}.json"
variant_file="variants/${ROM_FAMILY}/${ROM_FLAVOR}/${DEVICE_NAME}-${MODULE_SELECTION_FINGERPRINT}.json"
mkdir -p -- "${ROM_FLAVOR}" "$(dirname -- "${variant_file}")"
cp -- "${OTA_METADATA_PATH}" "${target_file}"
cp -- "${OTA_METADATA_PATH}" "${variant_file}"
git add -- "${target_file}" "${variant_file}"

# Keep Custota's pre-device XQ-DC72 entry aligned with the verified pdx235
# metadata also when only one OTA flavor is published.
publish_custota_device_alias "${ROM_FAMILY}" "${DEVICE_NAME}" "${ROM_FLAVOR}" "${target_file}"

commit_and_push_published_metadata \
  "release(${current_commit}): publish ${ROM_FAMILY} ${GRAPHENEOS_VERSION} ${MODULE_SELECTION_FINGERPRINT}"

echo "Published OTA metadata for ${ROM_FAMILY}/${ROM_FLAVOR}/${DEVICE_NAME}."
