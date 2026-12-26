#!/usr/bin/env python3
"""Read Git objects only. Never check out or execute the proposed tree."""
import argparse
from collections import Counter
import json
from pathlib import Path
import re
import subprocess
import sys

BASELINE = "tools/compat/pixeneos.json"
ROOT = Path(__file__).resolve().parents[2]


def git(*args):
    return subprocess.check_output(["git", "--no-replace-objects", *args], cwd=ROOT)


def commit(ref):
    return git("rev-parse", "--verify", "--end-of-options", ref + "^{commit}").decode().strip()


def tree(ref):
    result = {}
    for entry in git("ls-tree", "-rz", ref).split(b"\0"):
        if entry:
            info, path = entry.split(b"\t", 1)
            result[path.decode(errors="surrogateescape")] = info  # mode, type, object ID
    return result


def group(path):
    if path.startswith("src/exfatprogs_sepolicy/vendor/"):
        return "vendor"
    if path.startswith(("tests/", "docs/", "README", ".agents/")):
        return "tests and documentation"
    if path.startswith(("tools/modules/", "src/device/", "custom/", "src/modules/")):
        return "modules and device checks"
    if path.startswith(("locks/", "trust/", "tools/compat/", "patches/")):
        return "dependencies and compatibility"
    if path.startswith((".github/", "src/ci/")):
        return "automation"
    return "other source and configuration"


def changes(upstream, base, head):
    for path in sorted(base.keys() | head.keys()):
        old, new = base.get(path), head.get(path)
        if old == new:
            continue
        if path not in upstream:
            state = "local " + ("added" if old is None else "removed" if new is None else "edited")
        elif new == upstream[path]:
            state = "restored to upstream"
        elif new is None:
            state = "removed upstream path"
        elif old == upstream[path]:
            state = "new divergence"
        elif old is None:
            state = "reintroduced with changes"
        else:
            state = "existing divergence edited"
        yield (state, group(path), path)


def totals(upstream, local):
    same = sum(local.get(p) == obj for p, obj in upstream.items())
    shared = len(upstream.keys() & local.keys())
    return f"{same} identical, {shared - same} modified, {len(upstream) - shared} missing, {len(local) - shared} local"


def table(rows):
    counts = Counter((state, owner) for state, owner, _ in rows)
    if not counts:
        return ["No net file changes."]
    lines = ["| Change | Area | Paths |", "| --- | --- | ---: |"]
    for (state, owner), n in sorted(counts.items()):
        lines.append(f"| {state} | {owner} | {n} |")
    lines.append("")
    # Indented code avoids interpreting filenames as Markdown. Escape controls,
    # non-UTF8 names and mentions, and keep the summary well below Actions limits.
    ordered = sorted(rows, key=lambda row: (row[0].startswith("local "), row))
    for state, _, path in ordered[:80]:
        name = json.dumps(path).replace("@", r"\u0040")
        lines.append(f"    {state}  {name[:250]}")
    if len(rows) > 80:
        lines.extend(["", f"{len(rows) - 80} more paths omitted. Counts include all changes."])
    return lines


def versions(ref):
    text = git("show", ref + ":src/declarations.sh").decode()
    # PixeneOS and older ModOS commits keep module defaults in declarations.
    module_path = "src/modules/versions.sh"
    if git("ls-tree", "--name-only", ref, "--", module_path):
        text += "\n" + git("show", ref + ":" + module_path).decode()
    values = dict(re.findall(r'^VERSION\[(\w+)\]="\$\{VERSION\[\1\]:-([\w.-]+)\}"', text, re.M))
    microg = re.search(r'^VERSION\[MICROG\]="(v[0-9.]+)"', text, re.M)
    if microg:
        values["MICROG"] = microg[1]
    pin = re.search(r'^VERSION\[AVBROOT_SETUP\]="([a-f0-9]{40})"', text, re.M)
    if pin:
        values["AVBROOT_SETUP"] = pin[1]
    return values


def compare_versions(reviewed, latest, local):
    before, after = versions(reviewed), versions(latest)
    ours = versions(local)
    locks = json.loads(git("show", local + ":locks/executable-tools-v1.json"))
    for tool in locks["tools"]:
        if tool["id"] in ("afsr", "avbroot"):
            ours[tool["id"].upper()] = tool["version"]
    lines = []
    for key in sorted(before.keys() | after.keys()):
        if before.get(key) == after.get(key):
            continue
        target = after.get(key)
        result = "review required"
        if target and target == ours.get(key):
            result = "version matches"
        elif key == "AVBROOT_SETUP":
            result = "separately maintained helper"
        lines.append(f"    {key}  {before.get(key, '?')} -> {target or '?'}  ModOS {ours.get(key, '?')}  {result}")
    return lines


def report(base, head, latest):
    config = json.loads((ROOT / BASELINE).read_text())
    pin = config["reviewed"]
    if not re.fullmatch("[0-9a-f]{40}", pin):
        raise ValueError("Expected an immutable PixeneOS baseline")
    upstream = tree(commit(pin))
    local = tree(base)
    lines = ["## ModOS fork drift", "", f"Reviewed PixeneOS `{pin}`", "",
             f"ModOS base `{base}` — {totals(upstream, local)}", ""]
    if head:
        # Do not charge a branch for unrelated updates on its target branch.
        fork = git("merge-base", base, head).decode().strip()
        if fork != base:
            local = tree(fork)
            lines.extend([f"Comparing from common ancestor `{fork}` — {totals(upstream, local)}", ""])
        proposed = tree(head)
        lines.extend([f"PR head `{head}` — {totals(upstream, proposed)}", ""])
        if proposed.get(BASELINE) != local.get(BASELINE):
            lines.extend(["**Baseline file changed. This report uses the reviewed checkout pin.**", ""])
        lines.extend(table(list(changes(upstream, local, proposed))))
    else:
        git("merge-base", "--is-ancestor", pin, latest)
        current = tree(latest)
        count = git("rev-list", "--count", pin + ".." + latest).decode().strip()
        lines.extend([f"PixeneOS main `{latest}` — {count} commits since review", ""])
        rows = []
        for path in sorted(upstream.keys() | current.keys()):
            old, new = upstream.get(path), current.get(path)
            if old == new:
                continue
            if local.get(path) == new:
                state = "already matches"
            elif local.get(path) == old:
                state = "upstream only"
            else:
                state = "both changed"
            rows.append((state, group(path), path))
        lines.extend(table(rows))
        lines.extend(["", "Recognized version changes (inspect all changed paths separately)", ""])
        lines.extend(compare_versions(pin, latest, base) or ["None recognized."])
    return "\n".join(lines + ["", "Advisory only. Matching versions do not establish compatibility."])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", default="HEAD")
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--head")
    mode.add_argument("--latest")
    args = parser.parse_args()
    try:
        print(report(commit(args.base), commit(args.head) if args.head else None,
                     commit(args.latest) if args.latest else None))
    except (OSError, subprocess.CalledProcessError, ValueError, KeyError, TypeError) as error:
        print(error, file=sys.stderr)
        print("## Fork drift unknown\n\nCheck the reviewed pin, upstream ancestry and available Git history.")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
