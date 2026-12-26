# Private pdx235 device observations

Once the verified rootless or Magisk output has been installed through your
reviewed device procedure, capture observations promptly after first boot.
The collector requires an already authorized ADB connection. It makes no
root, authorization, slot, flashing, account, or publication changes.

From the repository root, with a new local destination directory:

```sh
mkdir -p work/device-evidence
python3 src/device/collect_pdx235_evidence.py \
  --serial YOUR_DEVICE_SERIAL \
  --output work/device-evidence/rootless-first-boot \
  --artifact /path/to/verified-rootless.zip \
  --microg-state
```

Omit `--microg-state` for the initial microG-off run. Use `--root-state` for
Magisk package and ADB-shell identity observations; the collector deliberately
does not invoke `su` or complete manager setup. If ADB has only one connected
device, `--serial` is optional. Repeat with a fresh destination after each
required reboot and the Custota OTA cycle, using the artifact relevant to that
boot. Record the actual installation and boot-to-artifact association separately;
an artifact digest in the receipt does not prove which firmware booted.

The private directory contains a JSON receipt and each command's stdout,
stderr, timestamp, and result. It records runtime properties (including the
partition fingerprints and `ro.boot` AVB/verity/slot properties), boot IDs,
uptime, slot success when `bootctl` is accessible, snapshot/snapuserd state,
update-engine state, mounts, device-mapper observations, and recent system/kernel
logs. Optional package dumps expose installed microG or Magisk permissions
and package state. Missing tools and permission failures are recorded as
unavailable. Device/system logs can contain personal information; review these
local files before sharing any extracts.

This is an evidence collector, not an acceptance verdict. Compare the runtime
fingerprints against the verified output's care-map property IDs; check effective
verity and the supported snapuserd or block-read verification path. A successful
slot alone does not establish verification, and absent log lines do not establish
that verification was skipped. Boot IDs at the start and end must match to
interpret the capture as one boot; rebooted captures require a fresh collection.
The logs are limited to the most recent 20,000 entries.

Physical acceptance still requires the observed rootless/Magisk behavior,
Magisk setup, explicit Shell authorization and `su -c id` after reboot when applicable, microG self-check and
restricted spoofing, account/push/location checks, and OTA persistence. Follow
[pdx235 acceptance](pdx235-care-map-integration.md) and record these human/device
results alongside the private receipt. Disposable-key fixture OTAs establish
artifact verification and are not upgrade candidates for an existing installation.

For Magisk v31.1, follow the [root setup procedure](../README.md#using-root):
install the matching official manager as a normal user app, finish any requested
runtime environment repair and reboot, then grant **Shell** (`com.android.shell`, UID 2000)
through **Superuser → + / Grant Superuser** before running `adb shell su -c id`
yourself. The [v31.1 release](https://github.com/topjohnwu/Magisk/releases/tag/v31.1)
removes automatic manager installation and reactive root prompts. Record the
manager's installed version, the `uid=0(root)` observation, and whether root
persists after another reboot and the Custota OTA cycle. The collector and audit
do not perform these authorization or root operations. A request for a full
reinstall/reflash requires checking the version and preinit configuration and
rebuilding the signed OTA; do not use the app's direct or inactive-slot install.

The explicit LineageOS workflow now supports `development-profile=care-map-pdx235`,
`release-type=build-only` and `signing-mode=repository` to retain the configured
repository signing identity. Optional `export-device-candidate` with a public
recipient certificate produces an authenticated encrypted private handoff; it
keeps that candidate workflow build-only; it does not itself publish. The
separate production policy now permits verified official LineageOS 24.0
pdx235 nightlies. The actual repository-key workflow, exact encrypted
transport/decryption and independent local candidate verification have passed;
[the review receipt](evidence/pdx235-20261012.json) records their identities.
Physical acceptance and enrolled-key matching remain pending. Confirm that the
public AVB key and OTA certificate match the installation's required identity, then follow the reviewed
installation/OTA procedure and collect these observations. The workflow path
makes stable candidates possible; it does not prove which firmware booted.


## Modular read-only installed-module health audit

The script `src/device/check_pdx235_modules.py` combines **one file per
module** from `src/device/modos_health/checks/`, plus common Android
boot/security observations. Modules are selected from the checked-in
`.github/schedules/lineageos-pdx235.toml`: a disabled module gets
`NOT_TESTED`, not a fabricated failure. The check runner does not invoke
module installers or third-party scripts.

Use an already authorized ADB connection with the device running. From the
repository root, choose a fresh destination directory whose parent exists:

```sh
mkdir -p work/device-evidence
python3 src/device/check_pdx235_modules.py \
  --output work/device-evidence/modules-rootless
```

If ADB has multiple connected devices, add `--serial SERIAL`. On a Magisk
installation, choose `--root-mode magisk` (no `su` is invoked). To audit an
alternative reviewed build selection, pass `--config path/to/schedule.toml`.
The default is the current checked-in pdx235 scheduled profile.

The runner creates `report.json` and `summary.txt` with private file
permissions, prints the summary, and exits nonzero when an automatic check
reports a definite `FAIL`. `WARNING` means a probe cannot establish the
condition, while `NOT_TESTED` identifies deliberate manual checks or
disabled components. The full output contains only selected static condition
summaries, not account contents, full logcat, signing material, private keys,
full package dumps, or raw privilege XML.

Module ownership:

| Check file | Automated checks | Deliberately manual or build-time |
| --- | --- | --- |
| `android.py` | Completed boot, enforcing SELinux, device, locked/yellow boot, boot slot | Snapshot/verity runtime evidence |
| `microg.py` | Services/Companion present, product DUMP explicit deny | Self-check, spoofing restriction, push/account/location |
| `custota.py` | Custota package present | Actual XQ-DC72 feed/OTA update/reboot |
| `bcr.py` | BCR package present | Recording and permission behavior |
| `msd.py` | MSD binary present | Daemon and SELinux behavior |
| `alterinstaller.py` | Init-time APK payload present | Boot-time package adjustments |
| `oemunlockonboot.py` | Init-time APK payload present | Init behavior; does not touch bootloader |
| `afsr.py` | None (build-time repacker) | Signatures/filesystem checked in build CI |
| `boot_animation.py` | Product animation file present | On-screen animation |
| `stock_updater.py` | Stock updater absent when disabled | Custota update itself |
| `magisk.py` | None; included only in the `magisk` runtime mode | Matching manager installation, setup, v31.1 Shell authorization, runtime root and OTA persistence |

The October 17 microG `DUMP` privileged-permission regression is explicitly
checked using the installed product XML. Absence of the deny, a conflicting
grant, or malformed XML is reported as `FAIL`; inability to read the file
is `WARNING`. Package installation, XML correctness and a successful slot
are **not** proof of module functionality, dm-verity/care-map semantics,
Android version acceptance or OTA persistence. Continue using the separate
collector for privileged runtime evidence when needed, and review any collected
device logs before sharing.


## Radio isolation baseline (opt-in)

The Xperia device configuration selects Qualcomm SMMU support and Sony/Qualcomm vendor SELinux policy. The upstream [kernel configuration](https://github.com/LineageOS/android_kernel_sony_sm6375/blob/lineage-24.0/arch/arm64/configs/vendor/holi-qgki_defconfig), [board configuration](https://github.com/LineageOS/android_device_sony_sm6375-common/blob/lineage-24.0/BoardConfigCommon.mk), and [HAL manifest](https://github.com/LineageOS/android_device_sony_sm6375-common/blob/lineage-24.0/manifest.xml) establish source intent, not the effective hardware topology on the signed OTA. The OTA patcher cannot independently change proprietary firmware memory protection guarantees.

Use the existing modular audit with `--radio-baseline` over an already authorized USB ADB connection, with wireless debugging disabled. Keep the output private. It records only whether an IOMMU inventory is visible, not names, locations, raw diagnostics or radio traffic. Inconclusive results stay warnings; a nonempty listing is **not** evidence that the radio is isolated. The existing enforcing and same-boot checks remain independent. Record exact installed signed-OTA identity and runtime/firmware version separately with the documented evidence process.

Next qualification steps, kept separate from release changes:

1. Compare exact authenticated Lineage source OTA and ModOS outputs for relevant boot/vendor/ODM artifacts and effective compiled SELinux policy. Establish which component owns each isolation boundary; use AOSP policy compatibility and neverallow checks. Require absence of newly permissive domains and unnecessary new privileges. Do not infer the effective policy from one source file or a successful boot.
2. Review kernel configuration and hardware-enforced DMA and shared-memory ownership against source pinned to the exact device build. Classify modem, Wi-Fi, Bluetooth and remote processors separately; do not claim independent isolation where the necessary implementation or firmware evidence is unavailable.
3. Prepare one narrowly scoped hardening change at a time (e.g. restriction of unnecessary diagnostic functionality after dependency review). Use an isolated build-only candidate, enforcing SELinux, AVB verification, normal functional tests with cellular/IMS, SIM/eSIM, Wi-Fi, Bluetooth, suspend, cold boot, and the next OTA. Preserve documented recovery paths. No generic IOMMU switch or wholesale vendor policy rewrite.
4. Qualify rootless and Magisk outputs independently; keep Pixel/GrapheneOS unchanged. Do not promote based only on host-side tests or on the baseline inventory.

No new policy, firmware or kernel changes are enabled by this audit.

## Source-built production variant qualification

The modular audit now reports build type and debuggability from read-only runtime
properties. A matching `user` and non-debuggable report is a property observation,
not proof of a genuine source-built production variant. Development builds are
warnings rather than failures because the current upstream Lineage source OTA is
a development variant. Do not change properties in the OTA to simulate a user build.

For a production variant, use the device's [Lineage product definition](https://github.com/LineageOS/android_device_sony_pdx235/blob/0559de69466e1e9af69b121985f592c4f4609283/AndroidProducts.mk)
and Android's [build variant documentation](https://source.android.com/docs/setup/build/building).
Pin the exact upstream build manifest, vendor inputs, toolchain and source changes.
Keep the development and user build outputs separately identified and compare their
compiled policies and enabled components. Validate AVB, OTA signer continuity and
ordinary functionality before any publication. No source build has been qualified here.

The existing [MSD final-output policy verifier](../src/ci/qualify_pdx235_msd_output_policy.py)
provides the partition extraction and precompiled policy hash-sidecar check pattern.
For radio qualification, use it as an extraction reference and compare source and
rootless/Magisk candidates separately, requiring independently authenticated source
and verified output identities before interpreting differences. Android init can
compile policy from partition CIL when precompiled hash sidecars do not match;
see [AOSP policy building](https://source.android.com/docs/security/features/selinux/build).
Do not treat matching precompiled hashes alone as runtime policy evidence; perform
normal source policy compatibility checks, no newly permissive domains, and
functional device qualification before a separately reviewed policy change.

[RestlessOS](https://github.com/RestlessOS/RestlessOS) explicitly describes the
low-level GrapheneOS USB protection as Pixel-specific. Xperia's QTI USB port and
USB gadget services are separate; an existing USB settings toggle alone does not
establish controller-level data isolation. Test lock/unlock, reconnect, charging,
known permitted data sessions, and no data while restricted on a physical candidate.
No device controls are changed by this audit.
