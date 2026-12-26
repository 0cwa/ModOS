# Guarded dependency updates

Renovate remains **proposal-only**. Keep the existing immutable action revisions
and reviewed toolchain and executable locks. Updates shared with PixeneOS need
an upstream-lead comparison; ModOS-owned dependencies (such as the local
compiled-policy Cargo.lock) need an explicit local release/diff review and
qualification. A security exception to waiting for the upstream lead must be
a separate, documented review decision.

The routine grouping is restricted to minor/patch proposals for
`actions/checkout` and `actions/upload-artifact` in
`.github/workflows/ci.yml`. It does not enable automatic merges or imply that
a changed workflow is qualified. Inspect the complete PR diff to ensure it
contains only ordinary CI edits. Automatic release changes, lockfile changes,
compiler changes, custom regex selectors and release signing/publishing
changes remain out of scope for automated acceptance.

For Rust or Java, approve the proposal only as the start of a coordinated
compiler review. The exFAT compiled-policy tool requires an exact Rust version
and the MSD toolchain is reflected in the selection identity. Update the
version contract, identity/provenance and all affected workflow inputs
together, and rerun locked builds and both device build-only profiles.
Do not remove the compiler gate to make a one-file Renovate proposal pass.

## Helper revision ancestry

A helper master-tip digest is not a version number. The ModOS consumer can
intentionally pin a reviewed descendant in a qualified integration branch
that has not yet reached the helper's default branch. The old automated
master-tip proposal has therefore been removed; make helper revision changes
as separately reviewed updates.

From a clone of the actual helper repository, fetch the immutable current
and proposed revisions (or the refs containing them), and verify before any
pin change:

```sh
git remote -v
git cat-file -e "${CURRENT}^{commit}"
git cat-file -e "${PROPOSED}^{commit}"
git merge-base --is-ancestor "$CURRENT" "$PROPOSED"
git rev-list --left-right --count "$CURRENT...$PROPOSED"
git log --oneline "$CURRENT..$PROPOSED"
git diff --stat "$CURRENT" "$PROPOSED"
```

Set CURRENT from `VERSION[AVBROOT_SETUP]` in reviewed ModOS source and
PROPOSED from the exact candidate helper commit. The ancestor check must
succeed. The left-hand count must be zero; a missing object, divergent
revision or ancestor/downgrade is not an update to accept. Do not rely on
a branch name, digest inequality or a green generic CI badge. Review the
helper changes, locks and signer continuity, update the consumer's helper
pin and compatibility manifest together, and run exact-candidate host and
paired disposable-key build-only profiles. Physical-device checks remain
separate. No automatic release publication is authorized by qualification.

Before turning on even narrow automation, independently require exact-head
status checks at the relevant owning boundary, immutable action/version
constraints, branch protection and proof that the changed paths cannot
invoke publication. GitHub's general host CI job intentionally skips many
device workflows for ordinary bot branches; that alone is not sufficient.
