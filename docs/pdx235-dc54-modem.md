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
Sony radio companions and a same-variant recovery path. Use the explicit single-device
CI artifact route with the existing ModOS trust identity and the
normal module set, not a shared pdx235 feed. Verify installation, both slots'
behavior across reboot/failed-update recovery, SIM and eSIM, calls including
IMS/VoLTE where provisioned, cellular data and Bluetooth on real hardware.
A feed used by multiple variants needs a verified hardware-based install
guard. The packaging check alone is not that guard.

## Guarded ModOS qualification

[The guarded signer draft](https://github.com/0cwa/my-avbroot-setup/pull/22) inserts `modem` without changing the existing runtime care-map verification. It passed a real disposable-key build of the published December 11 Magisk OTA. Source and output signatures and runtime care maps verified. Readback matched the exact Sony image and the source Magisk boot configuration. The other changes were limited to boot, system and the two vbmeta images for re-signing. No Bluetooth, DSP, modemst, other identity partitions, or partition table were added.

For an installable test, use the existing build-only repository signing boundary, with the reviewed raw image supplied privately and locked to the exact Sony digest above. Verify the input and final candidate against the public OTA certificate and AVB key of the normal ModOS feed; deliver the result only in an encrypted recipient-bound bundle. Do not copy release private keys outside that boundary or upload the raw firmware to public CI. The guarded engine's hosted checks must pass before using the repository keys. Select an OTA that meets the device's ordinary timestamp/fingerprint eligibility rather than changing signed metadata to force a reinstall. The regular feed remains unchanged.

The same test passed on the published December 18 Magisk 31.1 OTA (source SHA-256 `25cbaf25732b996567c6fe52b33ad65cbb06b562d8215db566ca21ec7df64577`; disposable output SHA-256 `977b3b8403e6614aae515a3fa8a7678feef7c3314a62544b5e3d1d2b6cd75c85`). Modem was the only new partition. dtbo, odm, product, system_ext, vendor, vendor_boot and vendor_dlkm were byte-identical by verified manifest hashes, and the original Magisk configuration (including preinit `sda47`) read back unchanged. The two published bases have identical embedded OTA certificate and AVB public key. These checks are packaging evidence only; no phone or release-key modem candidate was tested.

## Encrypted offline Custota candidate

The candidate uses the microG 0.3.19 refresh of the published 20261225 stock-exFAT Nightzuku + Magisk 31.1 OTA
ending in `0fc844a.zip` (byte-identical replacement for the superseded `9f5f725.zip`; SHA-256 `83db145e51e0438bff8b8aac13537d8fddee6cc7c4ccb1876ecc7c56feea16a9`).
The signed payload retains the source OTA's normal eligibility metadata and
adds only the modem partition. It does not update a shared feed.

Configure the existing secret `DC54_MODEM_HTTPS_URL`. The output is a
single AES-256-GCM encrypted CMS container. The **public** delivery
certificate is pinned in `trust/dc54-offline-recipient.pem`; its separate
one-time private decryption key belongs only to the recipient and must
never be committed or stored as a workflow secret. This is not a new
OTA signing identity. No plaintext firmware, keys, or metadata are
published as artifacts or releases.

The encrypted archive contains the signed OTA, matching verified csig,
local-relative `XQ-DC72.json`, and the verification receipt. The shared
ROM codename is not the factory device model.

This workflow still requires manual dispatch of **Patch and Release
LineageOS OTA** on `qualify/dc54-eu-modem-ota`, with
`development-profile=dc54-modem-artifact`, `release-type=build-only`,
`signing-mode=repository`, `device-id=pdx235`, and empty transport
artifact ID. It fails before signing if the pinned public certificate is
missing, expired, or differs from the intended recipient.

After download, compare the encrypted file hash with `SHA256SUMS`, then
decrypt the bundle with the privately retained delivery key and OpenSSL.
Only accept successful authenticated decryption. Extract the bundle into
a local directory for Custota. Confirm the physical XQ-DC54 EU/UK and
same-variant recovery path first; OTA signatures and packaging checks do
not establish radio compatibility. Do not install on XQ-DC72 or force an
unsupported reinstall.
