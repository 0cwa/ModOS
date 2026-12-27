# Module development and fork boundaries

ModOS selects and qualifies features for supported ROMs. The pinned
`0cwa/my-avbroot-setup` helper owns the canonical catalog and resolver. Read
`VERSION[AVBROOT_SETUP]` in `src/declarations.sh` and the helper contract before
working on its source; an older local helper checkout is not authoritative.

The existing helper catalog lives in `lib/modules/manifests/`, with its schema,
loader and migration in `lib/modules/catalog.py`. Two existing manifests are
schema v2; older v1 manifests migrate to the same canonical model. Trust roots,
artifact locks, dependencies and capability declarations belong to that model.
Do not introduce another ModOS catalog format for the same fields.

## Selection policy

[`tools/modules/selection.json`](../tools/modules/selection.json) indexes local
selection policy and names the delivery route, helper identity, configuration,
workflow, health and fingerprint consumers. It is a checked index, not a new
resolver or permission to execute an adapter. The helper catalog remains the
owner of module semantics and artifact trust.

The index also supplies the Bash lookup tables for acquisition, adapter
selection, helper arguments and fingerprint fields. Set positive, unique
positions within each applicable order. `download_order` orders signed ZIPs,
`catalog_order` orders locked requests and `cli_order` orders helper arguments.
A catalog-legacy adapter needs both catalog and CLI positions. Built-in microG
uses only the catalog. Keep these orders independent of JSON record order.

Run `python3 tools/modules/check_selection.py --write` after changing the
index. Commit [mappings.sh](../src/modules/mappings.sh) with the index.
The ordinary checker runs read-only in CI and rejects stale tables. The
builder sources the checked-in arrays without parsing JSON or executing
generated commands. Keep protocol-specific handling, including the pdx235
MSD option and the order of fingerprint serialization, in the consumers.

The current delivery routes are distinct:

- Signed module ZIPs retain their upstream verification and helper CLI path.
- microG uses helper catalog resolution and locked artifact bundles.
- Shizuku and exfatprogs use ModOS schema-v2 catalog manifests, reviewed lock
  records, and `catalog-legacy` adapters. The helper validates the selection
  through its normal catalog, compatibility, lock, and artifact paths; both
  adapters consume payloads through the verified artifact context. Their API
  24 minimums are build/install evidence: Shizuku's comes from the locked
  [v13.6.0 source tag's `minSdk`](https://github.com/RikkaApps/Shizuku/blob/v13.6.0/build.gradle),
  and exfatprogs' from the locked executable's Android ELF note recorded in
  [`locks/exfatprogs-termux-provenance.json`](../locks/exfatprogs-termux-provenance.json).
  Device startup, filesystem behavior, and OTA persistence remain separate
  acceptance checks and stay marked experimental.
- Boot animation, updater removal, the Companion signer patch, and fsck policy use explicitly registered
  `legacy-cli` adapters from a digest-pinned extension staged outside the helper
  source checkout. The local files remain in ModOS.
- AFSR is a locked host executable, not a catalog module ZIP.

Keep local adapter code and ROM/device defaults in ModOS. Add only reusable
mechanisms to the helper. The extension contract is checked in
[`tools/modules/adapter_extension.json`](../tools/modules/adapter_extension.json)
and built by [`build_adapter_extension.py`](../tools/modules/build_adapter_extension.py).
It pins each exact source and manifest digest, rejects modified/untracked inputs,
and writes only to `WORKDIR` outside the helper checkout. The helper's native
`--adapter-extension` and `--release-url` options are covered by the exact
revision in the compatibility contract; the consumer validator checks pristine
source and never rewrites it. Preserve existing legacy CLI argument order and
catalog schema migration.

Register typed module settings and their defaults in [config.sh](../src/modules/config.sh).
[config_schema.sh](../src/config_schema.sh) registers settings in TOML order,
captures caller overrides once and applies declaration defaults.
[config_loader.sh](../src/config_loader.sh) parses the local and scheduled
TOML files. Scheduled builds load these settings and ROM policy without
loading the OTA patching utilities.

Keep device, ROM and publication rules in [rom_profiles.sh](../src/rom_profiles.sh).
Call the same eligibility functions during fingerprinting and preparation.
[inputs.sh](../src/modules/inputs.sh) resolves shared payloads and checked-in
inputs. [fingerprint.sh](../src/modules/fingerprint.sh) computes their digests
and populates the selection fields. [selection_variant.sh](../src/ci/selection_variant.sh)
owns their canonical order and encoding. Compare both manifests and hashes
when moving these boundaries.

Module acquisition, preparation, argument assembly and finished OTA checks
live under `src/modules/`.
[acquisition.sh](../src/modules/acquisition.sh) owns the dependency list,
enablement flags, signed ZIP and helper URLs, and download order. Bootstrap
the locked host tools as a batch before requesting module archives. Magisk
uses its own digest-checked path. The download checks in
[verifier.sh](../src/verifier.sh) establish file presence for signed ZIPs.
The helper checks their signatures. Maintain signed ZIP versions and the
microG release selector in [versions.sh](../src/modules/versions.sh). The
helper revision stays in [declarations.sh](../src/declarations.sh).
Use [prepare.sh](../src/modules/prepare.sh) for adapter staging, locked
catalog inputs and per-module preconditions. Keep acquisition before source
unpacking and local preconditions before argument assembly. Use
[arguments.sh](../src/modules/arguments.sh) for CLI argument assembly.
[diagnostics.sh](../src/modules/diagnostics.sh) runs the helper through
[build_diagnostics.py](../src/build_diagnostics.py). It requests MSD log
checks when MSD is selected and binds the microG report to verified OTA
hashes for LineageOS on pdx235. A failure stops the build before output
inspection and publication. Keep the helper command intact after `--`.
Register finished image checks in [verify.sh](../src/modules/verify.sh).
Use `_module_output_paths` to inspect both rootless and Magisk outputs in
paired builds. Run each check only when its module is selected and return
failure before Custota sidecars are generated if any output fails.
The OTA entry point in [util_functions.sh](../src/util_functions.sh) owns
when these steps run and stops on failure. Keep module-specific branches
inside the sourced files.

When reconciling PixeneOS changes, check the following ModOS files for
functions that moved out of the upstream scripts.

| Build step | ModOS implementation | Focused test |
| --- | --- | --- |
| Helper checkout, virtual environment and locked tool bindings | [helper_environment.sh](../src/helper_environment.sh) | [Helper preflight](../tests/helper_preflight_test.sh) and [tool routing](../tests/executable_tool_routing_test.sh) |
| Root mode, filenames and paired patch arguments | [ota_variants.sh](../src/ota_variants.sh) | [Paired outputs](../tests/root_mode_both_test.sh) |
| Boot target, Magisk evidence and rootless image comparison | [verify_root_outputs.sh](../src/verify_root_outputs.sh) | [Boot image verification](../tests/magisk_output_verification_test.sh) |
| OTA patching orchestration, source guards and helper invocation | [patch_ota.sh](../src/patch_ota.sh) | [Module selection](../tests/module_selection_test.sh) and [GrapheneOS source OTA](../tests/grapheneos_source_ota_test.sh) |
| Release download URLs and Custota variant sidecars | [release_artifacts.sh](../src/release_artifacts.sh) | [Release URL configuration](../tests/release_url_config_test.sh) and [Paired outputs](../tests/root_mode_both_test.sh) |
| OTA provider metadata, digest verification and staged archive retries | [ota_providers.sh](../src/ota_providers.sh) | [Provider acquisition](../tests/provider_acquisition_test.sh) |
| Checked-in locked input validation | [locked_inputs.sh](../src/locked_inputs.sh) | [Verifier](../tests/verifier_test.sh) |
| Shared CI OTA publication validation and release-asset checks | [publish_common.sh](../src/ci/publish_common.sh) | [Publication helper](../tests/publication_helper_test.sh) and [Companion continuity](../tests/companion_continuity_test.py) |
| Release API validation and selection-metadata matching | [release_selection_match.sh](../src/ci/release_selection_match.sh) | [Existing-build preflight](../tests/release_existing_build_test.sh) and [pdx235 preflight](../tests/pdx235_existing_build_preflight_test.sh) |

For a selectable module, update the index and the actual consumers together:
typed configuration, workflow defaults/forwarding, acquisition and preparation,
ROM applicability, helper arguments and output identity. Include payload,
adapter, lock and output-affecting policy identities where relevant. A module's
health coverage must be registered or its absence recorded explicitly; neither
is a claim of device acceptance.

The output identity includes the extension builder, registration index and
locked-profile composer when any extension adapter or catalog module is enabled. This is an intentional fingerprint migration:
the new identity binds registration policy and source digests that were
previously absent from some local-adapter selections.

The consistency check intentionally understands the current explicit shell and
workflow declarations. If those declarations change shape, update the checker
and its mutation tests together. It does not parse arbitrary shell semantics or
replace behavioral policy tests.

## Validation and evidence

Before committing selection changes, run:

```sh
python3 tools/modules/check_selection.py
python3 tests/module_selection_contract_test.py
agent-heavy -- bash tests/module_selection_test.sh
agent-heavy -- bash tests/typed_config_resolver_test.sh
agent-heavy -- bash tests/workflow_contract_test.sh
```

Also run the affected adapter, acquisition, profile and output-verification
checks. For local Flatpak/host tool combinations, set `TMPDIR` to a task scratch
directory visible to both interpreters and host tools. Do not treat a path
translation failure as proof that the relevant test passed.

Record the commit, exact command, input digest, tool identity and concise result
when validation informs a maintained compatibility decision. Retain text
receipts; do not retain copied build trees or transient `/tmp` paths as the only
evidence. Distinguish fixture/host validation, built output and device runtime
acceptance. A module's presence in a catalog proves none of the latter.

## SnatchLock preload pilot

For a local, unpublished LineageOS or GrapheneOS build, enable
`'ADDITIONALS[SNATCHLOCK]' = true` under `[build]` in the local TOML config.
The reusable build workflow exposes the same default-off `snatchlock` input.
The lock pins build 47, its APK signer and digest, and version code 47. The
adapter installs only `/product/app/SnatchLock/SnatchLock.apk`. Users open
SnatchLock and enable Device Admin themselves.

Try the standalone APK and preload on the same test device before relying on
the preload. Compare enrollment, confirm the app can be deactivated, and
measure detection latency, false locks, battery use, and recovery after reboot,
recents removal, force-stop, and APK or OTA updates. A package/path health check
establishes presence. Record device results and review redistribution evidence
before expanding the pilot's output scope.

## Root modules and Android build manifests

Keep the broader catalog direction: explicit adapters for image effects, APKs,
root-framework runtime packages and source-built Android components. Installing
a runtime module and translating it into an offline image change are separate
capabilities. Inspect module archives without running their installers. Declare
unsupported hooks rather than dropping their behavior.

A Repo manifest pins source projects; the configured Android build determines
dependencies and outputs; reviewed integration rules determine what ships.
Reuse bounded source-build recipes where possible, without presenting source
manifest parsing as generic build or integration support.

## avbcompose orientation

Defer avbcompose implementation during this cleanup. Its source/build/installed/
compatibility distinctions and canonical-model ownership remain useful design
references. Its own [roadmap](https://github.com/0cwa/avbcompose/issues/1) and
[schema issue](https://github.com/0cwa/avbcompose/issues/5) remain authoritative;
ModOS does not claim interoperability with an unimplemented contract. Reconsider
a shared composer after concrete consumers establish a reusable interface.

See [upstream maintenance](upstream-maintenance.md) for exact pins, fork seams
and conditions for retiring local changes.

## Local configuration snapshot

Run `python3 tools/modules/export_selection.py` from a reviewed ModOS checkout.
The version 1 JSON snapshot binds the current Git revision to the helper pin,
host tool locks and indexed build switches. Each switch has its accepted TOML
key, requested schema default, delivery route, optional helper ID, profile
hint and declaration version where available. Defaults precede ROM policy.
A null version means no matching declaration. Keep the helper catalog and
locks authoritative for payloads.

Consumers should pin a snapshot, explicitly emit all indexed switches and
compare exported recipes with `check_toml_env` and ROM policy before updating.
The snapshot covers local unpublished recipes only. It grants no permission
to sign, host or publish a selection. The builder still resolves dependencies,
validates artifacts and computes the canonical selection fingerprint.

The additive `recipes` section (version 1) describes local presets for
the two reviewed ROM/device pairs. Device settings and requested defaults
come from committed schedule TOML at the exported revision. The allowed
choices, fixed values, selection prerequisites and warnings are a projection
for local clients. Enabling a scheduled default outside that projection
fails export. Check preset changes against the corresponding builder guards
and device restrictions. A scheduled default is not proof of device acceptance.

Each entry in [selection.json](../tools/modules/selection.json) needs a
`recipe` decision for every supported device. Use `excluded` until the
module has been reviewed for that device. Use `selectable` for a normal
choice or `experimental` for a choice that needs a warning. A `fixed-on`
or `fixed-off` value must match the effective preset and cannot be changed
by the recipe user. Missing decisions, unknown devices and inconsistent
fixed values stop export. These settings control the local recipe UI.
The ROM policy and helper still enforce build and artifact requirements.
