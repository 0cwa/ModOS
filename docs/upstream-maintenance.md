# Keeping ModOS close to upstream

ModOS follows [PixeneOS](https://github.com/pixincreate/PixeneOS) for the common
build structure and integrates pinned components from their maintained upstream
projects. Local code should express a ModOS requirement at its owning boundary,
with a clear reason to remove it when upstream provides the same behavior.

## November 10, 2026 upstream sync

The five PixeneOS commits through `7b8a012f8a86f5076bd43ac986ccd00a4e6f0415`
are integrated with AFSR 2.1.0, official avbroot 3.39.0, Custota/tool 6.9,
MSD 2.6, and the immutable Renovate 46.3.13 action. The executable lock and
validator were updated together after verifying the unchanged publisher signer,
archive digests and complete executable layouts. See the
[source reviews and host qualification receipt](evidence/upstream-tools-20261110.json).

The maintained helper already contains its official upstream head `394725b`.
Its existing guarded avbroot 3.37.1 source engine remains in use on paths that
require expected-care-map and AVB authentication checks. Updating the official
host executable does not retire that local verification boundary.

MSD 2.6 adds a MediaProvider FUSE permission, but retains the same USB HAL lookup
and unsupported `su` fallback. The production fallback guard and the disabled
pdx235 selection therefore remain necessary. Host and synthetic tests do not
establish physical-device compatibility.

## December 23, 2026 host-tool sync candidate

PixeneOS main `27266e8e1fcf3e162d9695d32095df9db00ba69f` adds
AFSR 2.2.0, avbroot 3.41.1 and Custota-tool 6.13, which are now proposed
as exact authenticated host locks. The publisher's P-521 rotation was
verified against the existing Ed25519 key; each archive remains bound
to its actual signer. The guarded source-built engine remains unchanged.
The consumer module sync candidate uses Custota app 6.13, MSD 2.9 and
BCR 3.12 with helper commit `5c03d0e1d9a599546b5957a89baf99e120ea5d68`.
Actual detached signatures were verified after authenticating the key
rotation. MSD v2.9's signed source commit `83633f893455ee6cad518c849d2cf147ade5b11d`
contains a byte-identical sepatch.rs to v2.6; applying the existing patch
produced the exact same reviewed patched-source hash. Cargo.lock is
updated to match v2.9. The optional pdx235 MSD schedule remains disabled;
the new source-built tool needs hosted qualification and physical-device
acceptance. The Xperia modem build-only branch is
intentionally independent of this candidate.

## December 26 microG security update candidate

The official microG v0.3.19.252432 release reports critical/high-severity security fixes. PixeneOS main `27266e8e1fcf3e162d9695d32095df9db00ba69f` currently uses upstream helper pin `79bc53b7ef168ecc40c26435f312aee7f5498146` and does not select microG; this is a reviewed ModOS-specific security maintenance exception, not authorization for unrelated upstream lead. Start from the exact previous helper 5c03d0e, preserving locked adapters, permission policy and the scheduled pdx235 Companion signer. The merged, GitHub-verified helper cb1e3eec40aff7ab8c37ad72b721dd870b70c5cd has the identical tested tree `405ff39f192c3d6a7bb48a3e37c8cc8657fcbb4f` and pins both official APKs and leaves the owner-signed Companion artifact exactly unchanged. The helper's official APK identity verification passed in run 51972615123. Original consumer runs 51972762332 (existing scheduled Companion signer) and 51972857106 (standard official Companion) both passed paired disposable OTA qualification on Pixel and Xperia with Nightzuku; the immutable merged helper pin and latest main now receive a fresh paired qualification. This GmsCore update does not claim that all 0.3.19 Companion security changes reach scheduled Xperia builds: the owner-signed Companion is still the older artifact, intentionally preserving signer continuity. Separate source-build qualification run 51972996864 verified 0.3.19 Companion compilation with a disposable signer; a new APK signed by the existing owner Companion key and separately reviewed lock are still needed. No physical runtime claim or production-key changes. 

## Current boundaries

| Boundary | Local requirement | Path toward a smaller fork |
| --- | --- | --- |
| ROM profiles and release entry points | Device selection, publisher trust, signing and publication policy for GrapheneOS and LineageOS. | Keep the shared build workflow and typed profile configuration; consume upstream build fixes there instead of copying the pipeline per ROM. |
| Native helper options and extension | Custota metadata needs the release URL; ModOS needs explicit hash-bound external adapter registration. | Keep the additive options pinned and tested. Consider each generic helper change for upstream separately; preserve the consumer boundary until an equivalent interface is reviewed. |
| Build diagnostics | Distinguish source-OTA warnings from output verification, and reject MSD's emulator/debug HAL fallback on production inputs. | Keep reporting in the consumer. The pdx235 route supplies an exact source-built domain option; retain the fallback guard and scheduled hold until device behavior is qualified. |
| Local image adapters | Optional ModOS additions such as boot animation, updater removal, Shizuku and exFAT support. | Use the helper's module API; contribute generally useful extensions upstream rather than maintaining another patch engine. |
| Guarded avbroot source engine | Signed AVB-header enforcement and expected care-map verification. | Retain the measured checks until an upstream release satisfies those same authentication and map invariants. |
| Vendored sepatch closure | A read-only query checks the exact allow bit after policy serialization. | Replace the local delta when upstream supplies equivalent read-only validation. Retain source provenance and licenses while it is vendored. |

The previous native contract pinned helper
`f99728a69212f7408974e05bdd30c6adb809ec74`, which updated the official microG release on top of
`2e342a96f2d7dcc0e7ec805392555974797dbfc7` without changing the existing optional Companion signer or native adapters. These changes descend from the repaired helper commit `b553f46a9b94fff3960617830b6072b0f8b054b5`. The intervening
helper changes add the extension interface, native release URL, source-byte
loading hardening, and structured locked-adapter results; legacy module argument
order and default update-info behavior remain covered by helper tests. The helper
comparison is documented against immutable upstream base
`394725b276a585bc93443dd49438b5ad3ae93588` in the helper's dated
[`upstream-maintenance.md`](https://github.com/0cwa/my-avbroot-setup/blob/21b8318ab43908dbc6d9c797cffabf99a86f9d5b/docs/upstream-maintenance.md);
ModOS does not duplicate its delta-report script.

Production and the explicit care-map development profiles use one
[compatibility manifest](../tools/compat/avbroot_setup_compat.json), so a helper
update cannot leave a duplicate development manifest behind. Development still
requires its existing device and unpublished-output scope, and refuses missing,
uncommitted or modified manifest bytes.

The [native helper validator](../tools/compat/avbroot_setup_compat.py) checks the
effective repository origin, exact revision, `patch.py` blob hash, current source
bytes, and a clean checkout including ignored files. It does not edit helper
source. `patch.py --help` must expose both native options before OTA patching.
ModOS keeps the Python environment in `WORKDIR/venvs/my-avbroot-setup` and sets
`PYTHONDONTWRITEBYTECODE=1` on helper invocations so repeated setup does not
dirty the pinned source checkout. The validator still rejects all untracked or
ignored helper files; generated runtime state belongs outside that checkout.

## Updating dependencies

1. Compare the upstream change with the local requirement it might replace.
   Review the actual source or release artifacts; a higher version is not proof
   that a local compatibility or authentication check is obsolete.
2. Update the immutable helper contract and consumer pin together. Keep the
   explicit pdx235 rootless helper qualification, executable locks, signer
   bindings and module locks coherent with the selected inputs.
3. Remove a local workaround when the replacement is qualified. Avoid keeping
   both implementations or creating another copied manifest for an identical
   contract.
4. Include any new output-affecting local policy or adapter in the build
   selection identity. A cached successful artifact must not conceal a changed
   compatibility rule.
5. Exercise behavior at the owning boundary: compatibility refusal and
   idempotence, source authentication, output verification, or publication
   refusal. Prefer those checks over repeated pin inventories and source-text
   assertions across unrelated tests.
6. Record what was validated and what still needs a device. Update current
   documentation without rewriting dated evidence as if later fixes were
   already present in an earlier build.

## MSD qualification remains a device task

A source-policy mapping can identify a candidate USB gadget HAL domain. It does
not establish the running process domain or demonstrate that MSD can coordinate
with the HAL on a physical device. Qualification needs the actual process label,
policy evidence and functional MSD behavior on the supported ROM/device pair.
Do not replace a missing `hal_usb_gadget_impl` with `su`, another guessed domain,
or a broad type attribute merely to obtain a passing build.

MSD acquisition and the signed runtime payload remain upstream responsibilities.
ModOS keeps a bounded source patch for the observed pdx235 `vendor_hal_usb_qti`
domain, verifies its compiled-policy changes and rejects the debug fallback.
That does not certify MSD behavior on the phone. Source AVB warnings, final
output verification and hardware acceptance remain separate results.

See [executable-tool trust](executable-tool-trust.md),
[care-map acceptance](pdx235-care-map-integration.md),
[remaining work](remaining-work.md), and the
[sepatch delta](../src/exfatprogs_sepolicy/vendor/sepatch/MODOS_PATCH.md)
for the existing evidence and the checks that a future upstream replacement
must preserve.

## Fork drift reports

Open the **Fork drift (advisory)** run summary on a pull request. The workflow
checks out the base revision, reads proposed files as Git objects and skips
a stale PR head. A report first becomes available once the generator is on
the target branch. The comparison starts at the common ancestor so changes
made only on the target branch don't count against the PR. Both sides use
the same [reviewed PixeneOS revision](../tools/compat/pixeneos.json).
A rename appears as removal and addition. Area labels are path-based hints.
The first 80 paths are shown, with shared changes first.

Every Monday at 06:27 UTC, or on manual dispatch, the workflow compares
PixeneOS main with the reviewed revision. Inspect paths changed on both sides
first. Version hints cover recognized declarations and the AFSR and avbroot
locks. Check action revisions, helper compatibility, publisher identity and
output evidence separately. The workflow has read-only access and writes
only to its run summary.

To reproduce locally, use a trusted ModOS checkout with complete history.
The generator reads the baseline from that checkout even for historical
comparisons. Fetch PixeneOS once if the required Git objects are missing.

```sh
git fetch --no-tags https://github.com/pixincreate/PixeneOS.git refs/heads/main
python3 tools/compat/fork_drift.py --latest FETCH_HEAD
python3 tools/compat/fork_drift.py --base 581c6bc^ --head 581c6bc
```

A missing object or rewritten upstream history produces an unknown result
and a failed report. Investigate before updating the pin. After reviewing
every incoming change, record what was adopted, retained or deferred and
why, then update the revision and evidence link together. Never advance the
pin just to clear the report.
