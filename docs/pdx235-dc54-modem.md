# Xperia 10 V modem OTA qualification (XQ-DC54 EU/UK only)

The normal pdx235 OTA remains unchanged. The Dec 18 LineageOS 24.0 nightly has
no modem partition. ModOS's avbroot replacement mechanism cannot add a missing
partition. The qualification tool uses the pinned avbroot payload commands to
add a physical modem partition before the usual avbroot OTA signing stage.
It accepts only the reviewed LineageOS OTA and exact Sony raw image, generates
disposable keys, verifies signatures and the extracted modem, and returns a
receipt. It does not change device feeds. An explicit private artifact path retains
a disposable OTA for offline inspection only.

## Source and partition evidence

- Sony XperiFirm catalog: XQ-DC54 Customized EU/UK, CID 25932957, 68.2.A.3.123.
  The original Sony SIN was reconstructed twice independently. The hashes
  checked by the script identify the exact raw input and official LineageOS ZIP.
- The Sony factory GPT has separate physical modem_a and modem_b partitions
  (408,944,640 bytes each); the stock modem image is 143,503,360 bytes. The
  separate modemst1 and modemst2 partitions are not in the candidate.
- The modem is not identical to the Japanese SOG11 modem from the same
  release number. The Japanese update changes Bluetooth at the same time.
  That does not establish whether XQ-DC54 EU/UK needs the matching Bluetooth
  or other Sony firmware; do not infer a supported modem-only upgrade from
  the packaging test.
- The [LineageOS build model](https://github.com/LineageOS/android_device_sony_pdx235/blob/lineage-24.0/lineage_pdx235.mk)
  is not hardware evidence. Use the factory model/market identification and
  [USB fastboot product](https://docs.sailfishos.org/Support/Help_Articles/Managing_Sailfish_OS/Checklist_for_Sailfish_OS/)
  as a separate read-only cross-check; do not use the ROM's device label.

## Reproduce the packaging qualification

With a reviewed Sony modem image obtained privately from the original Sony
package, the official Dec 18 LineageOS ZIP, and the locked avbroot executable:

```sh
python3 src/ci/qualify_pdx235_dc54_modem.py \
  --avbroot /path/to/avbroot \
  --source-ota /path/to/lineage-24.0-20261218-nightly-pdx235-signed.zip \
  --modem /path/to/modem.img --scratch /path/to/local/scratch
```

This checks the full LineageOS payload using the signing path used by ModOS;
it does not build the ModOS module set. CI exercises payload assembly with
generated images only. No Sony binaries, signed download URLs, test keys or
firmware-bearing artifacts belong in the repository or public Actions runs.

## Before producing an installable OTA

Confirm a specific EU/UK XQ-DC54, its starting firmware/slot state, compatible
Sony radio companions and a same-variant recovery path. Use the encrypted
single-device candidate route with the existing ModOS trust identity and the
normal module set, not a shared pdx235 feed. Verify installation, both slots'
behavior across reboot/failed-update recovery, SIM and eSIM, calls including
IMS/VoLTE where provisioned, cellular data and Bluetooth on real hardware.
A feed used by multiple variants needs a verified hardware-based install
guard. The packaging check alone is not that guard.

## Guarded ModOS qualification

[The guarded signer draft](https://github.com/0cwa/my-avbroot-setup/pull/22) inserts `modem` without changing the existing runtime care-map verification. It passed a real disposable-key build of the published December 11 Magisk OTA. Source and output signatures and runtime care maps verified. Readback matched the exact Sony image and the source Magisk boot configuration. The other changes were limited to boot, system and the two vbmeta images for re-signing. No Bluetooth, DSP, modemst, other identity partitions, or partition table were added.

For an installable test, use the existing build-only repository signing boundary, with the reviewed raw image supplied privately and locked to the exact Sony digest above. Verify the input and final candidate against the public OTA certificate and AVB key of the normal ModOS feed; require an encrypted recipient export. Do not copy release private keys outside that boundary or upload the raw firmware to public CI. The guarded engine's hosted checks must pass before using the repository keys. Select an OTA that meets the device's ordinary timestamp/fingerprint eligibility rather than changing signed metadata to force a reinstall. The regular feed remains unchanged.

The same test passed on the published December 18 Magisk 31.1 OTA (source SHA-256 `25cbaf25732b996567c6fe52b33ad65cbb06b562d8215db566ca21ec7df64577`; disposable output SHA-256 `977b3b8403e6614aae515a3fa8a7678feef7c3314a62544b5e3d1d2b6cd75c85`). Modem was the only new partition. dtbo, odm, product, system_ext, vendor, vendor_boot and vendor_dlkm were byte-identical by verified manifest hashes, and the original Magisk configuration (including preinit `sda47`) read back unchanged. The two published bases have identical embedded OTA certificate and AVB public key. These checks are packaging evidence only; no phone or release-key modem candidate was tested.

## Private build-only wiring

The draft branch `qualify/dc54-eu-modem-ota` adds a manual
`dc54-private-modem` development profile to **Patch and Release LineageOS OTA**.
It does not run from a PR, push, schedule, or the default branch. The dedicated
job requires `release-type=build-only`, `signing-mode=repository`,
`device-id=pdx235`, and an empty transport artifact ID. Other job routes are
disabled when this profile is selected. It always starts from the reviewed
Dec 18 Magisk 31.1 base, not from arbitrary workflow build options.

Before dispatch, configure these in GitHub Actions secrets, not workflow inputs:

- `DC54_MODEM_HTTPS_URL`: a short-lived private, non-redirecting HTTPS URL for
  the reviewed 143,503,360-byte raw Sony modem. The job checks the exact
  SHA-256 before signing. Never upload the raw image as a public artifact.
- `DC54_RECIPIENT_CERT_BASE64`: base64 of the owner's public PEM encryption
  certificate. The private recipient key stays with the owner.

The job uses the usual ModOS signing material in the runner, checks the
public AVB/OTA identities against the published base, uses the exact hosted
qualified guarded signer, verifies the source and final runtime care maps,
reads back the modem and checks unchanged partitions and Magisk
configuration, then exports only an encrypted candidate and its envelope
manifest. No plaintext firmware, plaintext OTA, updater metadata, or
release asset is published. Preserve the normal signed timestamp and check
the phone's normal OTA eligibility before attempting installation. Confirm
XQ-DC54 EU/UK and same-variant recovery before flashing; the LineageOS model
string is not that check.
