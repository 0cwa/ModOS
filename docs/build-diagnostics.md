# Build diagnostics and MSD qualification

A completed build and successful final OTA verification do not mean that the
build log is warning-free, or that every module works on a physical device.
ModOS keeps source authentication, final-output verification, diagnostic
review, and device acceptance separate.

## What the build reports

The common build path runs the pinned helper through
[`src/build_diagnostics.py`](../src/build_diagnostics.py). It streams the helper
log unchanged and writes a bounded JSON diagnostic report and Markdown summary.
Actions retains these reports even when the helper or diagnostic guard fails.
Local builds write them under `WORKDIR/diagnostics` by default. Full command
lines, signing material, and full logs are not copied into the reports.

| Observation | Behavior |
| --- | --- |
| Original source OTA uses public AOSP AVB keys or insecure vbmeta flags | Keep the warning visible in the source section; require the existing source-authentication checks to pass. |
| A finished OTA emits an AVB test-key or insecure-flags warning | Fail the build before downstream publication. |
| The same AVB warning cannot be assigned to a known verification phase | Fail rather than assume it belongs to the source. |
| MSD uses its fake-HAL / `su` debug fallback | Fail, including when the helper exits successfully. |
| Selected MSD has no observed compiled-policy injection, or uses the direct-CIL fallback | Fail until that alternate policy path is independently qualified. |
| Another warning appears | Record it with its phase; do not describe the run as warning-free. |
| A requested source/output verification phase is absent or incomplete | Fail diagnostic coverage and require review of the pinned helper's logging contract. |
| The helper returns a failure | Preserve that failure; a diagnostic summary cannot override it. |

The runner recognizes the pinned helper's `Verifying OTA:` markers and uses
avbroot's `INFO OK!` line to delimit their log scope. It compares the explicit
source and output paths, including both outputs in a paired build. Those log
markers are **not cryptographic evidence**. The helper still owns OTA signature,
payload, partition, AVB, recovery-certificate and care-map verification. The
guarded Lineage verifier also checks structured output AVB-header flags.

The guard's source digest is included in the common build-selection identity.
An earlier selection therefore cannot satisfy the existing-release preflight
after diagnostic policy changes. The signed MSD archive and helper revision
remain authenticated, pinned upstream inputs. For pdx235, ModOS separately
builds the reviewed policy tool from pinned MSD source; the signed runtime
payload is unchanged.
Local outputs are not reused solely because their files exist: move an earlier
output aside before retrying a build. This also prevents an output left by a
failed diagnostic guard from bypassing that guard on a second invocation.

## November 7, 2026 findings

The reviewed jobs establish the following historical observations:

| Job | Observed result |
| --- | --- |
| [GrapheneOS shiba production](https://github.com/0cwa/ModOS/actions/runs/42343970899/job/128317606949) | Both outputs completed verification and publication, with no comparable AVB or MSD fallback warnings found. |
| [LineageOS pdx235 production, attempt 2](https://github.com/0cwa/ModOS/actions/runs/42343102365/job/128318424426) | Source AVB warnings and the MSD debug fallback occurred. Both finished outputs completed verification without those AVB warnings and were published. |
| [Pre-integration LineageOS comparison](https://github.com/0cwa/ModOS/actions/runs/42341997718/job/128311600319) | The same source AVB warnings and MSD fallback were already present. |

In the Lineage production job, source verification reports the test keys for
`vbmeta` and `vbmeta_system`, plus `vbmeta` flags `0x3`, at approximately
06:02:20 UTC. The MSD fallback occurs at 06:04:23 UTC. Final rootless verification
ends at 06:09:05 UTC and Magisk at 06:10:00 UTC. The earlier fallback occurred
at 05:22:53 UTC. These observations establish the distinction between source
and output warnings; they do not establish correct on-device MSD behavior.

The Lineage source ZIP's independently checked publisher certificate is a
different trust boundary from its embedded AVB test keys. ModOS neither edits
the original OTA to hide its warnings nor weakens the source verifier. Both
Lineage output plans already request `--clear-vbmeta-flags`; final verification
continues to check the configured ModOS signing identity.

## MSD on pdx235

[MSD v2.6's policy code](https://github.com/chenxiaolong/MSD/blob/v2.6/msd-tool/src/sepatch.rs)
substitutes the `su` type if `hal_usb_gadget_impl` is missing. Its own comment
describes an emulator fake HAL. The substituted target receives the daemon's
process-inspection and signal rules. That is unsuitable as an implicit
physical-device compatibility decision.

MSD remains disabled in the scheduled pdx235 TOML preset and defaults off in the
manual LineageOS workflow. An explicit pdx235 selection uses the separately
built tool with `--gadget-domain vendor_hal_usb_qti`, requires the helper's
compiled ODM policy input, and keeps the original signed runtime payload.
GrapheneOS shiba retains the ordinary upstream module route. The device health
check can report the observed gadget process label, but export/unexport,
pause/resume, USB recovery, and SELinux AVC behavior still require device tests.

The phone's running Qualcomm AIDL gadget service was observed in
`vendor_hal_usb_qti`, and the copied ODM compiled policy declares that type as a
`hal_usb_gadget_server`. The test tool accepts that exact type and the stock
`hal_usb_gadget_impl` type; it rejects all other choices, including `su` and
`shell`. This is policy evidence for a test candidate, not proof that MSD
functions with the live gadget HAL.

### Collect the missing observations

Use the existing read-only audit against an already authorized pdx235. To audit
an installed build that includes MSD, pass a build-selection TOML with
`ADDITIONALS[MSD] = true`, even though the current scheduled preset disables it:

```sh
python3 src/device/check_pdx235_modules.py \
  --config /path/to/installed-build-selection.toml \
  --root-mode rootless \
  --output /path/to/new-private-audit-directory
```

The MSD check observes the gadget init-service state and only the matching USB
gadget process labels from a bounded process query. It does not start the
daemon, invoke `su`, collect full logs, or treat process presence as successful
MSD operation. Missing, ambiguous or inaccessible observations remain explicit.
See [device evidence](pdx235-device-evidence.md) for the broader audit boundary.

Before enabling scheduled MSD for pdx235, test export/unexport, HAL pause/resume,
USB recovery and reconnect, reboot persistence, and relevant SELinux AVCs on the
device. Validate each supported root variant before describing it as working.

Successful CI establishes only the checks it actually exercised. Physical MSD
acceptance remains pending until these observations exist.
