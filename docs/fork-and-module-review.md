# Keeping ModOS close to PixeneOS as the module library grows

Assessment of ModOS `caba2a6` on 26 December 2026. This is a proposal. No build,
signing, publication or device policy changed.

**Start with a read-only fork report and a machine-readable view of the choices
ModOS actually resolves.** Keep one build path for local and future paid jobs.
A contributor should be able to propose a payload without editing a release
workflow. Only maintainers should extend what the builder can execute.

## What has actually drifted?

[PixeneOS at 27266e8](https://github.com/pixincreate/PixeneOS/tree/27266e8e1fcf3e162d9695d32095df9db00ba69f)
shares a last common commit of `7b8a012` with this ModOS snapshot. The
[December sync](upstream-maintenance.md) integrated changes selectively.
There are three different questions for a maintainer.

| Question | Measured result | Decision |
| --- | --- | --- |
| What arrived upstream? | 21 upstream-only commits collapse to seven changed lines in two files. | Review the net change. Avoid 21 separate alerts. |
| What still needs porting? | AFSR 2.2.0 and avbroot 3.41.1 match the [tool locks](../locks/executable-tools-v1.json). BCR 3.12, Custota 6.13 and MSD 2.9 match [module versions](../src/modules/versions.sh). [Renovate](../.github/workflows/renovate.yml) pins the exact commit returned by the v48.0.3 tag (`cd01a7e`). The helper is deliberately forked. | Record the six matches and review the helper separately. None of these comparisons qualifies an output. |
| Where will a future merge hurt? | Of 24 upstream paths, 23 differ and only `.prettierrc.json` matches. ModOS adds 420 paths, including 172 under the vendored sepatch tree. Of 4,933 added lines across shared paths, 1,800 are in [util_functions.sh](../src/util_functions.sh). | Prioritize repeated edits to shared code. Report tests, evidence, vendored code and original features separately. Moving files to improve a counter buys little. |

Reproduce from a clone containing both commits. Fetch the exact upstream object
from the repository above if needed. The last command restricts the comparison
to the 24 upstream paths at this revision.

```sh
u=27266e8e1fcf3e162d9695d32095df9db00ba69f
m=caba2a6d5a722ad6e0023127cc66a8054871d00d
git merge-base "$m" "$u"
git rev-list --left-right --count "$m...$u"
git diff --stat "$m...$u"
git diff --no-renames --name-status "$u" "$m" | cut -f1 | sort | uniq -c
git ls-tree -rz --name-only "$u" | xargs -0 git diff --numstat "$u" "$m" --
```

The [helper pin](../tools/compat/avbroot_setup_compat.json) is
[`cb1e3ee`](https://github.com/0cwa/my-avbroot-setup/tree/cb1e3eec40aff7ab8c37ad72b721dd870b70c5cd).
Against [upstream 79bc53b](https://github.com/chenxiaolong/my-avbroot-setup/commit/79bc53b7ef168ecc40c26435f312aee7f5498146)
there are 171 fork-only commits and one upstream-only commit. That commit
adds P-521 support. I compared the encoded P-521 public key in both revisions
of `lib/modules/__init__.py` and found the same bytes. Retain the fork's
per-artifact signer checks and test each affected ZIP before closing the
difference. A matching key says nothing about which artifacts may use it.

## Adapt Collie's report

I reviewed [the generator](https://github.com/0cwa/collieim-android/blob/f8c68559ac3dcdce546adb94fa79e928cd0c70bb/tooling/ci/fork_footprint.py),
[PR workflow](https://github.com/0cwa/collieim-android/blob/f8c68559ac3dcdce546adb94fa79e928cd0c70bb/.github/workflows/fork-footprint.yml)
and [comment workflow](https://github.com/0cwa/collieim-android/blob/f8c68559ac3dcdce546adb94fa79e928cd0c70bb/.github/workflows/fork-footprint-comment.yml).
Collie discovers Signal and Molly through two-parent merges with
`Upstream:` trailers. I found no such trailers on reachable ModOS merges.
Its Android feature heuristics would also miss shell and workflow changes.

1. **Start offline.** Add a small ModOS comparison command under `tools/compat/`.
   Record the reviewed PixeneOS SHA, repository and evidence link together.
   Read helper identity from the existing compatibility contract. Keep its own
   upstream comparison in the helper repository. Treat signed dependencies,
   vendor patches and the guarded engine as separate inputs with their own
   checks. Never infer a common Git history for those objects.
2. **Report two comparisons.** Weekly, compare reviewed upstream to current
   upstream, grouped by affected owner. For each PR compare base to head
   against the same reviewed upstream tree. Count newly modified, still
   modified, returned-to-upstream, removed and local-only paths by mode and
   blob. Flag changes to the same functions on both sides for human review.
   Split renames from deletion where detectable. Missing history means
   unknown. Show baseline changes separately so a PR cannot erase its own delta.
3. **Explain retained differences.** For each persistent exception record
   the reason, owning check, upstream equivalent or removal condition, and
   last reviewed revision in [upstream maintenance](upstream-maintenance.md).
   Advance a reviewed SHA only after every incoming change has a disposition.
   For real merges add trailers going forward. Avoid rewriting history.
4. **Publish summaries first.** Run the trusted base generator read-only,
   fetch the exact PR head as data and omit signing credentials. Follow
   Collie's bounded output and escaped filenames. If comments prove useful,
   validate the triggering workflow, repository, run, PR and live base/head
   again in trusted code. Recompute the report, grant write permission only
   to the final commenter and update one comment. Skip stale runs. Never
   execute PR scripts or accept rendered markdown from a PR artifact.
5. **Replay prior changes.** SnatchLock `581c6bc` touched 21 paths, only
   `env.toml` and `src/util_functions.sh` shared with PixeneOS. Shizuku
   `4d7d041` touched 21 paths, five shared. microG `caba2a6` touched eight,
   two shared. Use these as regression examples plus missing objects, a
   reverted shared file, an unusual filename and a retargeted PR. Keep drift
   advisory. A module permission or publication violation belongs in a
   separate mandatory policy check.

## Reduce the cost of adding a module

Both 21-file changes edited the same upstream utility file. Its
`append_enabled_module_arguments` repeats the mapping from configuration to
helper switches. The [checker](../tools/modules/check_selection.py) and
[mutation tests](../tests/module_selection_contract_test.py) know the literal
shell spelling. This is both duplicated policy and a dependency on file layout.

| Option | Value | Effort | Risk | Reversal |
| --- | --- | --- | --- | --- |
| Keep today's mapping and checks | Low for repeated additions | Low | More coordinated edits | Immediate |
| Move argument mapping and module preparation behind one sourced ModOS file | High for recurring changes | Medium | Shell variable scope, ordering and paths | Revert one isolated change |
| Generate configuration, workflows and execution from a new registry | Uncertain | High | Changes defaults, trust boundaries and cache keys together | Difficult |

Choose the middle option. First move argument construction intact into
`src/modules/arguments.sh`, retaining the public function and source-relative
loading. Update the checker and fixtures together. Then move preparation
functions as they change. Only generate repeated flag mappings from the
[selection index](../tools/modules/selection.json) once it expresses exact
ordering and exceptions. Never evaluate contributor-supplied shell. Keep
the special pdx235 MSD path, separate microG resolution, module-before-signature
order and existing disabled-option fingerprints.

Compare exact argument arrays and selection manifests before and after the
move. Exercise both ROMs, both root modes, all-off, defaults, combinations,
invalid profiles, local-only pilots and published builds. Run the five
[selection checks](module-development.md#validation-and-evidence), ROM contract
and affected adapter tests. Reject unexpected fingerprint changes and confirm
that changing an output-affecting input still changes identity. Keep this
refactor separate from any new module.

## One set of choices for the CLI and website

The selection index lists 14 entries across four routes. One is a host tool,
five use signed ZIPs, four use a locked catalog and four use helper extensions.
These are delivery choices, not 14 independent customer options. The pinned
[helper schema](https://github.com/0cwa/my-avbroot-setup/blob/cb1e3eec40aff7ab8c37ad72b721dd870b70c5cd/lib/modules/catalog.py)
and its seven built-in manifests own catalog semantics. ModOS adds three
manifests through the [reviewed extension](../tools/modules/adapter_extension.json).
Keep the [existing ownership rules](module-development.md). A helper entry
may be intentionally excluded, as with F-Droid Privileged Extension.

I tested the private website at `d28d934`. I generated rootless exports for
pdx235 and shiba with Custota and official Shizuku selected, then loaded each
through ModOS `check_toml_env`. Both resolved the intended device, ROM, root
mode and two switches. Both also inherited AFSR enabled. The site still pins
`5c03d0e` and uses that value in its receipt check. Its JSON submission form
also accepts fields such as `route` that describe a proposal, while the helper
expects a catalog manifest and separate lock. These are distinct formats.

**First service deliverable:** export a versioned, read-only snapshot from a
reviewed ModOS commit. Include the helper and lock identities, explicit and
inherited choices, supported tuples, reasons for exclusions, output scopes
and evidence references. Keep visual assets and editorial copy on the site.
Test exports against the real resolver in CI. Show the snapshot revision,
and stop checkout if the server resolves a different plan or price.

For each queued job accept only structured choices. Re-resolve on the service
using the pinned helper and [output policy](../src/rom_profiles.sh). Return
the canonical [selection fingerprint](../src/ci/selection_variant.sh) plus
source OTA digest, build revision, tool and adapter identities, target and
signing policy. The browser's preview hash cannot authorize signing or cache
reuse. A hosted private job is still outside `local-unpublished`.

## Community intake and evidence

Start with a proposal form for one unprivileged APK using a reviewed fixed
destination adapter. Ask for upstream source and release, license and
redistribution evidence, expected signer, requested capabilities, supported
targets, intended effects, test steps and removal path. Require independent
signer confirmation. A submitted key cannot grant itself trust. Route new
adapters, privileged apps, init, SELinux, native binaries and signer changes
to separate maintainer review. Never run uploaded installers.

| Stage | Required evidence | What a user can infer |
| --- | --- | --- |
| Proposal | Bounded data-only inspection, source and rights review, pinned artifact and independently checked publisher | Identified input only |
| Build tested | Disposable isolated worker, no signing keys, resource limits, verified inputs, exact installed paths, labels, permissions, policy and package differences against a clean control | The expected changes appeared on this build |
| Output checked | Reopen final signed bytes, check OTA identity, AVB, care map and applicable source bundle, bind results to the output digest | The stated output checks passed |
| Device tested | Physical boot, enforcing state, module function, reboot, OTA from a supported predecessor, disable/removal and recovery exercise | Behavior observed on the named combination |
| Available for hosted builds | Maintainer approval, allowed output scope, current evidence, distribution rights and no active hold | Eligible for this exact offer |

Track the ROM build, device, root mode, complete selection, module version,
adapter and input digests, test date and check results. Show skipped and manual
checks. Test conflicting packages, shared files, policy interactions and
partition limits explicitly. Start paid builds with a short list of tested
combinations. Passing two individual module checks does not qualify their pair.
Treat community logs as leads, strip identifiers and reproduce promotion
results independently. On a regression hold affected combinations, stop new
jobs and OTA promotion, identify exposed receipts, and qualify a recovery
update before resuming. Preserve historical results.

[SnatchLock](../src/device/modos_health/checks/snatchlock.py) illustrates the
distinction. The check observes package and path. Enrollment and detection
remain manual, and [the pilot](module-development.md#snatchlock-preload-pilot)
is local-only. It is a useful intake rehearsal, ineligible for paid output.

Keep billing and customer identity outside workers. Isolate jobs and caches by
tenant and immutable inputs. Separate building from approval, signing and
publication. Sign only an approved digest and recheck the final artifact.
Issue a signed receipt binding those inputs, output and evidence. Provide an
offline verifier with independently distributed trust roots and a documented
rebuild comparison for unsigned content. Publish only privacy-reviewed
commitments. The current [selection metadata](../src/ci/publish_ota.sh) and
website sample cannot establish independent reproducibility or runtime safety.

## RestlessOS candidates

I used [RestlessOS/RestlessOS at 669e5c8](https://github.com/RestlessOS/RestlessOS/tree/669e5c8d5ac001e79a801333e6ca748f563a8b9e),
a GrapheneOS-derived GSI. Its [compatibility tradeoffs](https://github.com/RestlessOS/RestlessOS/blob/669e5c8d5ac001e79a801333e6ca748f563a8b9e/README.md)
differ from patching a supported vendor OTA. No payload was imported.

| Candidate | Fit and first experiment |
| --- | --- |
| [Boot animation](https://github.com/RestlessOS/RestlessOS/tree/669e5c8d5ac001e79a801333e6ca748f563a8b9e/trebledroid/device/phh/treble) | Best intake rehearsal. Use original or explicitly licensed artwork with the [existing validator](../src/boot_animation.py). Check light/dark assets, archive limits, measured size, boot and OTA replacement. No new adapter needed. |
| [Time server preference](https://github.com/RestlessOS/RestlessOS/tree/669e5c8d5ac001e79a801333e6ca748f563a8b9e/patches/personal/platform_frameworks_base) | Best new feature to investigate. The patch changes a framework resource from time.android.com to pool.ntp.org. Check whether each target allows that resource to be overlaid and whether a supported setting already exists. Stop if platform signing or a framework rebuild is required. Review provider usage terms, offline boot, time recovery and fallback before enabling. |
| [Navigation button order](https://github.com/RestlessOS/RestlessOS/tree/669e5c8d5ac001e79a801333e6ca748f563a8b9e/patches/personal/platform_build_release) | The patch enables a read-only build flag. Check for an existing ROM setting first. Otherwise keep this in the source-build backlog. |
| [DNS and network preferences](https://github.com/RestlessOS/RestlessOS/tree/669e5c8d5ac001e79a801333e6ca748f563a8b9e/patches/personal) | Separate Settings hints from resolver behavior, connectivity probes and captive portals. Prefer a reversible user setting where supported. Defer platform components and certificate-transparency changes. |
| [GSI compatibility patches](https://github.com/RestlessOS/RestlessOS/tree/669e5c8d5ac001e79a801333e6ca748f563a8b9e/patches/rom) | Exclude permissive domains, weakened app spawning and allocator changes from community offers. Consider the firewall availability warning as a read-only device diagnostic instead. |

## Order of work

1. Replay the three historical changes in an offline fork report. Add a
   read-only Actions summary once the classifications agree. No bot writes yet.
2. Ship the website snapshot and real resolver comparison. Include an explicit
   refusal for hosted SnatchLock and a stale helper fixture.
3. Isolate shell argument assembly with byte-for-byte regression checks.
4. Rehearse intake using a licensed animation, then a constrained APK. Trial
   the time resource on one exact ROM only after confirming overlay support.
5. Enable a paid combination only after an independent receipt check, device
   acceptance and a successful hold and recovery exercise.
