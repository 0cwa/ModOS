#!/usr/bin/env python3
"""Export the reviewed local-build selection interface as static JSON."""
import json
import os
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[2]


def git(*args):
    return subprocess.check_output(["git", *args], cwd=ROOT, text=True).strip()


def read(path):
    return json.loads((ROOT / path).read_text())


def export():
    revision = git("rev-parse", "HEAD")
    if git("status", "--porcelain", "--untracked-files=no", "--", "src", "locks", "tools/modules/selection.json", "tools/compat"):
        raise ValueError("Commit or restore changed build inputs before exporting")
    entries = read("tools/modules/selection.json")
    helper = read("tools/compat/avbroot_setup_compat.json")
    locks = read("locks/executable-tools-v1.json")
    if entries["schema_version"] != 1 or locks["schema_version"] != 1:
        raise ValueError("Unsupported input schema")

    # Read only named, public values in a fresh shell. Never load env.toml.
    rows = subprocess.check_output([
        "bash", "--noprofile", "--norc", "-ec", r"""
        source src/declarations.sh
        printf '%s\n' "${VERSION[AVBROOT_SETUP]}"
        for key in "$@"; do
          [[ ${CONFIG_SCHEMA_TYPE[$key]} == boolean && ${CONFIG_SCHEMA_SECTION[$key]} == build ]]
          printf '%s\t%s\t%s\n' "${CONFIG_SCHEMA_ACCEPTED_KEY[$key]}" \
            "${CONFIG_SCHEMA_DEFAULT[$key]}" "${VERSION[${key^^}]:-}"
        done
        """, "selection", *(m["config"] for m in entries["modules"])
    ], cwd=ROOT, env={"PATH": os.environ["PATH"], "LC_ALL": "C"}, text=True).splitlines()
    if rows[0] != helper["revision"]:
        raise ValueError("Helper declaration and compatibility pin disagree")

    modules = {}
    for entry, row in zip(entries["modules"], rows[1:], strict=True):
        key = entry["key"]
        accepted, default, version = row.split("\t")
        if key in modules or default not in ("true", "false"):
            raise ValueError(f"Bad selection entry for {key}")
        modules[key] = dict(tomlKey=accepted, default=default == "true",
                            route=entry["route"], helperId=entry.get("helper_id"),
                            profile=entry.get("profile"), version=version or None)

    tools = []
    for tool in locks["tools"]:
        binary = next(f for f in tool["layout"] if f["path"] == tool["id"])
        tools.append(dict(id=tool["id"], version=tool["version"], archive=tool["artifact_name"],
                          sizeBytes=tool["size"], sha256=tool["sha256"], binarySha256=binary["sha256"],
                          signerType=tool["signature"]["type"],
                          signerFingerprint=tool["signature"]["signer_fingerprint"]))
    return dict(schemaVersion=1, revision=revision, outputScope="local-unpublished",
                helper=dict(repository=helper["repository"], commit=helper["revision"]),
                modules=modules, tools=tools)


if __name__ == "__main__":
    print(json.dumps(export(), indent=2, sort_keys=True))
