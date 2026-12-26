#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2024-2026 PixeneOS contributors

# Bind the selected host tools and prepare the pinned patch helper.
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
