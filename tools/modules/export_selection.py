#!/usr/bin/env python3
"""Export the reviewed local-build selection interface as static JSON."""
import json
import os
from pathlib import Path
import subprocess
import tomllib

ROOT = Path(__file__).resolve().parents[2]


def git(*args):
    return subprocess.check_output(["git", *args], cwd=ROOT, text=True).strip()


def read(path):
    return json.loads((ROOT / path).read_text())


TARGETS = {"pdx235": "lineageos", "shiba": "grapheneos"}


def reviewed_recipes(entries):
    recipes = {}
    for entry in entries:
        key, modes = entry["key"], entry.get("recipe")
        if not isinstance(modes, dict) or modes.keys() != TARGETS.keys():
            raise ValueError(f"{key}: explicit recipe eligibility required for every device")
        for device, mode in modes.items():
            if mode not in ("selectable", "experimental", "excluded", "fixed-on", "fixed-off"):
                raise ValueError(f"{key}: unknown recipe eligibility for {device}")
            if mode in ("excluded", "fixed-off"):
                continue
            # A recipe can narrow the builder's supported targets, never expand them.
            family = TARGETS[device]
            if family != "lineageos" and (entry.get("profile") == "lineageos-only" or
                                          key in {"microg", "microg_spoof_patch"}):
                raise ValueError(f"{key}: recipe conflicts with LineageOS restriction")
            if key in {"exfatprogs_fsck", "fsck_sysfs_sepolicy"} and (family, device) != ("lineageos", "pdx235"):
                raise ValueError(f"{key}: recipe requires LineageOS pdx235")
        recipes[key] = modes
    return recipes


def recipe_policy(modules, recipes, revision):
    """Project reviewed local presets, without widening the builder's output policy."""
    profiles = {}
    requires = {"microg_spoof_patch": ["microg"]}
    for device, family in TARGETS.items():
        path = f".github/schedules/{family}-{device}.toml"
        schedule = tomllib.loads(git("show", f"{revision}:{path}"))
        target, build = schedule["device"], schedule["build"]
        if (target["DEVICE_NAME"], target["ROM_FAMILY"]) != (device, family):
            raise ValueError(f"Unexpected target in {path}")
        enabled = set()
        allowed = []
        experimental = []
        fixed_values = {}
        for key, module in modules.items():
            value = build.get(module["tomlKey"], module["default"])
            if type(value) is not bool:
                raise ValueError(f"Invalid {key} setting in {path}")
            mode = recipes[key][device]
            if mode in ("fixed-on", "fixed-off"):
                if value != (mode == "fixed-on"):
                    raise ValueError(f"{key}: fixed recipe setting changed in {path}")
                fixed_values[key] = value
                continue
            if value:
                enabled.add(key)
            if mode == "excluded":
                continue
            if mode == "experimental":
                experimental.append(key)
            allowed.append(key)
        if not enabled.issubset(allowed) or any(
                not enabled.issuperset(requires.get(key, [])) for key in enabled):
            raise ValueError(f"Incompatible defaults in {path}")
        providers = ["official", "nightzuku"]
        modes = ["rootless", "magisk", "both"]
        if build["ROOT_MODE"] not in modes or build["SHIZUKU_PROVIDER"] not in providers:
            raise ValueError(f"Unsupported preset in {path}")
        profiles[device] = dict(
            romFamily=family, channel=target["GRAPHENEOS[UPDATE_CHANNEL]"],
            preinit=build["MAGISK_PREINIT"], rootModes=modes, providers=providers,
            defaultRoot=build["ROOT_MODE"], defaultProvider=build["SHIZUKU_PROVIDER"],
            compatibleSepolicy=build["ADDITIONALS[MAS_COMPATIBLE_SEPOLICY]"],
            defaultModules=sorted(enabled), allowedModules=sorted(allowed),
            fixedModules=fixed_values, experimentalModules=sorted(experimental))
    return dict(version=1, devices=profiles, requires=requires,
                localOnly=["snatchlock"], sourceBundleRequired=["exfatprogs_fsck"])


def export():
    revision = git("rev-parse", "HEAD")
    if git("status", "--porcelain", "--untracked-files=no", "--", "src", "locks", "tools/modules/selection.json", "tools/compat"):
        raise ValueError("Commit or restore changed build inputs before exporting")
    entries = read("tools/modules/selection.json")
    helper = read("tools/compat/avbroot_setup_compat.json")
    locks = read("locks/executable-tools-v1.json")
    if entries["schema_version"] != 1 or locks["schema_version"] != 1:
        raise ValueError("Unsupported input schema")

    recipes = reviewed_recipes(entries["modules"])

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
                modules=modules, tools=tools, recipes=recipe_policy(modules, recipes, revision))


if __name__ == "__main__":
    print(json.dumps(export(), indent=2, sort_keys=True))
