#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2024-2026 PixeneOS contributors

# Require lock/profile inputs to be regular, non-symlink files whose exact
# contents are already committed in the current PixeneOS checkout.
function verify_checked_in_locked_input() {
  local input_path="${1}"
  local repository_root resolved_path relative_path
  local committed_object working_object

  [[ -n "${input_path}" && -f "${input_path}" && ! -L "${input_path}" ]] ||
    return 1

  repository_root="$(git rev-parse --show-toplevel 2>/dev/null)" || return 1
  resolved_path="$(realpath -e -- "${input_path}" 2>/dev/null)" || return 1

  case "${resolved_path}" in
  "${repository_root}"/*)
    relative_path="${resolved_path#"${repository_root}"/}"
    ;;
  *)
    return 1
    ;;
  esac

  git -C "${repository_root}" ls-files --error-unmatch -- \
    "${relative_path}" >/dev/null 2>&1 || return 1
  git -C "${repository_root}" diff --quiet --no-ext-diff -- \
    "${relative_path}" || return 1
  git -C "${repository_root}" diff --cached --quiet --no-ext-diff -- \
    "${relative_path}" || return 1
  committed_object="$(
    git -C "${repository_root}" rev-parse --verify \
      "HEAD:${relative_path}" 2>/dev/null
  )" || return 1
  working_object="$(
    git -C "${repository_root}" hash-object -- "${resolved_path}" 2>/dev/null
  )" || return 1
  [[ "${working_object}" == "${committed_object}" ]]
}
