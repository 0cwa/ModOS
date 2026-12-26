#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2024-2026 PixeneOS contributors

# Stage the exact reviewed extension inputs outside the pinned helper source.
# The builder requires every source, catalog manifest and its own policy to be
# clean committed ModOS inputs with the digest declared by the extension index.
function prepare_adapter_extension() {
  local helper_root="${1}"
  local repository_root output_dir pdx235_msd_enabled=false
  if [[ "${ADDITIONALS[MSD]}" == true && "${ROM_FAMILY}" == lineageos &&
    "${DEVICE_NAME:-}" == pdx235 ]]; then
    pdx235_msd_enabled=true
  fi
  if [[ "${ADDITIONALS[BOOT_ANIMATION]}" != true &&
    "${ADDITIONALS[DISABLE_SYSTEM_UPDATER]}" != true &&
    "${ADDITIONALS[MICROG_SPOOF_PATCH]}" != true &&
    "${ADDITIONALS[SHIZUKU]}" != true &&
    "${ADDITIONALS[SNATCHLOCK]:-false}" != true &&
    "${ADDITIONALS[FSCK_SYSFS_SEPOLICY]}" != true &&
    "${ADDITIONALS[EXFATPROGS_FSCK]}" != true &&
    "${pdx235_msd_enabled}" != true ]]; then
    ADAPTER_EXTENSION_PATH=''
    return 0
  fi
  repository_root="$(git rev-parse --show-toplevel)" || return 1
  output_dir="${WORKDIR}/adapter-extension"
  ADAPTER_EXTENSION_PATH="$(python3 tools/modules/build_adapter_extension.py \
    --repository-root "${repository_root}" \
    --helper-root "${helper_root}" \
    --output "${output_dir}")" || return 1
  export ADAPTER_EXTENSION_PATH
}

# Validate and register the optional local boot-animation module before any
# patch command runs, using the pinned helper's LegacyCliModule registry.
function prepare_boot_animation_module() {
  if [[ "${ADDITIONALS[BOOT_ANIMATION]}" != 'true' ]]; then
    return 0
  fi
  _resolve_boot_animation_payloads || return 1
  local payload_path="${BOOT_ANIMATION_LIGHT_PAYLOAD}"
  local dark_payload_path="${BOOT_ANIMATION_DARK_PAYLOAD}"
  if ! python3 src/boot_animation.py validate "${payload_path}" >/dev/null ||
    ! python3 src/boot_animation.py validate "${dark_payload_path}" >/dev/null; then
    echo "Error: boot animation validation failed; refusing to patch." >&2
    return 1
  fi
  mkdir -p -- "${WORKDIR}/modules" "${WORKDIR}/signatures" || return 1
  : >"${WORKDIR}/modules/boot-animation.zip"
  : >"${WORKDIR}/signatures/boot-animation.zip.sig"
  export PIXENEOS_BOOT_ANIMATION_PATH="${payload_path}"
  export PIXENEOS_BOOT_ANIMATION_DARK_PATH="${dark_payload_path}"
}

# Register the local system-updater removal module in the pinned helper.
# This mirrors the existing boot-animation registration and deliberately avoids
# carrying a fork-only adapter inside my-avbroot-setup.
function prepare_disable_system_updater_module() {
  if [[ "${ADDITIONALS[DISABLE_SYSTEM_UPDATER]}" != 'true' ]]; then
    return 0
  fi
  case "${ROM_FAMILY}" in
    grapheneos|lineageos) ;;
    *)
      echo "Error: stock updater removal is unsupported for ROM family: ${ROM_FAMILY}" >&2
      return 1
      ;;
  esac
  mkdir -p -- "${WORKDIR}/modules" "${WORKDIR}/signatures" || return 1
  : >"${WORKDIR}/modules/disable-system-updater.zip"
  : >"${WORKDIR}/signatures/disable-system-updater.zip.sig"
  export PIXENEOS_ROM_FAMILY="${ROM_FAMILY}"
}

# Register the local microG Companion signer patch. It adds one owner-supplied
# certificate for com.android.vending to LineageOS's restricted signature
# spoofing by patching /system/framework/services.jar (see
# src/microg_spoof_patch.py). baksmali/smali are Java tools downloaded with a
# pinned SHA-256; the certificate is a public build input, never a private key.
function prepare_microg_spoof_patch_module() {
  local cert_path tools_dir

  if [[ "${ADDITIONALS[MICROG_SPOOF_PATCH]}" != 'true' ]]; then
    return 0
  fi

  if [[ "${ROM_FAMILY}" != 'lineageos' ]]; then
    echo "Error: the microG Companion signer patch is supported only for LineageOS." >&2
    return 1
  fi
  if [[ "${ADDITIONALS[MICROG]}" != 'true' ]]; then
    echo "Error: the microG Companion signer patch requires ADDITIONALS[MICROG]=true." >&2
    return 1
  fi
  if ! command -v java >/dev/null 2>&1; then
    echo "Error: the microG Companion signer patch requires java to run baksmali/smali." >&2
    return 1
  fi
  if [[ ! "${ROM_OTA_API_LEVEL:-}" =~ ^[1-9][0-9]*$ ]]; then
    echo "Error: the microG Companion signer patch requires the source OTA's SDK level." >&2
    return 1
  fi
  cert_path="$(_microg_companion_cert_path)" || return 1
  python3 src/microg_spoof_patch.py check-cert "${cert_path}" >/dev/null || return 1

  tools_dir="${WORKDIR}/microg-spoof-tools"
  mkdir -p -- "${WORKDIR}/modules" "${WORKDIR}/signatures" "${tools_dir}" || return 1
  python3 src/microg_spoof_patch.py fetch-tools "${tools_dir}" >/dev/null || return 1
  : >"${WORKDIR}/modules/microg-spoof-patch.zip"
  : >"${WORKDIR}/signatures/microg-spoof-patch.zip.sig"
  export MODOS_MICROG_COMPANION_CERT="${cert_path}"
  export MODOS_BAKSMALI_JAR="${tools_dir}/baksmali-3.0.10-fat.jar"
  export MODOS_SMALI_JAR="${tools_dir}/smali-3.0.10-fat.jar"
  export MODOS_MICROG_SPOOF_API_LEVEL="${ROM_OTA_API_LEVEL}"
}

# Register the local Shizuku adapter and fetch its digest-locked official APK.
# The adapter checks APK bytes and ExtFs checks product file-context labels;
# no privileged permission allowlist or custom SELinux policy is added.
function prepare_shizuku_module() {
  if [[ "${ADDITIONALS[SHIZUKU]}" != 'true' ]]; then
    return 0
  fi
  local shizuku_lock
  shizuku_lock="$(shizuku_provider_lock)" || return 1
  if [[ ! -f "${shizuku_lock}" || -L "${shizuku_lock}" ||
    ! -f src/shizuku.py || -L src/shizuku.py ]]; then
    echo "Error: the Shizuku lock or adapter path is missing or unsafe." >&2
    return 1
  fi
  mkdir -p -- "${WORKDIR}/modules" "${WORKDIR}/signatures" || return 1
  : >"${WORKDIR}/modules/shizuku.zip"
  : >"${WORKDIR}/signatures/shizuku.zip.sig"
  # The shared product image uses the init-managed shell service on every flavor.
  export MODOS_SHIZUKU_PROVIDER="${SHIZUKU_PROVIDER:-${MODOS_SHIZUKU_PROVIDER:-official}}"
  export PIXENEOS_SHIZUKU_ROOT_MODE=rootless
  export PIXENEOS_ROM_FAMILY="${ROM_FAMILY}"
}

# Build a tool against the repository's pinned compiled-policy library.
function build_compiled_policy_tool() {
  local repository_root="${1}"
  local binary="${2}"
  local project_root="${repository_root}/src/exfatprogs_sepolicy"
  local target_dir="${WORKDIR}/build/exfatprogs-sepolicy"
  local toolchain cargo_bin rustc_bin rustc_version rustc_version_number patcher_path libclang_path

  if [[ ! -f "${project_root}/Cargo.toml" || -L "${project_root}/Cargo.toml" ||
    ! -f "${project_root}/Cargo.lock" || -L "${project_root}/Cargo.lock" ||
    ! -f "${project_root}/PROVENANCE.json" || -L "${project_root}/PROVENANCE.json" ||
    ! -f "${project_root}/src/main.rs" || -L "${project_root}/src/main.rs" ]]; then
    echo "Error: pinned compiled-policy sources are missing or unsafe." >&2
    return 1
  fi

  libclang_path="$(resolve_libclang_shared_object)" || return 1

  if command -v rustup >/dev/null 2>&1; then
    toolchain="$(rustup show active-toolchain 2>/dev/null | awk 'NR == 1 {print $1}')" || return 1
    if [[ -z "${toolchain}" ]]; then
      echo "Error: rustup has no active Rust toolchain for ${binary}." >&2
      return 1
    fi
    cargo_bin="$(rustup which cargo --toolchain "${toolchain}")" || return 1
    rustc_bin="$(rustup which rustc --toolchain "${toolchain}")" || return 1
  else
    cargo_bin="$(command -v cargo)" || {
      echo "Error: cargo is required to build ${binary}." >&2
      return 1
    }
    rustc_bin="$(command -v rustc)" || {
      echo "Error: rustc is required to build ${binary}." >&2
      return 1
    }
  fi

  rustc_version="$("${rustc_bin}" --version 2>/dev/null)" || {
    echo "Error: the selected Rust compiler could not report its version." >&2
    return 1
  }
  rustc_version_number="${rustc_version#rustc }"
  rustc_version_number="${rustc_version_number%% *}"
  if [[ "${rustc_version_number}" != '1.99.1' ]]; then
    echo "Error: ${binary} requires rustc 1.99.1; selected ${rustc_version_number:-unknown}." >&2
    return 1
  fi

  if ! env RUSTC="${rustc_bin}" CARGO_TARGET_DIR="${target_dir}" \
    LIBCLANG_PATH="${libclang_path}" \
    "${cargo_bin}" build --locked --release --manifest-path "${project_root}/Cargo.toml" \
      --bin "${binary}" >&2; then
    echo "Error: ${binary} could not be built." >&2
    return 1
  fi

  patcher_path="${target_dir}/release/${binary}"
  if [[ ! -f "${patcher_path}" || -L "${patcher_path}" || ! -x "${patcher_path}" ]]; then
    echo "Error: ${binary} build output is missing or unsafe." >&2
    return 1
  fi
  printf '%s\n' "${patcher_path}"
}

function build_exfatprogs_policy_patcher() {
  EXFATPROGS_POLICY_PATCHER_PATH="$(build_compiled_policy_tool "${1}" exfatprogs-sepolicy-patcher)"
}

# Register the independent SELinux fix module for the pdx235 image. This keeps
# the policy repair selectable without replacing the fsck.exfat executable.
function prepare_fsck_sysfs_sepolicy_module() {
  local repository_root patcher_path
  if [[ "${ADDITIONALS[FSCK_SYSFS_SEPOLICY]}" != 'true' ]]; then
    return 0
  fi
  if [[ "${ROM_FAMILY}" != 'lineageos' || "${DEVICE_NAME:-}" != 'pdx235' ]]; then
    echo "Error: fsck sysfs SELinux patching is supported only for LineageOS pdx235." >&2
    return 1
  fi
  repository_root="$(git rev-parse --show-toplevel)" || return 1
  if [[ ! -f src/fsck_sysfs_sepolicy.py || -L src/fsck_sysfs_sepolicy.py ]]; then
    echo "Error: the fsck sysfs SELinux adapter is missing or unsafe." >&2
    return 1
  fi
  if [[ -z "${EXFATPROGS_POLICY_PATCHER_PATH:-}" ]] &&
    ! build_exfatprogs_policy_patcher "${repository_root}"; then
    return 1
  fi
  patcher_path="${EXFATPROGS_POLICY_PATCHER_PATH}"
  mkdir -p -- "${WORKDIR}/modules" "${WORKDIR}/signatures" || return 1
  : >"${WORKDIR}/modules/fsck-sysfs-sepolicy.zip"
  : >"${WORKDIR}/signatures/fsck-sysfs-sepolicy.zip.sig"
  export PIXENEOS_ROM_FAMILY="${ROM_FAMILY}"
  export PIXENEOS_DEVICE_NAME="${DEVICE_NAME}"
  export PIXENEOS_FSCK_SYSFS_POLICY_PATCHER="${patcher_path}"
}

# Build the narrowly patched MSD policy tool only for the verified pdx235
# LineageOS gadget domain; the original signed ZIP remains the runtime payload.
function prepare_pdx235_msd_module() {
  local source_root tool_root result patcher_path patcher_digest
  local libclang_identity libclang_path libclang_digest
  if [[ "${ADDITIONALS[MSD]}" != true || "${ROM_FAMILY}" != lineageos ||
    "${DEVICE_NAME:-}" != pdx235 ]]; then
    return 0
  fi
  source_root="${WORKDIR}/tools/msd-policy-source"
  tool_root="${WORKDIR}/build/msd-policy"
  mkdir -p -- "${WORKDIR}/tools" || return 1
  if [[ ! -e "${source_root}" && ! -L "${source_root}" ]]; then
    git clone --filter=blob:none --no-checkout \
      https://github.com/chenxiaolong/MSD.git "${source_root}" || return 1
  fi
  if [[ -L "${source_root}" || ! -d "${source_root}/.git" ]]; then
    echo "Error: the pinned MSD source checkout is missing or unsafe." >&2
    return 1
  fi
  git -C "${source_root}" checkout --detach \
    83633f893455ee6cad518c849d2cf147ade5b11d || return 1
  libclang_identity="$(resolve_libclang_identity)" || return 1
  libclang_path="$(sed -n 's/^libclang_path=//p' <<<"${libclang_identity}")"
  libclang_digest="$(sed -n 's/^libclang_sha256=//p' <<<"${libclang_identity}")"
  if [[ ! "${libclang_digest}" =~ ^[0-9a-f]{64}$ || ! -f "${libclang_path}" ||
    -L "${libclang_path}" ]]; then
    echo "Error: selected libclang identity is missing or unsafe." >&2
    return 1
  fi
  result="$(python3 tools/modules/build_msd_policy_patcher.py \
    --source "${source_root}" --target "${tool_root}" \
    --libclang-path "${libclang_path}" --libclang-sha256 "${libclang_digest}")" || return 1
  IFS=$'\t' read -r patcher_path patcher_digest <<<"${result}"
  if [[ -z "${patcher_path}" || ! "${patcher_digest}" =~ ^[0-9a-f]{64}$ ]]; then
    echo "Error: the compiled MSD policy patcher did not report a valid output." >&2
    return 1
  fi
  export PIXENEOS_ROM_FAMILY="${ROM_FAMILY}"
  export PIXENEOS_DEVICE_NAME="${DEVICE_NAME}"
  export MODOS_MSD_POLICY_PATCHER="${patcher_path}"
  export MODOS_MSD_POLICY_PATCHER_SHA256="${patcher_digest}"
}

# Register the locked Termux exfatprogs binary adapter for the one supported
# LineageOS device. The package lock pins the exact aarch64 .deb; the adapter
# extracts only fsck.exfat and runs no package scripts.
function prepare_exfatprogs_fsck_module() {
  if [[ "${ADDITIONALS[EXFATPROGS_FSCK]}" != 'true' ]]; then
    return 0
  fi
  if [[ "${ROM_FAMILY}" != 'lineageos' || "${DEVICE_NAME:-}" != 'pdx235' ]]; then
    echo "Error: exfatprogs fsck replacement is supported only for LineageOS pdx235." >&2
    return 1
  fi
  if [[ "${OUTPUT_SCOPE:-}" != 'local-unpublished' && "${OUTPUT_SCOPE:-}" != 'published' ]]; then
    echo "Error: exfatprogs fsck supports local-unpublished or source-verified published output only." >&2
    return 1
  fi
  if [[ "${OUTPUT_SCOPE:-}" == published ]]; then
    require_verified_exfat_source_bundle || return 1
  fi
  if [[ ! -f locks/exfatprogs-termux.json || -L locks/exfatprogs-termux.json ||
    ! -f src/exfatprogs_fsck.py || -L src/exfatprogs_fsck.py ]]; then
    echo "Error: the exfatprogs lock or adapter path is missing or unsafe." >&2
    return 1
  fi
  local package_sha256
  package_sha256="$(python3 src/exfatprogs_fsck.py package-sha256)" || return 1
  local expected_package="${WORKDIR}/locked-artifacts/sha256/${package_sha256:0:2}/${package_sha256}"
  mkdir -p -- "${WORKDIR}/modules" "${WORKDIR}/signatures" || return 1
  : >"${WORKDIR}/modules/exfatprogs-fsck.zip"
  : >"${WORKDIR}/signatures/exfatprogs-fsck.zip.sig"
  export PIXENEOS_ROM_FAMILY="${ROM_FAMILY}"
  export PIXENEOS_DEVICE_NAME="${DEVICE_NAME}"
  export PIXENEOS_OUTPUT_SCOPE="${OUTPUT_SCOPE}"
  export PIXENEOS_EXFATPROGS_PACKAGE_PATH="${expected_package}"
}

function locked_catalog_requested() {
  [[ "${ADDITIONALS[MICROG]}" == 'true' ||
    "${ADDITIONALS[SHIZUKU]}" == 'true' ||
    "${ADDITIONALS[SNATCHLOCK]:-false}" == 'true' ||
    "${ADDITIONALS[EXFATPROGS_FSCK]}" == 'true' ]]
}

# Resolve and acquire locked catalog inputs before exposing them to the
# patch command. Artifact URLs and versions belong exclusively to the lock.
function prepare_locked_catalog_modules() {
  local args_name="${1}"
  local helper_root="${2}"
  local repository_root module_tool cache_path plan_dir combined_lock profile_path
  local modules_path report_path api_level root_mode module lock
  local -n args_ref="${args_name}"
  local -a lock_paths=() selected_modules=()
  local -a enabled_modules=()

  [[ "${ADDITIONALS[MICROG]}" == true ]] && selected_modules+=(microg)
  [[ "${ADDITIONALS[SHIZUKU]}" == true ]] && selected_modules+=(shizuku)
  [[ "${ADDITIONALS[SNATCHLOCK]:-false}" == true ]] && selected_modules+=(snatchlock)
  [[ "${ADDITIONALS[EXFATPROGS_FSCK]}" == true ]] && selected_modules+=(exfatprogs-fsck)
  ((${#selected_modules[@]})) || return 0

  if [[ ! "${ROM_OTA_API_LEVEL:-}" =~ ^[1-9][0-9]*$ ]]; then
    echo "Error: locked catalog resolution requires the selected source OTA SDK level." >&2
    return 1
  fi
  api_level="${ROM_OTA_API_LEVEL}"
  resolve_root_mode >/dev/null || return 1
  root_mode="${RESOLVED_ROOT_MODE}"
  case "${root_mode}" in
    magisk) root_mode=rooted ;;
    both) root_mode=rootless ;;
  esac

  repository_root="$(git rev-parse --show-toplevel)" || return 1
  module_tool="${helper_root}/module-tool.py"
  if [[ ! -f "${module_tool}" || -L "${module_tool}" ]]; then
    echo "Error: the pinned helper lacks the locked module tool." >&2
    return 1
  fi
  if [[ "${ADDITIONALS[MICROG]}" == true ]]; then
    if [[ "${ROM_FAMILY}" != 'lineageos' ]]; then
      echo "Error: microG is supported only for LineageOS." >&2
      return 1
    fi
    lock="${helper_root}/locks/microg-${VERSION[MICROG]}.json"
    if [[ "${ADDITIONALS[MICROG_SPOOF_PATCH]}" == 'true' ]]; then
      local cert_path
      lock="${helper_root}/locks/microg-${VERSION[MICROG]}-modos.json"
      cert_path="$(_microg_companion_cert_path)" || return 1
      python3 src/microg_spoof_patch.py check-lock "${lock}" "${cert_path}" || return 1
    fi
    if [[ ! -f "${lock}" || -L "${lock}" ]]; then
      echo "Error: pinned helper lacks the reviewed microG lock." >&2
      return 1
    fi
    lock_paths+=("${lock}")
  fi
  if [[ "${ADDITIONALS[SHIZUKU]}" == true ]]; then
    lock="$(shizuku_provider_lock)" || return 1
    lock="${repository_root}/${lock}"
    if [[ "${ROM_FAMILY}" != lineageos && "${ROM_FAMILY}" != grapheneos ]]; then
      echo "Error: Shizuku is unsupported for ROM family ${ROM_FAMILY}." >&2
      return 1
    fi
    lock_paths+=("${lock}")
  fi
  if [[ "${ADDITIONALS[EXFATPROGS_FSCK]}" == true ]]; then
    lock="${repository_root}/locks/exfatprogs-termux.json"
    if [[ "${ROM_FAMILY}" != lineageos || "${DEVICE_NAME:-}" != pdx235 ]]; then
      echo "Error: exfatprogs fsck replacement is supported only for LineageOS pdx235." >&2
      return 1
    fi
    if [[ "${OUTPUT_SCOPE:-}" != local-unpublished && "${OUTPUT_SCOPE:-}" != published ]]; then
      echo "Error: exfatprogs fsck supports local-unpublished or source-verified published output only." >&2
      return 1
    fi
    [[ "${OUTPUT_SCOPE}" != published ]] || require_verified_exfat_source_bundle || return 1
    lock_paths+=("${lock}")
  fi

  if [[ "${ADDITIONALS[SNATCHLOCK]:-false}" == true ]]; then
    enforce_snatchlock_pilot "${OUTPUT_SCOPE:-}" || return 1
    lock_paths+=("${repository_root}/locks/snatchlock-build-47.json")
  fi

  cache_path="${WORKDIR}/locked-artifacts"
  plan_dir="${WORKDIR}/locked-profiles"
  combined_lock="${plan_dir}/selected-modules.json"
  profile_path="${plan_dir}/selected-modules.toml"
  modules_path="${plan_dir}/selected-modules.txt"
  mkdir -p -- "${plan_dir}" || return 1
  for lock in "${lock_paths[@]}"; do
    if [[ ! -f "${lock}" || -L "${lock}" ]] ||
      ! PYTHONDONTWRITEBYTECODE=1 python "${module_tool}" lock verify --lock "${lock}" >/dev/null; then
      echo "Error: a locked module input failed helper lock validation: ${lock}" >&2
      return 1
    fi
  done

  local -a compose_args=(
    --lock-output "${combined_lock}"
    --profile-output "${profile_path}"
    --modules-output "${modules_path}"
    --rom-family "${ROM_FAMILY}"
    --root-mode "${root_mode}"
    --abi arm64-v8a
    --api-level "${api_level}"
    --output-scope "${OUTPUT_SCOPE}"
  )
  for lock in "${lock_paths[@]}"; do compose_args+=(--lock "${lock}"); done
  for module in "${selected_modules[@]}"; do compose_args+=(--selected "${module}"); done
  if ! python3 tools/modules/compose_locked_inputs.py "${compose_args[@]}"; then
    echo "Error: selected locked module inputs could not be composed." >&2
    return 1
  fi

  local -a resolve_args=(resolve --profile "${profile_path}" --lock "${combined_lock}" --format json)
  [[ -z "${ADAPTER_EXTENSION_PATH:-}" ]] || resolve_args+=(--adapter-extension "${ADAPTER_EXTENSION_PATH}")
  if ! PYTHONDONTWRITEBYTECODE=1 python "${module_tool}" "${resolve_args[@]}" >/dev/null; then
    echo "Error: selected locked catalog profile resolution failed." >&2
    return 1
  fi
  mapfile -t enabled_modules <"${modules_path}"
  for module in "${enabled_modules[@]}"; do
    if ! PYTHONDONTWRITEBYTECODE=1 python "${module_tool}" artifacts fetch \
      --lock "${combined_lock}" --cache "${cache_path}" --module "${module}" >/dev/null ||
      ! PYTHONDONTWRITEBYTECODE=1 python "${module_tool}" artifacts verify \
      --lock "${combined_lock}" --cache "${cache_path}" --module "${module}" >/dev/null; then
      echo "Error: locked artifact acquisition or verification failed for ${module}." >&2
      return 1
    fi
  done
  if [[ "${ADDITIONALS[EXFATPROGS_FSCK]}" == true ]]; then
    local package_sha256
    package_sha256="$(python3 src/exfatprogs_fsck.py package-sha256)" || return 1
    local package_path="${cache_path}/sha256/${package_sha256:0:2}/${package_sha256}"
    if ! python3 src/exfatprogs_fsck.py verify-package "${package_path}" >/dev/null; then
      echo "Error: locked exfatprogs package failed extraction or ELF validation." >&2
      return 1
    fi
  fi

  if [[ "${ADDITIONALS[SNATCHLOCK]:-false}" == true ]]; then
    # Catalog-legacy dispatch uses the CLI module paths as presence markers.
    # Only the catalog's verified artifact is read by the adapter.
    mkdir -p -- "${WORKDIR}/modules" "${WORKDIR}/signatures" || return 1
    : >"${WORKDIR}/modules/snatchlock.zip" || return 1
    : >"${WORKDIR}/signatures/snatchlock.zip.sig" || return 1
  fi

  report_path="${OUTPUTS[PATCHED_OTA]}.locked-modules-patch-report.json"
  if [[ "${ADDITIONALS[MICROG]}" == true ]]; then
    report_path="${OUTPUTS[PATCHED_OTA]}.microg-patch-report.json"
  fi
  args_ref+=(
    --module-lock "${combined_lock}"
    --module-profile "${profile_path}"
    --module-cache "${cache_path}"
    --patch-report "${report_path}"
  )
}

# Preserve preparation order and stop before helper argument assembly on failure.
function prepare_enabled_adapters() {
  local my_avbroot_setup="${1}"
  if [[ "${ADDITIONALS[BOOT_ANIMATION]}" == 'true' ]] &&
    ! prepare_boot_animation_module "${my_avbroot_setup}"; then
    return 1
  fi
  if [[ "${ADDITIONALS[DISABLE_SYSTEM_UPDATER]}" == 'true' ]] &&
    ! prepare_disable_system_updater_module "${my_avbroot_setup}"; then
    return 1
  fi
  if [[ "${ADDITIONALS[MICROG_SPOOF_PATCH]}" == 'true' ]] &&
    ! prepare_microg_spoof_patch_module "${my_avbroot_setup}"; then
    return 1
  fi
  if [[ "${ADDITIONALS[SHIZUKU]}" == 'true' ]] &&
    ! prepare_shizuku_module "${my_avbroot_setup}"; then
    return 1
  fi
  if [[ "${ADDITIONALS[FSCK_SYSFS_SEPOLICY]}" == 'true' ]] &&
    ! prepare_fsck_sysfs_sepolicy_module "${my_avbroot_setup}"; then
    return 1
  fi
  if [[ "${ADDITIONALS[MSD]}" == 'true' && "${ROM_FAMILY}" == lineageos &&
    "${DEVICE_NAME:-}" == pdx235 ]] &&
    ! prepare_pdx235_msd_module; then
    return 1
  fi
  if [[ "${ADDITIONALS[EXFATPROGS_FSCK]}" == 'true' ]] &&
    ! prepare_exfatprogs_fsck_module "${my_avbroot_setup}"; then
    return 1
  fi
}
