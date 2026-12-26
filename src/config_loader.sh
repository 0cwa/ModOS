#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2024-2026 PixeneOS contributors

# Parse env.toml using the typed schema loaded by declarations.sh.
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
