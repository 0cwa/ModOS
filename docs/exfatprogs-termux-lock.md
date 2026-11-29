# Refreshing the Termux exfatprogs lock

The Termux main repository is rolling. Refresh the lock when Termux removes the
chosen package from its pool. The build continues to accept only bytes matching
the reviewed size and SHA-256.

1. Obtain `InRelease` and `main/binary-aarch64/Packages.gz` under
   `dists/stable/` from the [official Termux archive](https://packages.termux.dev/apt/termux-main/).
   Verify `InRelease` with the [Termux autobuild key](../trust/termux-autobuilds.gpg).
   The fingerprint `CC72CF8BA7DBFA0182877D045A897D96E57CF20C` was already
   established by the previous ModOS audit and matches the
   [official Termux keyring source](https://github.com/termux/termux-packages/blob/772511968013904933c1a53856be80b8de3c66e7/packages/termux-keyring/termux-autobuilds.gpg).
   An upstream key rotation needs independent review before updating this pin.
2. Check the compressed index size and SHA-256 against the signed `SHA256`
   section. Find the exact `exfatprogs` AArch64 stanza and match the downloaded
   `.deb` size and digest against it. Retain the signed snapshot in
   [`locks/evidence/exfatprogs-termux`](../locks/evidence/exfatprogs-termux).
3. Check out the matching [Termux recipe](https://github.com/termux/termux-packages/commit/772511968013904933c1a53856be80b8de3c66e7)
   at its immutable commit. Verify the upstream source archive against the
   recipe's source SHA-256. Pin the Termux commit archive and closure members
   from that same commit in [`locks/exfatprogs-termux-provenance.json`](../locks/exfatprogs-termux-provenance.json).
   Review any files added under the package and build-script directories.
4. Extract only `fsck.exfat` without invoking package scripts. Review the
   interpreter, Android API note, dependencies, RUNPATH and unmodified ELF
   digest. Record the digest after the adapter rewrites the RUNPATH. Update
   the lock, adapter and extension manifest together.

The 1.4.5 refresh uses the signed archive snapshot dated November 29, 2026.
The indexed package is 93,976 bytes with SHA-256
`eeb9ed5f90371591490d90b4d369e33cd0c332ccab905538e53be100b5c73257`.
The recipe separately pins upstream source SHA-256
`7f2c8aa42e8c416326573e3b77f4c9984917d037a2158d24123f88d412956680`.
The corresponding-source bundle contains the reviewed 100-file Termux
build-control closure and the exact upstream source archive. The bundle covers
that bounded closure and does not establish full toolchain reproducibility.

Run `python3 src/ci/check_exfatprogs_artifact.py` to verify the retained
signature chain, current download, and executable identities. Run
`python3 src/ci/build_exfatprogs_source_bundle.py --check-deterministic` to
verify the corresponding-source bundle. Then use the LineageOS workflow in
`build-only` mode with the scheduled `pdx235` selections and disposable
signing for both OTA variants.
