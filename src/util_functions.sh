#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2024-2026 PixeneOS contributors

# This script is a part of the main script and is responsible for the utility functions used in the main script.

source src/declarations.sh
_util_functions_source_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
source "${_util_functions_source_dir}/config_schema.sh"
source "${_util_functions_source_dir}/source_care_map_policy.sh"
source "${_util_functions_source_dir}/source_ota.sh"
source "${_util_functions_source_dir}/modules/arguments.sh" || return 1
source "${_util_functions_source_dir}/modules/prepare.sh" || return 1
unset _util_functions_source_dir
source src/exchange.sh
source src/fetcher.sh
source src/verifier.sh
source src/debug_module_setup.sh
source src/rom_profiles.sh

declare -a LOCKED_EXECUTABLE_TOOLS=(avbroot afsr custota-tool)

function is_locked_executable_tool() {
  local candidate="${1}"
  local locked_tool

  for locked_tool in "${LOCKED_EXECUTABLE_TOOLS[@]}"; do
    [[ "${candidate}" == "${locked_tool}" ]] && return 0
  done
  return 1
}

function resolve_root_mode() {
  local requested="${ROOT_MODE:-}"

  if [[ -z "${requested}" ]]; then
    case "${ADDITIONALS[ROOT]}" in
      true) requested='magisk' ;;
      false) requested='rootless' ;;
      *)
        echo "Error: legacy ROOT selection must be true or false." >&2
        return 1
        ;;
    esac
  fi

  case "${requested}" in
    rootless|magisk|both) ;;
    *)
      echo "Error: ROOT_MODE must be rootless, magisk, or both." >&2
      return 1
      ;;
  esac

  if [[ "${requested}" == 'magisk' || "${requested}" == 'both' ]]; then
    if [[ -z "${MAGISK[PREINIT]}" ]]; then
      echo "Error: Magisk root modes require MAGISK_PREINIT." >&2
      return 1
    fi
  fi

  RESOLVED_ROOT_MODE="${requested}"
  export RESOLVED_ROOT_MODE
}

function root_mode_includes_magisk() {
  resolve_root_mode >/dev/null || return 1
  [[ "${RESOLVED_ROOT_MODE}" == 'magisk' || "${RESOLVED_ROOT_MODE}" == 'both' ]]
}

# Function to check and download the dependencies
# This function checks for the required tools and downloads them if not found depending on the configuration done in the declarations file
function check_and_download_dependencies() {
  apply_rom_module_policy || return 1
  make_directories

  # Check for Python requirements
  if ! command -v python3 &>/dev/null; then
    echo -e "Python 3 is required to run this script.\nExiting..."
    exit 1
  fi

  # Check if retry config is enabled
  if [[ "${ADDITIONALS[RETRY]}" == "true" ]]; then
    RETRY="true"
  else
    RETRY="false"
  fi

  # Check for required tools
  # If they're present, continue with the script
  # Else, download them by checking version from declarations
  tools=$(supported_tools "cdd") # Call the function and capture its output

  # Convert the space-separated string back into an array
  IFS=' ' read -r -a tools_array <<<"${tools}"

  local -a executable_tools=()
  local tool flag
  for tool in "${tools_array[@]}"; do
    flag="$(flag_check "${tool}")"

    if is_locked_executable_tool "${tool}"; then
      if [[ "${flag}" == "true" ]]; then
        executable_tools+=("${tool}")
      fi
      continue
    fi

  done

  # Authenticate the complete executable set before extracting any executable.
  if ((${#executable_tools[@]})); then
    bootstrap_executable_tools "${executable_tools[@]}" || return 1
  fi

  for tool in "${tools_array[@]}"; do
    flag="$(flag_check "${tool}")"

    if is_locked_executable_tool "${tool}"; then
      continue
    fi

    if [[ "${flag}" == 'false' ]]; then
      echo -e "\`${tool}\` is **NOT** enabled in the configuration.\nSkipping...\n"
      continue
    fi

    if [ -f "${WORKDIR}/modules/${tool}.zip" ]; then
      echo -e "\`${tool}.zip\` file already exists in \`${WORKDIR}/modules\`."
      continue
    fi

    if [ -d "${WORKDIR}/tools/${tool}" ]; then
      echo -e "\`${tool}\` file already exists in \`${WORKDIR}/tools\`."
      continue
    fi

    RETRY_COUNT=0 # Reset retry count for each tool
    while true; do
      # Download the tool and verify the download
      download_dependencies "${tool}"
      verify_downloads "${tool}"
      [[ "${ADDITIONALS[RETRY]}" == "true" ]] && [[ "${RETRY}" == "true" ]] || break
    done
  done

  # Verify a reused APK or atomically acquire the selected bytes. Both root
  # modes use the same verified input; a failed download cannot accept a stale
  # or partially written APK left by an earlier version.
  if root_mode_includes_magisk; then
    run_magisk_artifact download --apk "${WORKDIR}/modules/magisk.apk" || return 1
  fi
}

function bootstrap_executable_tools() {
  local -a selected=("$@")
  local report="${WORKDIR}/reports/executable-tools.json"

  python3 "$(git rev-parse --show-toplevel)/src/bootstrap_executable_tools.py" \
    --workdir "${WORKDIR}" \
    install \
    --report "${report}" \
    "${selected[@]}"
}

function resolve_executable_tool() {
  local tool="${1}"

  python3 "$(git rev-parse --show-toplevel)/src/bootstrap_executable_tools.py" \
    --workdir "${WORKDIR}" \
    resolve "${tool}"
}

function run_executable_tool() {
  local tool="${1}"
  shift

  python3 "$(git rev-parse --show-toplevel)/src/bootstrap_executable_tools.py" \
    --workdir "${WORKDIR}" \
    run "${tool}" -- "$@"
}

# Serialize an exact argv prefix: the helper may change cwd and must never
# resolve the locked tools through its own PATH lookup.
function executable_tool_runner_prefix_json() {
  local repository_root
  repository_root="$(git rev-parse --show-toplevel)" || return 1
  python3 -I -c '
import json, os, sys
print(json.dumps([os.path.abspath(sys.executable), "-E", "-s",
                  os.path.join(sys.argv[1], "src", "bootstrap_executable_tools.py"),
                  "--workdir", os.path.abspath(sys.argv[2]), "run"]))
' "${repository_root}" "${WORKDIR}"
}

# Function to check the flag status
# If flag for a tool is disabled, it is not downloaded
function flag_check() {
  local tool="${1}"
  local tool_upper_case=$(echo "${tool}" | tr '[:lower:]' '[:upper:]')

  if [[ "${tool}" == "my-avbroot-setup" ]]; then
    FLAG="${ADDITIONALS[MY_AVBROOT_SETUP]}"
  elif [[ "${tool}" == "custota-tool" ]]; then
    FLAG="${ADDITIONALS[CUSTOTA_TOOL]}"
  else
    FLAG="${ADDITIONALS[$tool_upper_case]}"
  fi

  if [[ "${FLAG}" == 'true' ]]; then
    echo 'true'
  else
    echo 'false'
  fi
}

# Function to create and make the release called by main script
function create_and_make_release() {
  if [[ ! -d $WORKDIR ]]; then
    echo -e "Error: $WORKDIR is non-existent. Downloading the tools..."

    # Check for requirements and download them accordingly
    check_and_download_dependencies
  fi

  # Reject a stale or unexpected helper checkout before downloading a large OTA.
  helper_repository_preflight || return 1

  # Calls the download_ota function to download the OTA if not found
  download_ota || return 1
  # Calls the create_ota function to create the OTA
  create_ota
}

function create_ota() {
  [[ "${CLEANUP}" != 'true' ]] && trap cleanup EXIT ERR

  # Generate output file names
  generate_ota_info || return 1
  # Set up the native helper contract and install its Python dependencies in
  # the work directory, outside the pristine helper source checkout.
  env_setup || return 1
  # Check the native extension and release URL options before touching the OTA.
  helper_contract_preflight || return 1
  # Patch OTA with avbroot and afsr by leveraging my-avbroot-setup
  patch_ota
}

# Function to cleanup the temporary files and unset the keys when not in interactive mode
function cleanup() {
  if [[ "${CLEANUP}" != 'true' ]]; then
    echo -e "Cleanup is disabled. Exiting...\n"
    return
  fi

  echo "Cleaning up..."
  rm -rf "${WORKDIR}"
  unset "${KEYS[@]}"
  echo "Cleanup complete."
}

# Generate the AVB and OTA signing keys.
# Has to be called manually.
function generate_keys() {
  # Keep locally generated signing material in the ignored .keys directory unless
  # the caller explicitly set custom KEYS paths before sourcing this file.
  if [[ "${KEYS[AVB]}" == "avb.key" ]]; then
    KEYS[AVB]=".keys/avb.key"
  fi
  if [[ "${KEYS[OTA]}" == "ota.key" ]]; then
    KEYS[OTA]=".keys/ota.key"
  fi
  if [[ "${KEYS[CERT_OTA]}" == "ota.crt" ]]; then
    KEYS[CERT_OTA]=".keys/ota.crt"
  fi
  if [[ "${KEYS[PKMD]}" == "avb_pkmd.bin" ]]; then
    KEYS[PKMD]=".keys/avb_pkmd.bin"
  fi

  mkdir -p \
    "$(dirname "${KEYS[AVB]}")" \
    "$(dirname "${KEYS[OTA]}")" \
    "$(dirname "${KEYS[CERT_OTA]}")" \
    "$(dirname "${KEYS[PKMD]}")"

  # Generate the AVB and OTA signing keys
  run_executable_tool avbroot key generate-key -o "${KEYS[AVB]}" || return 1
  run_executable_tool avbroot key generate-key -o "${KEYS[OTA]}" || return 1

  # Convert the public key portion of the AVB signing key to the AVB public key metadata format
  # This is the format that the bootloader requires when setting the custom root of trust
  run_executable_tool avbroot key encode-avb \
    -k "${KEYS[AVB]}" -o "${KEYS[PKMD]}" || return 1

  # Generate a self-signed certificate for the OTA signing key
  # This is used by recovery to verify OTA updates when sideloading
  run_executable_tool avbroot key generate-cert \
    -k "${KEYS[OTA]}" -o "${KEYS[CERT_OTA]}" || return 1

  # Convert the keys to base64 which can be used in CI/CD pipeline environment
  base64_encode
}

# Function to patch the OTA with the AVB and OTA keys
# Leverages `my-avbroot-setup` to patch the OTA
# This function does a lot of things before patching the OTA
function patch_ota() {
  apply_rom_module_policy || return 1
  resolve_root_mode || return 1

  if [[ -z "${ROM_PROFILE[PROVIDER]:-}" ]]; then
    resolve_rom_profile || return 1
  fi

  local source_ota="${WORKDIR}/${GRAPHENEOS[OTA_TARGET]}.zip"
  if [[ "${ROM_FAMILY}" == 'grapheneos' ]] && locked_catalog_requested; then
    patch_authenticated_grapheneos_source "${source_ota}"
  else
    patch_ota_with_source "${source_ota}" "${WORKDIR}/extracted/avb_pkmd.bin" \
      "${WORKDIR}/extracted/ota/META-INF/com/android/otacert"
  fi
}

function patch_ota_with_source() {
  if [[ "${INTERACTIVE_MODE}" != 'true' ]]; then
    base64_decode || return 1
  fi

  # Set the paths
  local source_ota="${1}" source_avb_key="${2}" source_ota_cert="${3}" source_digest="${4:-}"
  local pkmd="${KEYS[PKMD]}"
  local magisk_path="${WORKDIR}/modules/magisk.apk"
  local my_avbroot_setup="${WORKDIR}/tools/my-avbroot-setup"
  local -a locked_module_args=()

  # Activate the virtual environment
  if [ -z "${VIRTUAL_ENV:-}" ]; then
    enable_venv "${my_avbroot_setup}" || return 1
  fi

  # Catalog and legacy extension modules are prepared against one reviewed
  # helper extension. Locked artifacts are resolved and verified before OTA
  # contents are unpacked.
  prepare_adapter_extension "${my_avbroot_setup}" || return 1
  if locked_catalog_requested; then
    prepare_locked_catalog_modules locked_module_args "${my_avbroot_setup}" || return 1
  fi

  # Builds without a preauthenticated source retain the existing extraction path.
  if [[ -z "${source_digest}" ]] &&
    [[ ! -e "${source_avb_key}" || ! -e "${source_ota_cert}" ]]; then
    echo "Extracting official keys..."
    extract_official_keys || return 1
  fi

  # The normal strict verifier receives a certificate extracted from the OTA.
  # For pdx235, independently match that certificate to the pinned LineageOS
  # publisher and to this exact downloaded source ZIP, whether or not any
  # source care-map exception is requested. The helper subsequently performs
  # full OTA signature and payload/AVB verification with that certificate.
  source_care_map_require_lineageos_pdx235_publisher \
    "${ROM_FAMILY}" "${DEVICE_NAME:-}" "${source_ota}" \
    "${source_ota_cert}" || return 1

  # Do not take the historical "output already exists" success path for this
  # affected device: it skips both helper cryptographic and care-map postflight.
  # Fail closed on pre-existing rootless/Magisk bytes or sidecars. A future
  # independently reviewed implementation may replace this with mandatory
  # fresh verification of *every* signed output, including the secondary.
  local secondary_ota=''
  if [[ "${RESOLVED_ROOT_MODE}" == 'both' ]]; then
    secondary_ota="${OUTPUTS[PATCHED_OTA_MAGISK]}"
  fi
  reject_pdx235_preexisting_outputs \
    "${ROM_FAMILY}" "${DEVICE_NAME:-}" "${RESOLVED_ROOT_MODE}" \
    "${OUTPUTS[PATCHED_OTA]}" "${secondary_ota}" || return 1

  if [[ -e "${OUTPUTS[PATCHED_OTA]}" || -L "${OUTPUTS[PATCHED_OTA]}" ||
    ( -n "${secondary_ota}" && ( -e "${secondary_ota}" || -L "${secondary_ota}" ) ) ]]; then
    # The helper may have written outputs before a diagnostic failure. Reusing
    # those files would bypass the guard on the next attempt. Release preflight
    # can still reuse an independently matched published selection; local bytes
    # need a fresh build, not an existence-only success path.
    echo 'Error: requested OTA output already exists locally; move it aside before a fresh verified build.' >&2
    return 1
  else
    echo -e "Patching OTA..."
    local args=()
    local tool_runner_prefix
    # Use the guarded source-built verifier for current LineageOS 24.0
    # nightlies, not only the frozen 23.2 development fixture. Publication
    # scope remains an independent earlier policy check.
    local runtime_care_map_active=false
    if is_care_map_development_profile ||
      pdx235_guarded_runtime_care_map_required; then
      runtime_care_map_active=true
      if is_care_map_development_profile; then
        activate_development_profile || return 1
      fi
      args+=("--runtime-care-map")
    else
      tool_runner_prefix="$(executable_tool_runner_prefix_json)" || return 1
      args+=("--tool-runner-prefix-json" "${tool_runner_prefix}")
    fi

    # OTA input and output
    args+=("--input" "${source_ota}")
    args+=("--output" "${OUTPUTS[PATCHED_OTA]}")

    # The helper retains its own source and output verification.
    args+=("--verify-public-key-avb" "${source_avb_key}")
    args+=("--verify-cert-ota" "${source_ota_cert}")

    # Never enable the exception just because this is LineageOS/pdx235.
    # The October 9 source publisher and filesystem fingerprints have been
    # authenticated, but corrected output/runtime verification remains
    # unresolved; the checked-in pin is intentionally empty (strict default).
    # If a source is ever independently reviewed and pinned, also require the
    # exact source bytes, release filename, device and avbroot version.
    if [[ -n "${_SOURCE_CARE_MAP_PDX235_20261009_SHA256}" &&
      "${ROM_FAMILY}" == 'lineageos' && "${DEVICE_NAME:-}" == 'pdx235' ]]; then
      local active_avbroot_version
      if active_avbroot_version="$(run_executable_tool avbroot --version)" &&
        source_care_map_exception_allowed \
          "${ROM_FAMILY}" "${DEVICE_NAME}" "${GRAPHENEOS[OTA_TARGET]}" \
          "${source_ota}" "${active_avbroot_version}" \
          "${source_ota_cert}"; then
        args+=("--allow-source-care-map-mismatch")
      fi
    fi

    # PixeneOS decoded keys and certificates
    args+=("--sign-key-avb" "${KEYS[AVB]}")
    args+=("--sign-key-ota" "${KEYS[OTA]}")
    args+=("--sign-cert-ota" "${KEYS[CERT_OTA]}")

    # Passphrases for AVB and OTA keys
    args+=("--pass-avb-env-var" "PASSPHRASE_AVB")
    args+=("--pass-ota-env-var" "PASSPHRASE_OTA")

    rm -rf -- "${WORKDIR}/extracted/extracts/" || return 1

    # Modules and their signatures
    prepare_enabled_adapters "${my_avbroot_setup}" || return 1
    append_enabled_module_arguments args || return 1
    [[ -z "${ADAPTER_EXTENSION_PATH:-}" ]] ||
      args+=(--adapter-extension "${ADAPTER_EXTENSION_PATH}")
    args+=("${locked_module_args[@]}")

    if [[ "${ROM_PROFILE[CLEAR_VBMETA_FLAGS]}" == 'true' ]]; then
      args+=("--patch-arg=--clear-vbmeta-flags")
    fi

    # Add debug module if unauthorized ADB is enabled
    if [[ "${ADDITIONALS[DEBUG]}" == 'true' ]]; then
        echo -e "Unauthorized ADB is enabled. Setting up debug module...\n"
        setup_debug_module || return 1
        args+=("--module-debug" "${WORKDIR}/modules/dummy.zip")
        args+=("--module-debug-sig" "${WORKDIR}/modules/dummy.zip.sig")
    else
        echo -e "Unauthorized ADB is not enabled. Skipping debug module setup...\n"
    fi

    if [[ "${ADDITIONALS[MAS_COMPATIBLE_SEPOLICY]}" == 'true' ]]; then
      echo -e "Compatible SEPolicy Flag is enabled.  Adding patch argument to setup script...\n"
      args+=("--compatible-sepolicy")
    else
      echo -e "Compatible SEPolicy Flag is NOT enabled. Continuing...\n"
    fi

    # Root selection is the only part of the helper patch plan that differs
    # between the two outputs. ROOT_MODE=both keeps rootless as the primary
    # output and asks the helper for a Magisk secondary output from the exact
    # same prepared replacement images.
    case "${RESOLVED_ROOT_MODE}" in
      magisk)
        echo -e "Magisk is enabled. Modifying the setup script...\n"
        args+=("--patch-arg=--magisk" "--patch-arg" "${magisk_path}")
        args+=("--patch-arg=--magisk-preinit-device" "--patch-arg" "${MAGISK[PREINIT]}")
        ;;
      rootless)
        args+=("--patch-arg=--rootless")
        echo -e "Magisk is not enabled. Continuing rootless...\n"
        ;;
      both)
        args+=("--patch-arg=--rootless")
        args+=("--skip-custota-tool")
        args+=("--secondary-output" "${OUTPUTS[PATCHED_OTA_MAGISK]}")
        args+=("--secondary-patch-arg=--magisk")
        args+=("--secondary-patch-arg" "${magisk_path}")
        args+=("--secondary-patch-arg=--magisk-preinit-device")
        args+=("--secondary-patch-arg" "${MAGISK[PREINIT]}")
        # LineageOS vbmeta commonly ships with verification-disabled flags.
        # The rootless plan already clears them; the Magisk secondary plan
        # must receive the same profile-wide requirement independently.
        if [[ "${ROM_PROFILE[CLEAR_VBMETA_FLAGS]}" == 'true' ]]; then
          args+=("--secondary-patch-arg=--clear-vbmeta-flags")
        fi
        ;;
    esac

    # Keep large helper images on the build filesystem rather than a small
    # host /tmp tmpfs. Only the child inherits this private scratch location.
    local release_url
    release_url="$(release_location_for_output "${OUTPUTS[PATCHED_OTA]}")" || return 1
    local -a helper_command=(python "${my_avbroot_setup}/patch.py")
    if [[ "${runtime_care_map_active}" == true ]]; then
      local repository_root build_parent
      repository_root="$(git rev-parse --show-toplevel)" || return 1
      build_parent="$(mktemp -d "${WORKDIR}/care-map-source-build.XXXXXX")" || return 1
      helper_command=(python "${my_avbroot_setup}/tools/care-map/build_and_run.py" \
        --modos-repo "${repository_root}" \
        --bootstrap-workdir "$(realpath -- "${WORKDIR}")" \
        --build-workdir "$(realpath -- "${build_parent}")/build" \
        --)
    fi
    local helper_scratch helper_status=0
    if [[ -n "${source_digest}" ]]; then
      require_source_ota_digest "${source_ota}" "${source_digest}" || return 1
    fi
    helper_scratch="$(mktemp -d "$(realpath -- "${WORKDIR}")/helper-scratch.XXXXXX")" || return 1
    TMPDIR="${helper_scratch}" PYTHONDONTWRITEBYTECODE=1 run_patch_helper_with_diagnostics \
      "${source_ota}" "${helper_command[@]}" --release-url "${release_url}" \
      "${args[@]}" || helper_status=$?
    # Python owns cleanup of its nested temporary directories. Remove only an
    # empty parent; preserve debugging contents for the normal WORKDIR lifecycle.
    rmdir -- "${helper_scratch}" 2>/dev/null || :
    [[ "${helper_status}" -eq 0 ]] || return "${helper_status}"

    # A Magisk label is publication metadata, not proof of a working runtime
    # root environment. Static CI can verify the Magisk boot patch and paired
    # output separation, but /data/adb/magisk is provisioned on-device by
    # Magisk's additional-setup/environment-fix flow.
    verify_requested_root_outputs || return 1
    verify_requested_boot_animation_outputs || return 1
    verify_requested_nightzuku_outputs || return 1

    if [[ "${RESOLVED_ROOT_MODE}" == 'both' ]]; then
      generate_custota_variant_sidecars \
        "${OUTPUTS[PATCHED_OTA_ROOTLESS]}" "${OUTPUTS[OTA_METADATA_ROOTLESS]}" || return 1
      generate_custota_variant_sidecars \
        "${OUTPUTS[PATCHED_OTA_MAGISK]}" "${OUTPUTS[OTA_METADATA_MAGISK]}" || return 1
    fi
  fi

  # Deactivate the virtual environment after patching the OTA
  deactivate
}

function run_patch_helper_with_diagnostics() {
  local source_ota="${1}"
  shift
  local report_dir="${MODOS_BUILD_DIAGNOSTICS_DIR:-${WORKDIR}/diagnostics}"
  local -a diagnostic_args=(
    --source-ota "${source_ota}"
    --output-ota "${OUTPUTS[PATCHED_OTA]}"
    --report "${report_dir}/build-diagnostics.json"
    --summary "${report_dir}/build-diagnostics.md"
  )
  if [[ "${RESOLVED_ROOT_MODE}" == both ]]; then
    diagnostic_args+=(--output-ota "${OUTPUTS[PATCHED_OTA_MAGISK]}")
  fi
  if [[ "${ADDITIONALS[MSD]}" == true ]]; then
    diagnostic_args+=(--msd-selected)
  fi
  if [[ "${ROM_FAMILY}" == lineageos && "${DEVICE_NAME:-}" == pdx235 && "${ADDITIONALS[MICROG]}" == true ]]; then
    diagnostic_args+=(--bind-microg-report "${OUTPUTS[PATCHED_OTA]}.microg-patch-report.json")
  fi
  mkdir -p -- "${report_dir}" || return 1
  # Keep the pinned helper and signed MSD archive intact. This consumer guard
  # reports source warnings separately and rejects the emulator fallback before
  # postprocessing or publication. The pinned helper's successful verification
  # and fresh patch report are required before binding the pdx235 output hashes.
  python src/build_diagnostics.py "${diagnostic_args[@]}" -- "$@"
}

function extract_ota_boot_target() {
  local ota_path="${1}"
  local directory="${2}"
  local partitions target image_path

  [[ -f "${ota_path}" ]] || {
    echo "Error: missing OTA for boot-target inspection: ${ota_path}" >&2
    return 1
  }

  partitions="$(run_executable_tool avbroot ota list --input "${ota_path}")" ||
    return 1
  if grep -Fxq -- 'init_boot' <<<"${partitions}"; then
    target='init_boot'
  elif grep -Fxq -- 'boot' <<<"${partitions}"; then
    target='boot'
  else
    echo "Error: OTA has no boot or init_boot partition: ${ota_path}" >&2
    return 1
  fi

  mkdir -p -- "${directory}" || return 1
  if ! run_executable_tool avbroot ota extract \
    --input "${ota_path}" \
    --directory "${directory}" \
    --partition "${target}" >/dev/null; then
    return 1
  fi

  image_path="${directory}/${target}.img"
  [[ -s "${image_path}" ]] || {
    echo "Error: boot-target inspection did not extract ${target}.img." >&2
    return 1
  }

  printf '%s\n' "${target}"
}

# The configured provider and APK on disk must agree. Check the finished
# product image, not just the input lock or the module-selection fingerprint.
function verify_requested_nightzuku_outputs() (
  [[ "${ADDITIONALS[SHIZUKU]}" == true && "${SHIZUKU_PROVIDER}" == nightzuku ]] || return 0
  local lock expected temp_dir ota_path apk actual
  local -a ota_paths=()
  lock="$(shizuku_provider_lock)" || return 1
  expected="$(python3 - "$lock" <<'PYLOCK'
import json
import re
import sys
with open(sys.argv[1], encoding="utf-8") as stream:
    lock = json.load(stream)
(apk,) = (a for module in lock["modules"] for a in module["artifacts"] if a["id"] == "manager-apk")
assert re.fullmatch(r"[a-f0-9]{64}", apk["sha256"])
print(apk["sha256"])
PYLOCK
  )" || return 1
  case "${RESOLVED_ROOT_MODE}" in
    rootless|magisk) ota_paths=("${OUTPUTS[PATCHED_OTA]}") ;;
    both) ota_paths=("${OUTPUTS[PATCHED_OTA_ROOTLESS]}" "${OUTPUTS[PATCHED_OTA_MAGISK]}") ;;
    *) echo "Error: cannot verify Nightzuku for an unknown root mode." >&2; return 1 ;;
  esac

  for ota_path in "${ota_paths[@]}"; do
    temp_dir="$(mktemp -d "${WORKDIR}/nightzuku-verify.XXXXXX")" || return 1
    trap 'rm -rf -- "${temp_dir}"' EXIT
    apk="${temp_dir}/fs_tree/app/Shizuku/Shizuku.apk"
    if ! run_executable_tool avbroot ota extract --input "${ota_path}" \
      --directory "${temp_dir}" --partition product >/dev/null ||
      ! run_executable_tool afsr unpack --input "${temp_dir}/product.img" \
        --output-metadata "${temp_dir}/fs_metadata.toml" --output-tree "${temp_dir}/fs_tree" ||
      [[ ! -f "${apk}" || -L "${apk}" ]] ||
      ! actual="$(sha256sum -- "${apk}")" || [[ "${actual%% *}" != "${expected}" ]]; then
      echo "Error: refusing to publish an OTA without the selected Nightzuku APK: ${ota_path}" >&2
      return 1
    fi
    echo "Verified locked Nightzuku APK in finished OTA: ${ota_path}"
    rm -rf -- "${temp_dir}"
    trap - EXIT
  done
)

function verify_boot_animation_ota() {
  local ota_path="${1}"
  local temp_dir payload_path dark_payload_path ota_abs
  local extract_dir unpack_dir image_path raw_image

  [[ -f "${ota_path}" ]] || {
    echo "Error: missing OTA for boot-animation inspection: ${ota_path}" >&2
    return 1
  }

  _resolve_boot_animation_payloads || return 1
  payload_path="${BOOT_ANIMATION_LIGHT_PAYLOAD}"
  dark_payload_path="${BOOT_ANIMATION_DARK_PAYLOAD}"
  temp_dir="$(mktemp -d "${WORKDIR}/boot-animation-verify.XXXXXX")" || return 1
  temp_dir="$(realpath -- "${temp_dir}")" || return 1
  ota_abs="$(realpath -- "${ota_path}")" || {
    rm -rf -- "${temp_dir}"
    return 1
  }

  extract_dir="${temp_dir}/extract-product"
  unpack_dir="${temp_dir}/unpack-product"
  mkdir -p -- "${extract_dir}" "${unpack_dir}" || {
    rm -rf -- "${temp_dir}"
    return 1
  }

  if ! run_executable_tool avbroot ota extract \
    --input "${ota_abs}" \
    --directory "${extract_dir}" \
    --partition product >/dev/null; then
    rm -rf -- "${temp_dir}"
    return 1
  fi

  image_path="${extract_dir}/product.img"
  [[ -s "${image_path}" ]] || {
    echo "Error: boot-animation verification did not extract product.img." >&2
    rm -rf -- "${temp_dir}"
    return 1
  }
  image_path="$(realpath -- "${image_path}")" || {
    rm -rf -- "${temp_dir}"
    return 1
  }

  raw_image="${unpack_dir}/raw.img"
  if ! run_executable_tool avbroot avb unpack --quiet \
    --input "${image_path}" \
    --output-info "${unpack_dir}/avb.toml" \
    --output-raw "${raw_image}" ||
    ! run_executable_tool afsr unpack --input "${raw_image}" \
      --output-metadata "${unpack_dir}/fs_metadata.toml" \
      --output-tree "${unpack_dir}/fs_tree"; then
    rm -rf -- "${temp_dir}"
    return 1
  fi

  if ! python3 src/boot_animation.py verify-runtime \
    "${payload_path}" \
    "${dark_payload_path}" \
    "${unpack_dir}/fs_tree/media/bootanimation.zip" \
    "${unpack_dir}/fs_tree/media/bootanimation-dark.zip"; then
    rm -rf -- "${temp_dir}"
    return 1
  fi

  rm -rf -- "${temp_dir}"
  echo "Verified custom boot animation in finished OTA product image: ${ota_path}"
}

function verify_requested_boot_animation_outputs() {
  local -a ota_paths=()
  local ota_path

  [[ "${ADDITIONALS[BOOT_ANIMATION]}" == 'true' ]] || return 0

  case "${RESOLVED_ROOT_MODE}" in
    rootless|magisk)
      ota_paths=("${OUTPUTS[PATCHED_OTA]}")
      ;;
    both)
      ota_paths=(
        "${OUTPUTS[PATCHED_OTA_ROOTLESS]}"
        "${OUTPUTS[PATCHED_OTA_MAGISK]}"
      )
      ;;
    *)
      echo "Error: cannot verify boot animation for root mode: ${RESOLVED_ROOT_MODE}" >&2
      return 1
      ;;
  esac

  for ota_path in "${ota_paths[@]}"; do
    if ! verify_boot_animation_ota "${ota_path}"; then
      rm -f -- "${ota_path}" "${ota_path}.csig"
      echo "Error: refusing to keep or publish an OTA without verified custom boot animation." >&2
      return 1
    fi
  done
}


function verify_magisk_ota() {
  local ota_path="${1}"
  local expected_preinit="${2}"
  local temp_dir target image_path magisk_info

  temp_dir="$(mktemp -d "${WORKDIR}/magisk-verify.XXXXXX")" || return 1
  target="$(extract_ota_boot_target "${ota_path}" "${temp_dir}")" || {
    rm -rf -- "${temp_dir}"
    return 1
  }
  image_path="${temp_dir}/${target}.img"

  if ! magisk_info="$(run_executable_tool avbroot boot magisk-info \
    --image "${image_path}" 2>&1)"; then
    echo "Error: OTA labeled as Magisk has no detectable Magisk boot patch." >&2
    rm -rf -- "${temp_dir}"
    return 1
  fi
  if ! grep -Fxq -- "PREINITDEVICE=${expected_preinit}" <<<"${magisk_info}"; then
    echo "Error: Magisk OTA does not contain the expected PREINITDEVICE=${expected_preinit}." >&2
    rm -rf -- "${temp_dir}"
    return 1
  fi

  # Magisk metadata alone cannot distinguish a stale APK/version. Compare the
  # actual init and compressed runtime payloads to the verified selected APK.
  if ! run_executable_tool avbroot boot unpack \
    --input "${image_path}" \
    --output-header "${temp_dir}/boot.toml" \
    --output-ramdisk-prefix "${temp_dir}/ramdisk." \
    --no-output-kernel --no-output-second --no-output-recovery-dtbo \
    --no-output-dtb --no-output-vts-signature --no-output-bootconfig --quiet ||
    ! run_executable_tool avbroot cpio unpack \
      --input "${temp_dir}/ramdisk.0" \
      --output-info "${temp_dir}/cpio.toml" \
      --output-tree "${temp_dir}/tree" --quiet ||
    ! run_magisk_artifact verify-ramdisk \
      --apk "${WORKDIR}/modules/magisk.apk" --ramdisk-dir "${temp_dir}/tree" \
      --cpio-info "${temp_dir}/cpio.toml"; then
    echo "Error: finished Magisk boot payload does not match the selected APK." >&2
    rm -rf -- "${temp_dir}"
    return 1
  fi
  rm -rf -- "${temp_dir}"

  echo "Verified Magisk boot-patch evidence in ${ota_path} (${target}, ${VERSION[MAGISK]}, PREINITDEVICE=${expected_preinit})."
}

function verify_paired_root_outputs() {
  local rootless_ota="${1}"
  local magisk_ota="${2}"
  local temp_dir rootless_dir magisk_dir
  local rootless_target magisk_target rootless_image magisk_image
  local rootless_digest magisk_digest

  temp_dir="$(mktemp -d "${WORKDIR}/root-pair-verify.XXXXXX")" || return 1
  rootless_dir="${temp_dir}/rootless"
  magisk_dir="${temp_dir}/magisk"

  rootless_target="$(extract_ota_boot_target "${rootless_ota}" "${rootless_dir}")" || {
    rm -rf -- "${temp_dir}"
    return 1
  }
  magisk_target="$(extract_ota_boot_target "${magisk_ota}" "${magisk_dir}")" || {
    rm -rf -- "${temp_dir}"
    return 1
  }

  if [[ "${rootless_target}" != "${magisk_target}" ]]; then
    echo "Error: paired outputs selected different Magisk boot targets: rootless=${rootless_target}, magisk=${magisk_target}." >&2
    rm -rf -- "${temp_dir}"
    return 1
  fi

  rootless_image="${rootless_dir}/${rootless_target}.img"
  magisk_image="${magisk_dir}/${magisk_target}.img"
  rootless_digest="$(sha256sum -- "${rootless_image}" | awk '{print $1}')"
  magisk_digest="$(sha256sum -- "${magisk_image}" | awk '{print $1}')"

  if [[ "${rootless_digest}" == "${magisk_digest}" ]]; then
    echo "Error: paired rootless and Magisk outputs have identical ${magisk_target} images." >&2
    rm -rf -- "${temp_dir}"
    return 1
  fi

  if run_executable_tool avbroot boot magisk-info \
    --image "${rootless_image}" >/dev/null 2>&1; then
    echo "Error: paired rootless output unexpectedly contains Magisk boot evidence." >&2
    rm -rf -- "${temp_dir}"
    return 1
  fi

  rm -rf -- "${temp_dir}"
  echo "Verified paired boot targets differ and the rootless ${rootless_target} has no Magisk evidence."
}

function verify_requested_root_outputs() {
  local magisk_ota

  case "${RESOLVED_ROOT_MODE}" in
    rootless)
      return 0
      ;;
    magisk)
      magisk_ota="${OUTPUTS[PATCHED_OTA]}"
      ;;
    both)
      magisk_ota="${OUTPUTS[PATCHED_OTA_MAGISK]}"
      ;;
    *)
      echo "Error: cannot verify unknown resolved root mode: ${RESOLVED_ROOT_MODE}" >&2
      return 1
      ;;
  esac

  if ! verify_magisk_ota "${magisk_ota}" "${MAGISK[PREINIT]}"; then
    rm -f -- "${magisk_ota}" "${magisk_ota}.csig"
    echo "Error: refusing to keep or publish an OTA without verified Magisk boot-patch evidence." >&2
    return 1
  fi

  if [[ "${RESOLVED_ROOT_MODE}" == both ]] &&
    ! verify_paired_root_outputs "${OUTPUTS[PATCHED_OTA_ROOTLESS]}" "${magisk_ota}"; then
    rm -f -- "${magisk_ota}" "${magisk_ota}.csig"
    echo "Error: refusing to keep or publish an invalid rootless/Magisk output pair." >&2
    return 1
  fi
}

function release_location_for_output() {
  local artifact_name="${1}"

  resolve_release_repository
  if [[ -n "${PIXENEOS_RELEASE_BASE_URL}" ]]; then
    printf '%s/%s' "${PIXENEOS_RELEASE_BASE_URL%/}" "${artifact_name}"
  else
    printf '%s/%s/%s/releases/download/%s/%s'       "${DOMAIN}"       "${PIXENEOS_RELEASE_OWNER}"       "${PIXENEOS_RELEASE_REPOSITORY}"       "${VERSION[GRAPHENEOS]}"       "${artifact_name}"
  fi
}

function generate_custota_variant_sidecars() {
  local ota_path="${1}"
  local metadata_path="${2}"
  local location

  [[ -f "${ota_path}" ]] || {
    echo "Error: missing OTA for Custota sidecars: ${ota_path}" >&2
    return 1
  }
  location="$(release_location_for_output "${ota_path}")" || return 1

  run_executable_tool custota-tool gen-csig     --input "${ota_path}"     --key "${KEYS[OTA]}"     --cert "${KEYS[CERT_OTA]}"     --passphrase-env-var PASSPHRASE_OTA || return 1

  run_executable_tool custota-tool gen-update-info     --file "${metadata_path}"     --location "${location}"
}

function resolve_release_repository() {
  local github_repository="${GITHUB_REPOSITORY:-}"

  if [[ -z "${PIXENEOS_RELEASE_OWNER}" && "${github_repository}" == */* ]]; then
    PIXENEOS_RELEASE_OWNER="${github_repository%%/*}"
  fi

  if [[ -z "${PIXENEOS_RELEASE_REPOSITORY}" && "${github_repository}" == */* ]]; then
    PIXENEOS_RELEASE_REPOSITORY="${github_repository#*/}"
  fi

  PIXENEOS_RELEASE_OWNER="${PIXENEOS_RELEASE_OWNER:-0cwa}"
  PIXENEOS_RELEASE_REPOSITORY="${PIXENEOS_RELEASE_REPOSITORY:-${PROJECT_NAME}}"
}

# Function to setup the environment for the my-avbroot-setup script
function my_avbroot_setup() {
  resolve_release_repository

  local helper_root="${WORKDIR}/tools/my-avbroot-setup"
  local compatibility_helper="tools/compat/avbroot_setup_compat.py"
  local helper_source="${PIXENEOS_AVBROOT_SETUP_SOURCE:-${DOMAIN}/0cwa/my-avbroot-setup}"
  local location_path
  local -a compatibility_args=()
  if is_care_map_development_profile; then
    activate_development_profile || return 1
    helper_source="${PIXENEOS_AVBROOT_SETUP_SOURCE}"
    compatibility_args+=("--manifest" "${PIXENEOS_DEVELOPMENT_COMPAT_MANIFEST}")
  fi

  if [[ -n "${PIXENEOS_RELEASE_BASE_URL}" ]]; then
    location_path="${PIXENEOS_RELEASE_BASE_URL%/}/${OUTPUTS[PATCHED_OTA]}"
  else
    location_path="${DOMAIN}/${PIXENEOS_RELEASE_OWNER}/${PIXENEOS_RELEASE_REPOSITORY}/releases/download/${VERSION[GRAPHENEOS]}/${OUTPUTS[PATCHED_OTA]}"
  fi

  echo 'Applying pinned helper compatibility...'
  python3 "${compatibility_helper}" "${compatibility_args[@]}" \
    --source "${helper_source}" \
    "${helper_root}" \
    "${location_path}" \
    "${VERSION[AVBROOT_SETUP]}"
}

# Fail early when the helper checkout is not the exact revision PixeneOS pins.
# The native compatibility validator performs the stronger origin/status/source
# validation later; this cheap check intentionally runs before OTA acquisition.
function helper_repository_preflight() {
  local helper_root="${WORKDIR}/tools/my-avbroot-setup"
  local actual

  actual="$(git -C "${helper_root}" rev-parse --verify 'HEAD^{commit}' 2>/dev/null)" || {
    echo "Error: helper repository is missing or has no commit: ${helper_root}" >&2
    return 1
  }

  if [[ "${actual}" != "${VERSION[AVBROOT_SETUP]}" ]]; then
    echo "Error: helper contract mismatch: expected ${VERSION[AVBROOT_SETUP]}, got ${actual}" >&2
    return 1
  fi
}

# Run after env_setup: by this point the fail-closed native source check and
# pyproject dependencies are in place, so --help exercises the pinned helper.
function helper_contract_preflight() {
  local helper_root="${WORKDIR}/tools/my-avbroot-setup"
  local help_output option

  if ! help_output="$(PYTHONDONTWRITEBYTECODE=1 python "${helper_root}/patch.py" --help)"; then
    echo "Error: helper patch.py contract smoke check failed" >&2
    return 1
  fi
  for option in --release-url --adapter-extension; do
    if [[ "${help_output}" != *"${option}"* ]]; then
      echo "Error: pinned helper patch.py lacks native option ${option}." >&2
      return 1
    fi
  done
}

# Function to setup the environment variables and paths for patching the OTA
function env_setup() {
  local my_avbroot_setup="${WORKDIR}/tools/my-avbroot-setup"
  local pyproject_file="${my_avbroot_setup}/pyproject.toml"
  local tool flag executable variable path_prefix
  local -a selected_tools=()
  local -a resolved_executables=()
  local -a executable_directories=()

  # Restore the caller PATH from the last successful setup before resolving a
  # new selection. Only the exact prefix injected by this function is removed.
  unset PIXENEOS_AVBROOT_BIN PIXENEOS_AFSR_BIN PIXENEOS_CUSTOTA_TOOL_BIN
  if [[ -n "${PIXENEOS_EXECUTABLE_PATH_PREFIX:-}" ]]; then
    if [[ "${PATH}" == "${PIXENEOS_EXECUTABLE_PATH_PREFIX}" ]]; then
      PATH=""
    elif [[ "${PATH}" == "${PIXENEOS_EXECUTABLE_PATH_PREFIX}:"* ]]; then
      PATH="${PATH#"${PIXENEOS_EXECUTABLE_PATH_PREFIX}:"}"
    elif [[ -n "${PIXENEOS_EXECUTABLE_BASE_PATH+x}" ]]; then
      PATH="${PIXENEOS_EXECUTABLE_BASE_PATH}"
      export PATH
      unset PIXENEOS_EXECUTABLE_PATH_PREFIX PIXENEOS_EXECUTABLE_BASE_PATH
      echo "Error: executable PATH prefix changed after setup." >&2
      return 1
    else
      unset PIXENEOS_EXECUTABLE_PATH_PREFIX
      echo "Error: executable PATH tracking is incomplete." >&2
      return 1
    fi
    export PATH
  fi
  unset PIXENEOS_EXECUTABLE_PATH_PREFIX PIXENEOS_EXECUTABLE_BASE_PATH

  # Resolve the complete enabled set before modifying helper source, activating
  # an environment, or exposing any executable binding.
  for tool in "${LOCKED_EXECUTABLE_TOOLS[@]}"; do
    flag="$(flag_check "${tool}")"
    if [[ "${flag}" != "true" ]]; then
      continue
    fi
    executable="$(resolve_executable_tool "${tool}")" || return 1
    selected_tools+=("${tool}")
    resolved_executables+=("${executable}")
  done

  # Set up `my-avbroot-setup` only after every enabled executable resolved.
  my_avbroot_setup || return 1

  # Enabled python virtual environment
  enable_venv "${my_avbroot_setup}" || return 1

  # Install required Python packages from the maintained helper's pyproject.
  if [[ -f "${pyproject_file}" ]]; then
    if ! command -v uv &>/dev/null; then
      echo -e "uv not found. Installing..."
      python3 -m pip install uv || return 1
    fi

    echo -e "Installing required Python packages from pyproject.toml..."
    uv pip install -r "${pyproject_file}" || return 1
  else
    echo -e "Warning: pyproject.toml not found at ${my_avbroot_setup}"
  fi

  local index
  for index in "${!selected_tools[@]}"; do
    tool="${selected_tools[${index}]}"
    executable="${resolved_executables[${index}]}"
    case "${tool}" in
      avbroot) variable="PIXENEOS_AVBROOT_BIN" ;;
      afsr) variable="PIXENEOS_AFSR_BIN" ;;
      custota-tool) variable="PIXENEOS_CUSTOTA_TOOL_BIN" ;;
    esac
    printf -v "${variable}" '%s' "${executable}"
    export "${variable}"
    executable_directories+=("$(dirname -- "${executable}")")
  done

  # Keep compatibility paths for callers; helper tool execution uses the
  # authenticated runner prefix. Track this prefix for repeated setup.
  if ((${#executable_directories[@]})); then
    path_prefix="$(IFS=:; echo "${executable_directories[*]}")"
    PIXENEOS_EXECUTABLE_BASE_PATH="${PATH}"
    PIXENEOS_EXECUTABLE_PATH_PREFIX="${path_prefix}"
    export PATH="${path_prefix}:${PATH}"
  fi
}

# Function to enable the python virtual environment
function enable_venv() {
  local helper_root="${1:-}"
  local venv_parent venv_root activate_script
  if [[ -z "${helper_root}" ]]; then
    if [[ "$(basename -- "$(pwd)")" == my-avbroot-setup ]]; then
      helper_root="$(pwd -P)"
    else
      helper_root="$(find . -type d -name my-avbroot-setup -print -quit)"
    fi
  fi
  if [[ -z "${helper_root}" || ! -d "${helper_root}" || -L "${helper_root}" ]]; then
    echo "Error: pinned helper source directory is unavailable for Python setup." >&2
    return 1
  fi

  venv_parent="${WORKDIR:-$(dirname -- "${helper_root}")}/venvs"
  venv_root="${venv_parent}/my-avbroot-setup"
  case "$(realpath -m -- "${venv_root}")/" in
    "$(realpath -m -- "${helper_root}")/"*)
      echo "Error: helper virtual environment must be outside its source checkout." >&2
      return 1
      ;;
  esac
  activate_script="${venv_root}/bin/activate"
  if [[ ! -f "${activate_script}" ]]; then
    if [[ -e "${venv_root}" || -L "${venv_root}" ]]; then
      echo "Error: helper virtual environment path exists but is not usable: ${venv_root}" >&2
      return 1
    fi
    mkdir -p -- "${venv_parent}" || return 1
    python3 -m venv "${venv_root}" || return 1
  fi
  if [[ -n "${VIRTUAL_ENV:-}" && "$(realpath -m -- "${VIRTUAL_ENV}")" != "$(realpath -m -- "${venv_root}")" ]]; then
    if declare -F deactivate >/dev/null; then deactivate; fi
  fi
  source "${activate_script}" || return 1
  [[ -n "${VIRTUAL_ENV:-}" ]]
}

# Construct URL for the tools and download them
# This function is called by download_dependencies function when running in non-interactive mode
function url_constructor() {
  local repository="${1}"
  local user='chenxiaolong'
  local authority=''
  INTERACTIVE_MODE="${2:-true}"

  local repository_upper_case=$(echo "${repository}" | tr '[:lower:]' '[:upper:]')

  echo -e "Constructing URL for \`${repository}\` as \`${repository}\` is non-existent at \`${WORKDIR}\`..."
  # `my-avbroot-setup` is git repository
  if [[ "${repository}" == "my-avbroot-setup" ]]; then
    URL="${PIXENEOS_AVBROOT_SETUP_SOURCE:-${DOMAIN}/0cwa/${repository}}"
    SIGNATURE_URL=""
    case "${URL}" in
      git@*:* )
        [[ "${URL%%@*}" == 'git' ]] || {
          echo 'Error: authenticated helper repository URLs are not allowed.' >&2
          return 1
        }
        ;;
      *://*)
        authority="${URL#*://}"
        authority="${authority%%/*}"
        if [[ "${authority}" == *'@'* && "${URL}" != ssh://git@* ]]; then
          echo 'Error: authenticated helper repository URLs are not allowed.' >&2
          return 1
        fi
        ;;
    esac
  elif is_locked_executable_tool "${repository}"; then
    echo "Error: executable tools must be acquired from the immutable lock." >&2
    return 1
  else
    local suffix="release"

    local download_page="${DOMAIN}/${user}/${repository}/releases/download"
    local version="v${VERSION[${repository_upper_case}]}"
    local application="${repository}-${VERSION[${repository_upper_case}]}-${suffix}.zip"

    URL="${download_page}/${version}/${application}"
    SIGNATURE_URL="${download_page}/${version}/${application}.sig"
  fi

  if [[ "${repository}" == 'my-avbroot-setup' ]]; then
    echo -e "URL for \`${repository}\` configured."
  else
    echo -e "URL for \`${repository}\`: ${URL}"
  fi

  # If the script is running in interactive mode, prompt the user to overwrite the existing files
  if [[ "${INTERACTIVE_MODE}" == 'true' ]]; then
    if [[ -e "${WORKDIR}/tools/${repository}" || -e "${WORKDIR}/modules/${repository}.zip" || -e "${WORKDIR}/signatures/${repository}.zip.sig" ]]; then
      echo -n "Warning: \`${repository}\` already exists in \`${WORKDIR}\`\nOverwrite? (y/n) [default: yes]: "
      read -r confirm
      confirm=${confirm:-"yes"}
      if [[ $confirm =~ ^[yY](es|ES)?$ ]]; then
        echo "Removing existing files..."
        rm -rf "${WORKDIR}/tools/${repository}" "${WORKDIR}/modules/${repository}.zip" "${WORKDIR}/signatures/${repository}.zip.sig"
      else
        echo "Aborted."
        exit 1
      fi
    fi
  fi

  # Make the get call to download the tools and modules
  get "${repository}" "${URL}" "${SIGNATURE_URL}"
}

# Function to download the dependencies
# This calls the constructor that constructs the URL for the tools and modules
function download_dependencies() {
  local tool="${1}"
  INTERACTIVE_MODE='false'

  if type url_constructor &>/dev/null; then
    url_constructor "${tool}" "${INTERACTIVE_MODE}"
  else
    echo -e "Error: \`url_constructor\` function is not defined."
    exit 1
  fi
}

# Extract the OTA's embedded verification certificate and root vbmeta AVB
# public key. Use avbroot's structured extractor: the old "avb info | sed"
# pipeline also matched chained-partition public_key fields, concatenating
# multiple independent keys into one invalid AVB key file.
function extract_official_keys() {
  local ota_zip="${WORKDIR}/${GRAPHENEOS[OTA_TARGET]}.zip"
  local public_key="${WORKDIR}/extracted/avb_pkmd.bin"

  mkdir -p -- "${WORKDIR}/extracted" "${WORKDIR}/extracted/extracts" || return 1
  rm -f -- "${public_key}" || return 1

  # avbroot's structured extractor returns only the root vbmeta header's key;
  # chained descriptors are never included. Retain the existing --all image
  # extraction for compatibility with downstream consumers.
  run_executable_tool avbroot ota extract \
    --input "${ota_zip}" \
    --directory "${WORKDIR}/extracted/extracts" \
    --all \
    --public-key-avb "${public_key}" || return 1

  if [[ ! -s "${public_key}" ]]; then
    echo "Error: the source OTA has no root vbmeta AVB public key; refusing to patch without verification." >&2
    return 1
  fi

  # Preserve the existing OTA certificate extraction path. The helper uses
  # this certificate to validate the source OTA and recovery consistency.
  unzip "${ota_zip}" -d "${WORKDIR}/extracted/ota" || return 1
}

function dirty_suffix() {
  if [[ -n "$(git status --porcelain --untracked-files=no)" ]]; then
    echo "-dirty"
  else
    echo ""
  fi
}

# Function to make directories
function make_directories() {
  mkdir -p \
    "${WORKDIR}" \
    "${WORKDIR}/.keys" \
    "${WORKDIR}/extracted/extracts" \
    "${WORKDIR}/extracted/ota" \
    "${WORKDIR}/modules" \
    "${WORKDIR}/signatures" \
    "${WORKDIR}/tools"
  chmod 0700 -- "${WORKDIR}" "${WORKDIR}/.keys" "${WORKDIR}/tools"
}

function _generate_ota_variant_info() {
  local variant="${1}"
  local original_root="${ADDITIONALS[ROOT]}"
  local flavor debug_suffix=''

  case "${variant}" in
    rootless)
      ADDITIONALS[ROOT]=false
      flavor='rootless'
      ;;
    magisk)
      ADDITIONALS[ROOT]=true
      flavor="magisk-${VERSION[MAGISK]}"
      ;;
    *)
      echo "Error: unsupported concrete root variant: ${variant}" >&2
      return 1
      ;;
  esac

  if [[ "${ADDITIONALS[DEBUG]}" == 'true' ]]; then
    debug_suffix='-debug-adb'
  fi

  if ! module_selection_fingerprint >/dev/null; then
    ADDITIONALS[ROOT]="${original_root}"
    return 1
  fi

  VARIANT_SELECTION_FINGERPRINT="${MODULE_SELECTION_FINGERPRINT}"
  VARIANT_PATCHED_OTA="${DEVICE_NAME}-${VERSION[GRAPHENEOS]}-${flavor}${debug_suffix}-${VARIANT_SELECTION_FINGERPRINT}-$(git rev-parse --short HEAD)$(dirty_suffix).zip"
  ADDITIONALS[ROOT]="${original_root}"
}

function generate_ota_info() {
  validate_device_name || return 1
  resolve_root_mode || return 1

  OUTPUTS[PATCHED_OTA_ROOTLESS]=''
  OUTPUTS[PATCHED_OTA_MAGISK]=''
  OUTPUTS[OTA_METADATA_ROOTLESS]=''
  OUTPUTS[OTA_METADATA_MAGISK]=''
  MODULE_SELECTION_FINGERPRINT_ROOTLESS=''
  MODULE_SELECTION_FINGERPRINT_MAGISK=''

  case "${RESOLVED_ROOT_MODE}" in
    rootless)
      _generate_ota_variant_info rootless || return 1
      OUTPUTS[PATCHED_OTA]="${VARIANT_PATCHED_OTA}"
      OUTPUTS[PATCHED_OTA_ROOTLESS]="${VARIANT_PATCHED_OTA}"
      MODULE_SELECTION_FINGERPRINT="${VARIANT_SELECTION_FINGERPRINT}"
      MODULE_SELECTION_FINGERPRINT_ROOTLESS="${VARIANT_SELECTION_FINGERPRINT}"
      ;;
    magisk)
      _generate_ota_variant_info magisk || return 1
      OUTPUTS[PATCHED_OTA]="${VARIANT_PATCHED_OTA}"
      OUTPUTS[PATCHED_OTA_MAGISK]="${VARIANT_PATCHED_OTA}"
      MODULE_SELECTION_FINGERPRINT="${VARIANT_SELECTION_FINGERPRINT}"
      MODULE_SELECTION_FINGERPRINT_MAGISK="${VARIANT_SELECTION_FINGERPRINT}"
      ;;
    both)
      _generate_ota_variant_info rootless || return 1
      OUTPUTS[PATCHED_OTA]="${VARIANT_PATCHED_OTA}"
      OUTPUTS[PATCHED_OTA_ROOTLESS]="${VARIANT_PATCHED_OTA}"
      MODULE_SELECTION_FINGERPRINT="${VARIANT_SELECTION_FINGERPRINT}"
      MODULE_SELECTION_FINGERPRINT_ROOTLESS="${VARIANT_SELECTION_FINGERPRINT}"

      _generate_ota_variant_info magisk || return 1
      OUTPUTS[PATCHED_OTA_MAGISK]="${VARIANT_PATCHED_OTA}"
      MODULE_SELECTION_FINGERPRINT_MAGISK="${VARIANT_SELECTION_FINGERPRINT}"

      # Keep the legacy singular values bound to the primary/rootless output.
      MODULE_SELECTION_FINGERPRINT="${MODULE_SELECTION_FINGERPRINT_ROOTLESS}"
      OUTPUTS[OTA_METADATA_ROOTLESS]="${DEVICE_NAME}-rootless.json"
      OUTPUTS[OTA_METADATA_MAGISK]="${DEVICE_NAME}-magisk.json"
      ;;
  esac
}

function _toml_trim() {
  local value="${1}"
  value="${value#"${value%%[![:space:]]*}"}"
  value="${value%"${value##*[![:space:]]}"}"
  printf '%s' "${value}"
}

function _toml_fail() {
  echo "Error: ${1}" >&2
  return 1
}

function _toml_decode_string() {
  local raw="${1}"
  local value="${raw:1:${#raw}-2}"
  local decoded='' char next index

  for ((index = 0; index < ${#value}; index++)); do
    char="${value:index:1}"
    if [[ "${char}" == "\\" ]]; then
      index=$((index + 1))
      [[ ${index} -lt ${#value} ]] || return 1
      next="${value:index:1}"
      [[ "${next}" == "\\" || "${next}" == '"' ]] || return 1
      decoded+="${next}"
    elif [[ "${char}" == '"' || "${char}" == $'\n' || "${char}" == $'\r' ]]; then
      return 1
    else
      decoded+="${char}"
    fi
  done

  printf '%s' "${decoded}"
}

function _toml_key_definition() {
  local section="${1}"
  local key="${2}"
  local legacy_mode="${3}"

  TOML_KEY_CANONICAL=''
  TOML_KEY_TYPE=''

  config_schema_lookup_key "${section}" "${key}" "${legacy_mode}" || return 1
  TOML_KEY_CANONICAL="${CONFIG_SCHEMA_CANONICAL}"
  TOML_KEY_TYPE="${CONFIG_SCHEMA_TYPE[${TOML_KEY_CANONICAL}]}"
}

function _toml_caller_override_present() {
  config_schema_caller_present "${1}"
}

function _toml_apply_value() {
  local canonical="${1}"
  local value="${2}"

  _toml_caller_override_present "${canonical}" && return 0
  config_schema_apply_value "${canonical}" "${value}"
}

function check_toml_env() {
  local toml_file="${1:-env.toml}"
  local line section='' raw_key raw_value key value type
  local legacy_mode=true seen_section=false
  declare -A seen_sections=()

  TOML_CONFIG_PRESENT=()
  TOML_CONFIG_VALUES=()
  [[ -f "${toml_file}" ]] || return 0

  while IFS= read -r line || [[ -n "${line}" ]]; do
    line="$(_toml_trim "${line}")"
    [[ -z "${line}" || "${line}" == \#* ]] && continue

    if [[ "${line}" =~ ^\[([a-z]+)\]$ ]]; then
      section="${BASH_REMATCH[1]}"
      case "${section}" in
        device|build|github) ;;
        *) _toml_fail "unknown configuration section: ${section}"; return 1 ;;
      esac
      [[ ${seen_sections[${section}]+x} ]] && {
        _toml_fail "duplicate configuration section: ${section}"
        return 1
      }
      seen_sections[${section}]=true
      seen_section=true
      [[ "${section}" != device ]] && legacy_mode=false
      continue
    fi

    [[ "${line}" == \[* ]] && {
      _toml_fail "malformed configuration section: ${line}"
      return 1
    }
    [[ "${line}" =~ ^([^=]+)=(.*)$ ]] || {
      _toml_fail "malformed configuration assignment: ${line}"
      return 1
    }
    raw_key="$(_toml_trim "${BASH_REMATCH[1]}")"
    raw_value="$(_toml_trim "${BASH_REMATCH[2]}")"

    case "${raw_key}" in
      \'*\')
        [[ "${raw_key: -1}" == "'" && ${#raw_key} -gt 2 ]] || {
          _toml_fail "malformed configuration key: ${raw_key}"
          return 1
        }
        key="${raw_key:1:${#raw_key}-2}"
        ;;
      *) key="${raw_key}" ;;
    esac
    [[ "${key}" =~ ^[A-Z_][A-Z0-9_]*$ ||
      "${key}" =~ ^(GRAPHENEOS|ADDITIONALS|MAGISK)\[[A-Z_][A-Z0-9_]*\]$ ]] || {
      _toml_fail "malformed configuration key: ${key}"
      return 1
    }

    if ! _toml_key_definition "${section}" "${key}" "${legacy_mode}"; then
      _toml_fail "unsupported configuration key in [${section:-legacy}]: ${key}"
      return 1
    fi
    type="${TOML_KEY_TYPE}"

    case "${raw_value}" in
      true|false) value="${raw_value}" ;;
      '"'*)
        [[ "${raw_value: -1}" == '"' && ${#raw_value} -ge 2 ]] || {
          _toml_fail "malformed configuration value for ${key}"
          return 1
        }
        value="$(_toml_decode_string "${raw_value}")" || {
          _toml_fail "malformed configuration string for ${key}"
          return 1
        }
        ;;
      *)
        _toml_fail "malformed configuration value for ${key}"
        return 1
        ;;
    esac

    if [[ "${type}" == string && ( "${raw_value}" == true || "${raw_value}" == false ) ]]; then
      _toml_fail "configuration value for ${key} must be a quoted string"
      return 1
    fi

    if ! config_schema_validate_value "${TOML_KEY_CANONICAL}" "${value}"; then
      if [[ "${type}" == boolean ]]; then
        _toml_fail "configuration value for ${key} must be true or false"
      else
        _toml_fail "configuration value for ${key} contains a newline"
      fi
      return 1
    fi

    local canonical="${TOML_KEY_CANONICAL}"
    [[ ${TOML_CONFIG_PRESENT[${canonical}]+x} ]] && {
      _toml_fail "duplicate configuration assignment: ${canonical}"
      return 1
    }
    TOML_CONFIG_PRESENT[${canonical}]=true
    TOML_CONFIG_VALUES[${canonical}]="${value}"
    _toml_apply_value "${canonical}" "${value}"
  done <"${toml_file}"

  if [[ "${seen_section}" == true ]]; then
    echo "Loaded typed configuration from \`${toml_file}\`."
  fi
}

function toml_config_has() {
  [[ ${TOML_CONFIG_PRESENT[${1}]+x} ]]
}

function toml_resolve_value() {
  local canonical="${1-}"
  local fallback="${2-}"

  # Keep the historical public adapter contract: callers may ask for an
  # unknown key and receive their fallback. Strict schema callers use the
  # config_schema_* helpers directly and still fail closed for unknown keys.
  if ! config_schema_key_exists "${canonical}"; then
    printf '%s' "${fallback}"
    return 0
  fi

  config_schema_resolve_value "$@"
}

function supported_tools() {
  local arg="${1:-}"
  local tools=("avbroot" "afsr" "alterinstaller" "custota" "custota-tool" "msd" "bcr" "oemunlockonboot" "my-avbroot-setup")

  if [[ "${arg}" == "cdd" ]]; then
    echo "${tools[@]}"
    return
  fi

  echo -e "Supported tools:"
  for tool in "${tools[@]}"; do
    echo -e "- ${tool}"
  done
  echo -e "- magisk"
}

function help() {
  cat <<EOF
Usage: source src/<file>.sh [functions] [arguments]
functions:
  - url_constructor        Run the URL Constructor function
    - arguments            Supported tool name.
                           Check 'supported_tools' for more info
  - generate_keys          Generate keys
  - help                   Show this help message
  - check_toml_env         Check TOML environment
  - supported_tools        List supported tools
EOF
}
