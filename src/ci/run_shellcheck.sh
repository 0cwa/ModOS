#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 PixeneOS contributors

# Download the pinned ShellCheck release archive, verify its digest and
# negative controls, and lint the repository's shell entry points.

set -euo pipefail

# Pin the official release asset rather than depend on the runner image.
# https://github.com/koalaman/shellcheck/releases/expanded_assets/v0.11.0
[[ "$(uname -m)" == x86_64 ]] || { echo "::error::ShellCheck lock requires x86_64"; exit 1; }
workdir="$(mktemp -d)"
trap 'rm -rf -- "${workdir}"' EXIT
archive="${workdir}/shellcheck.tar.xz"
curl --fail --silent --show-error --location --retry 3 \
  https://github.com/koalaman/shellcheck/releases/download/v0.11.0/shellcheck-v0.11.0.linux.x86_64.tar.xz \
  --output "${archive}"
printf '%s  %s\n' 8c3be12b05d5c177a04c29e3c78ce89ac86f1595681cab149b65b97c4e227198 "${archive}" |
  sha256sum --check
tar -xJf "${archive}" -C "${workdir}" shellcheck-v0.11.0/shellcheck
binary="${workdir}/shellcheck-v0.11.0/shellcheck"

run_shellcheck() {
  local executable="$1"
  shift
  if [[ ! -x "${executable}" ]]; then
    echo "::error::Required ShellCheck executable is unavailable: ${executable}" >&2
    return 127
  fi
  "${executable}" -x -S warning "$@"
}

# Acceptance controls: absence is an error, and a real warning fails.
if run_shellcheck "${workdir}/missing-shellcheck" src/main.sh 2>"${workdir}/missing.log"; then
  echo "::error::Missing ShellCheck unexpectedly succeeded"
  exit 1
else
  [[ "$?" == 127 ]]
fi
grep -q 'Required ShellCheck executable is unavailable' "${workdir}/missing.log"
printf '#!/bin/bash\nunused=value\n' >"${workdir}/warning.sh"
if run_shellcheck "${binary}" "${workdir}/warning.sh" >"${workdir}/warning.log" 2>&1; then
  echo "::error::ShellCheck unexpectedly accepted the warning fixture"
  exit 1
else
  [[ "$?" == 1 ]]
fi
grep -q 'SC2034' "${workdir}/warning.log"
echo "ShellCheck negative controls passed"
"${binary}" --version
"${binary}" --version | grep -Fx 'version: 0.11.0'

if (( $# > 0 )); then
  run_shellcheck "${binary}" "$@"
else
  run_shellcheck "${binary}" src/main.sh src/setup_hooks.sh
fi
