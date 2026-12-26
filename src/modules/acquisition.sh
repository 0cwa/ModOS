#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2024-2026 PixeneOS contributors

# Shared by dependency acquisition and executable environment setup.
declare -a LOCKED_EXECUTABLE_TOOLS=(avbroot afsr custota-tool)

function is_locked_executable_tool() {
  local candidate="${1}"
  local locked_tool

  for locked_tool in "${LOCKED_EXECUTABLE_TOOLS[@]}"; do
    [[ "${candidate}" == "${locked_tool}" ]] && return 0
  done
  return 1
}

# Preserve the public listing order. Catalog payloads are acquired separately
# in prepare.sh. Magisk has a dedicated verified download after this list.
function supported_tools() {
  local arg="${1:-}"
  local tool
  local -a tools=(avbroot afsr)
  for tool in "${MODOS_SIGNED_ZIPS[@]}"; do
    tools+=("$tool")
    # Keep the host executable immediately after the app in the public list.
    if [[ $tool == custota ]]; then tools+=(custota-tool); fi
  done
  tools+=(my-avbroot-setup)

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

  local tools tool flag
  local -a tools_array executable_tools=()
  tools="$(supported_tools cdd)" || return 1
  IFS=' ' read -r -a tools_array <<<"${tools}"

  for tool in "${tools_array[@]}"; do
    is_locked_executable_tool "${tool}" || continue
    flag="$(flag_check "${tool}")"
    if [[ "${flag}" == true ]]; then
      executable_tools+=("${tool}")
    fi
  done

  # Authenticate the complete executable set before extracting any executable.
  if ((${#executable_tools[@]})); then
    bootstrap_executable_tools "${executable_tools[@]}" || return 1
  fi

  for tool in "${tools_array[@]}"; do
    if is_locked_executable_tool "${tool}"; then
      continue
    fi
    flag="$(flag_check "${tool}")"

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
