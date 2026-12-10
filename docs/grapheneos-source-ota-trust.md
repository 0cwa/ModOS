# GrapheneOS source OTA verification

GrapheneOS builds that select locked catalog modules such as Shizuku need the
target SDK of the selected OTA. The release endpoint supplies a build ID. ModOS
stages the selected ZIP in a private directory, then runs the pinned avbroot
3.39.0 with both reviewed upstream signing inputs. It reads `sdk_level` from
`DeviceState` in `OtaMetadata.postcondition` only after verification succeeds.
The signed postcondition must identify the selected device and incremental
build. ModOS requires `META-INF/com/android/metadata.pb`, which avbroot prefers
when both the protobuf and legacy text metadata are present.
See the [OTA metadata schema](https://github.com/GrapheneOS/platform_build/blob/2026111800/tools/releasetools/ota_metadata.proto)
and [avbroot 3.39.0’s reader](https://github.com/chenxiaolong/avbroot/blob/v3.39.0/avbroot/src/format/ota.rs#L911-L960).

ModOS checks the SHA-256 of the staged file after inspection and immediately
before handing it to the pinned patch helper. The helper receives that staged
file and the same reviewed signing inputs for its existing source verification.
The download cache can be refreshed independently of an active build. The
helper still verifies the signed outputs. GrapheneOS catalog builds currently
have reviewed pins for Pixel 8 (`shiba`). A catalog build for another GrapheneOS
device fails until the device has reviewed pins. LineageOS uses its existing
provider policy.

The builder validates the device's reviewed pins before acquisition and checks
them again at patch time. The scheduled and default single-device `shiba`
workflows enable Shizuku. The multi-device workflow treats Shizuku as an
explicit opt-in and checks every target before starting the matrix.

## Pixel 8 signing inputs

The files in [`trust/grapheneos/shiba`](../trust/grapheneos/shiba) were obtained
from the GrapheneOS factory archive `shiba-install-2026111800.zip`, SHA-256
`c4433d5960bfcfae67b5bebb5e820200509a54d050487e837dba6b77fd465201`. The
[GrapheneOS CLI install guide](https://grapheneos.org/install/cli#obtaining-factory-images)
publishes the trusted SSH key for `contact@grapheneos.org` and its fingerprint,
`SHA256:AhgHif0mei+9aNyKLfMZBh2yptHdw/aN7Tlh/j2eFwM`. The key also matched
GrapheneOS’s [release-server source](https://github.com/GrapheneOS/releases.grapheneos.org/blob/main/static/allowed_signers).
The [factory archive](https://releases.grapheneos.org/shiba-install-2026111800.zip)
verified under the `factory images` namespace using its
[detached SSH signature](https://releases.grapheneos.org/shiba-install-2026111800.zip.sig).

- `avb-public-key.bin` is the archive member `shiba-install-2026111800/avb_pkmd.bin`.
  Its SHA-256 is `cd7479653aa88208f9f03034810ef9b7b0af8a9d41e2000e458ac403a2acb233`,
  the [published Pixel 8 verified boot fingerprint](https://grapheneos.org/install/cli#verified-boot-key-hash).
- `ota.x509.pem` is `keys/releasekey.x509.pem` from
  `system/etc/security/otacerts.zip` in the factory archive’s `vendor_boot.img`
  ramdisk (index 0). The DER certificate’s SHA-256 is
  `889ace9a4c87838fed9040f92ceac848c3f044a7cde8cee5a73dca911ed11dbf`.

To reproduce the extraction, verify the archive first with `ssh-keygen -Y
verify` as in the CLI guide. Run `avbroot boot unpack` on `vendor_boot.img`,
then `avbroot cpio unpack` on `ramdisk.img.0`. Read the certificate with
`unzip -p <ramdisk-tree>/system/etc/security/otacerts.zip keys/releasekey.x509.pem`.
Compare the AVB key with `sha256sum` and the certificate with
`openssl x509 -in ota.x509.pem -noout -fingerprint -sha256`.

The independent pins verified the exact
[`shiba-ota_update-2026111800.zip`](https://releases.grapheneos.org/shiba-ota_update-2026111800.zip)
(SHA-256 `c78817ff3c1c75759aa5ad6d7d75dc3ff0ee0e570593646dd4c9a945104a83a7`).
Its authenticated postcondition reported SDK `37` for build `2026111800`.

## Rotation and new devices

If verification fails because GrapheneOS rotated a key, authenticate a factory
archive for the affected device with the established factory SSH key. For a
factory SSH key rotation, follow the upstream transition signed by the
previous key. Extract the replacement OTA certificate and verify the AVB key
against the published fingerprint for the device. Submit the public keys and
updated provenance together for review. Before using the new pins, verify the
selected upstream OTA with both of them and qualify the affected build modes
with disposable signing. Add other devices using the same process. Build jobs
never learn pins from a downloaded OTA.
