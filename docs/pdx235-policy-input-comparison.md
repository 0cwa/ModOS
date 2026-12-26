# Offline pdx235 SELinux input comparison

The existing MSD qualifier establishes the partition extraction pattern. This
separate read-only receipt compares file digests across source and output
SELinux directories, including precompiled vendor/ODM policy, partition CIL and
hash sidecars. It does not expose policy rule contents, and makes no policy
changes.

First independently authenticate the official Lineage source OTA and verify
the final rootless and Magisk outputs using the existing configured signer
checks. Obtain their expected SHA-256 digests from those verified receipts,
not from unverified downloads. With the locked tools initialized in the
normal ModOS workdir, use:

```sh
python3 src/ci/compare_pdx235_policy_inputs.py --workdir /path/to/locked/workdir \
  --source /path/to/verified-source.zip --source-sha256 EXPECTED_SOURCE_SHA256 \
  --rootless /path/to/verified-rootless.zip --rootless-sha256 EXPECTED_ROOTLESS_SHA256 \
  --magisk /path/to/verified-magisk.zip --magisk-sha256 EXPECTED_MAGISK_SHA256 \
  > policy-input-comparison.json
```

The digest comparisons identify which inputs differ and whether an expected
unchanged file remained unchanged. Missing mandatory inventories or invalid
files fail; an optional absent directory remains an empty inventory. The receipt
does not authenticate the supplied expected digests or demonstrate semantic
equivalence, compatibility, init selection, or kernel-loaded policy. AOSP
[policy building](https://source.android.com/docs/security/features/selinux/build)
explains init's precompiled policy/hash checks and dynamic compilation fallback.
Source build neverallow and compatibility checks, no newly permissive domains,
and actual device observations remain separate acceptance steps.

Do not deploy changed SELinux policy solely because this receipt succeeds.
