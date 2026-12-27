#!/usr/bin/env python3
"""Check ModOS selection wiring; the helper still owns the module catalog.

This deliberately checks the repository's explicit shell/YAML declarations,
not arbitrary shell programs. Behavioral tests remain authoritative for policy.
"""
import ast
import json
from pathlib import Path
import re
import shlex
import sys
import tomllib

ROOT = Path(__file__).resolve().parents[2]
ARGUMENTS = 'src/modules/arguments.sh'
PREPARATION = 'src/modules/prepare.sh'
MODULE_CONFIG = 'src/modules/config.sh'
MAPPINGS = 'src/modules/mappings.sh'
FINGERPRINT = 'src/modules/fingerprint.sh'
PATCH_OTA = 'src/patch_ota.sh'
SOURCES = (
    MODULE_CONFIG, MAPPINGS, FINGERPRINT, 'src/modules/acquisition.sh',
    ARGUMENTS, PREPARATION,
    'src/config_schema.sh', 'src/util_functions.sh', PATCH_OTA, 'src/rom_profiles.sh',
    'src/ci/selection_variant.sh', '.github/workflows/build-rom.yml',
    'src/device/check_pdx235_modules.py',
    'tools/modules/adapter_extension.json',
    'tools/modules/build_adapter_extension.py',
    'tools/modules/catalog/shizuku.toml',
    'tools/modules/catalog/snatchlock.toml',
    'tools/modules/catalog/exfatprogs-fsck.toml',
    'tools/modules/compose_locked_inputs.py',
    'src/boot_animation.py',
    'src/disable_system_updater.py',
    'src/shizuku.py',
    'src/snatchlock.py',
    'src/microg_spoof_patch.py',
    'src/fsck_sysfs_sepolicy.py',
    'src/msd_pdx235.py',
    'src/msd_policy/PROVENANCE.json',
    'src/msd_policy/msd-gadget-domain.patch',
    'tools/modules/build_msd_policy_patcher.py',
    'src/exfatprogs_fsck.py',
)
# Policy switches and legacy configuration keys have no module routing.
POLICY_KEYS = {'root', 'compatible_sepolicy_patching', 'fdroid_privileged_extension'}
ROUTES = {
    'host-tool', 'signed-zip', 'local-adapter', 'locked-bundle',
    'helper-extension', 'catalog-locked',
}


def schema_entries(text):
    entries = {}
    for line in text.replace('\\\n', '').splitlines():
        if line.startswith('_config_schema_define '):
            fields = shlex.split(line)
            if len(fields) != 12:
                raise ValueError('unsupported config schema declaration')
            if fields[1] in entries:
                raise ValueError(f'{fields[1]}: duplicate typed config')
            entries[fields[1]] = fields[2:]
    return entries


def function_body(text, name):
    match = re.search(r'^function ' + re.escape(name) + r'\(\) \{\n(.*?)^\}', text, re.M | re.S)
    if not match:
        raise ValueError(f'missing consumer function {name}')
    return match[1]


def render_mappings(modules):
    """Emit only validated identifiers, never shell expressions from the index."""
    cli, catalog, downloads = {}, {}, {}
    fields, extensions = [], []
    seen_ids, seen_fields = set(), set()
    for m in modules:
        key, route, field = m['key'], m['route'], m['selection_field']
        if not re.fullmatch(r'[a-z][a-z0-9_]*', key):
            raise ValueError('invalid module key')
        flag = key.upper()
        if not re.fullmatch(r'SELECTION_[A-Z0-9_]+', field) or field in seen_fields:
            raise ValueError(f'{key}: invalid or duplicate selection field')
        seen_fields.add(field)
        fields.append(f'{flag}:{field}')
        if m.get('extension_adapter'):
            extensions.append(flag)
        helper = m.get('helper_id')
        if helper is not None:
            if not re.fullmatch(r'[a-z][a-z0-9-]*', helper) or helper in seen_ids:
                raise ValueError(f'{key}: invalid or duplicate helper ID')
            seen_ids.add(helper)
        if route == 'signed-zip' and helper != key:
            raise ValueError(f'{key}: signed ZIP name must match its acquisition flag')
        # The local catalog adapters are catalog-legacy. Built-in microG
        # consumes only the locked profile and has no legacy CLI marker.
        uses_cli = route in {'signed-zip', 'local-adapter', 'helper-extension'} or (
            route == 'catalog-locked' and bool(m.get('extension_adapter')))
        for order, table, needed in (
            ('cli_order', cli, uses_cli),
            ('catalog_order', catalog, route == 'catalog-locked'),
            ('download_order', downloads, route == 'signed-zip'),
        ):
            if not needed and order not in m:
                continue
            rank = m.get(order)
            if not needed or not helper or type(rank) is not int or rank < 1 or rank in table:
                raise ValueError(f'{key}: missing, duplicate or unexpected {order}')
            table[rank] = helper if order == 'download_order' else f'{helper}:{flag}'

    def ordered(table):
        return [table[i] for i in sorted(table)]

    lines = ['#!/usr/bin/env bash', '# SPDX-License-Identifier: AGPL-3.0-or-later',
             '# Generated from tools/modules/selection.json by check_selection.py --write.']
    for name, entries in [('CLI', ordered(cli)), ('CATALOG', ordered(catalog)),
                          ('SIGNED_ZIPS', ordered(downloads)), ('EXTENSIONS', extensions),
                          ('FIELDS', fields)]:
        lines.extend(['', f'declare -ga MODOS_{name}=('])
        lines.extend(f'  "{item}"' for item in entries)
        lines.append(')')
    return '\n'.join(lines) + '\n'


def check_sources(root, data, sources):
    if data.get('schema_version') != 1:
        raise ValueError('unsupported selection index schema')
    modules = data['modules']
    keys = [m['key'] for m in modules]
    if not keys or any(not re.fullmatch(r'[a-z][a-z0-9_]*', k) for k in keys) or len(keys) != len(set(keys)):
        raise ValueError('module keys must be unique and nonempty')
    schema = schema_entries(sources['src/config_schema.sh'] + '\n' + sources[MODULE_CONFIG])
    typed_modules = {k for k, v in schema.items() if v[3:5] == ['ADDITIONALS', 'array']} - POLICY_KEYS
    if set(keys) != typed_modules:
        raise ValueError(f'index/typed config module coverage differs: {sorted(set(keys) ^ typed_modules)}')

    setup = sources[PREPARATION]
    argument_body = function_body(sources[ARGUMENTS], 'append_enabled_module_arguments')
    if 'MODOS_CLI[@]' not in argument_body or 'MODOS_SIGNED_ZIPS[@]' not in sources['src/modules/acquisition.sh']:
        raise ValueError('missing generated argument or acquisition routing')

    extension = json.loads(sources['tools/modules/adapter_extension.json'])
    extension_adapters = {item['id']: item for item in extension['adapters']}
    extension_catalogs = {item['source']: item for item in extension['catalog_manifests']}
    catalog_minimum_apis = {'shizuku': 24, 'exfatprogs_fsck': 24, 'snatchlock': 26}
    for module in modules:
        extension_id = module.get('extension_adapter')
        if extension_id:
            entry = extension_adapters.get(extension_id)
            expected_kind = 'catalog-legacy' if module['route'] == 'catalog-locked' else 'legacy-cli'
            if not entry or entry['kind'] != expected_kind or entry['source_path'] not in sources:
                raise ValueError(f'{module["key"]}: missing trusted extension registration')
            if module.get('helper_id') != extension_id:
                raise ValueError(f'{module["key"]}: helper ID differs from extension adapter')
        if module['key'] in catalog_minimum_apis:
            catalog_path = f'manifests/{module["helper_id"]}.toml'
            manifest_entry = extension_catalogs.get(catalog_path)
            if not manifest_entry:
                raise ValueError(f'{module["key"]}: missing real helper catalog manifest')
            manifest = tomllib.loads(sources[
                'tools/modules/catalog/' + module['helper_id'] + '.toml'
            ])
            if manifest.get('id') != module['helper_id'] or manifest.get('adapter') != extension_id:
                raise ValueError(f'{module["key"]}: catalog manifest ID/adapter differs')
            minimum_api = manifest.get('capabilities', {}).get('requires', {}).get('min_api')
            if type(minimum_api) is not int or minimum_api != catalog_minimum_apis[module['key']]:
                raise ValueError(f'{module["key"]}: catalog manifest lacks its evidenced build/install minimum API')

    pdx235_msd = extension_adapters.get('msd-pdx235')
    if not pdx235_msd or pdx235_msd.get('source_path') != 'src/msd_pdx235.py' or \
            pdx235_msd.get('kind') != 'legacy-cli' or pdx235_msd.get('target') != '_module_class':
        raise ValueError('pdx235 MSD policy route lacks its reviewed signed-module adapter')
    msd_provenance = json.loads(sources['src/msd_policy/PROVENANCE.json'])
    if msd_provenance.get('upstream', {}).get('revision') != '83633f893455ee6cad518c849d2cf147ade5b11d' or \
            msd_provenance.get('cargo_lock', {}).get('sha256') != 'fe356ab3b47233e24913a494643956290c2f1eaefbfc2a6f25ff4f946c99d21e':
        raise ValueError('pdx235 MSD source or Cargo.lock pin differs from reviewed v2.9')
    if '--gadget-domain' not in sources['src/msd_pdx235.py'] or \
            'super().inject(boot_fs, ext_fs, (), compatible_sepolicy=False)' not in sources['src/msd_pdx235.py']:
        raise ValueError('pdx235 MSD adapter does not use the qualified policy and inherited payload route')
    dispatch = function_body(setup, 'prepare_enabled_adapters')
    if 'prepare_pdx235_msd_module' not in dispatch or \
            'module-msd-pdx235' not in argument_body or \
            'SELECTION_MSD_PDX235_POLICY_SHA256' not in sources[FINGERPRINT] or \
            'msd_pdx235_policy_sha256=${SELECTION_MSD_PDX235_POLICY_SHA256}' not in sources['src/ci/selection_variant.sh']:
        raise ValueError('pdx235 MSD helper route or selection identity is incomplete')

    adapter_stage = function_body(setup, 'prepare_adapter_extension')
    if 'source "${_util_functions_source_dir}/patch_ota.sh" || return 1' not in sources['src/util_functions.sh']:
        raise ValueError('src/util_functions.sh does not source src/patch_ota.sh')
    patch_body = function_body(sources[PATCH_OTA], 'patch_ota_with_source')
    if 'prepare_enabled_adapters "${my_avbroot_setup}" || return 1' not in patch_body or \
            'append_enabled_module_arguments args || return 1' not in patch_body:
        raise ValueError('missing module preparation or argument dispatch')
    if 'tools/modules/build_adapter_extension.py' not in adapter_stage or \
            'prepare_adapter_extension "${my_avbroot_setup}" || return 1' not in patch_body:
        raise ValueError('missing trusted adapter extension staging boundary')
    locked_prepare = function_body(setup, 'prepare_locked_catalog_modules')
    if any(token not in locked_prepare for token in (
        'compose_locked_inputs.py', 'module-tool.py', 'artifacts fetch',
        'artifacts verify', '--module-lock', '--module-profile',
    )) or 'prepare_locked_catalog_modules locked_module_args' not in patch_body:
        raise ValueError('missing combined locked catalog preparation path')

    profiles = sources['src/rom_profiles.sh']
    fingerprint = function_body(sources[FINGERPRINT], 'module_selection_fingerprint')
    if 'MODOS_FIELDS[@]' not in fingerprint or \
            '''printf -v "$field" '%s' "${ADDITIONALS[$flag]}"''' not in fingerprint:
        raise ValueError('missing generated fingerprint assignment')
    variant = function_body(sources['src/ci/selection_variant.sh'], 'selection_variant_manifest')
    health_source = ast.parse(sources['src/device/check_pdx235_modules.py'])
    health_registry = {}
    for node in health_source.body:
        if isinstance(node, ast.Assign) and any(isinstance(t, ast.Name) and t.id == 'MODULES' for t in node.targets):
            for entry in node.value.elts:
                health_registry[ast.literal_eval(entry.elts[1])] = entry.elts[2].id
    workflow = sources['.github/workflows/build-rom.yml']
    configs = set()
    for m in modules:
        key, config = m['key'], m['config']
        if config in configs or config != key:
            raise ValueError(f'{key}: duplicated or miswired config identity')
        configs.add(config)
        if m['route'] not in ROUTES:
            raise ValueError(f'{key}: unknown route')
        entry = schema[config]
        flag = key.upper()
        if entry[0] != f'ADDITIONALS[{flag}]' or entry[2:7] != ['boolean', 'ADDITIONALS', 'array', flag, f'ADDITIONALS_{flag}'] or entry[8] != 'true':
            raise ValueError(f'{key}: typed config mapping/identity differs')
        toggle = key.replace('_', '-')
        match = re.search(r'^      ' + re.escape(toggle) + r':\n(.*?)(?=^      [a-z]|^    [a-z]|\Z)', workflow, re.M | re.S)
        if not match or not re.search(r'^        type: boolean$', match[1], re.M) or not re.search(r'^        default: ' + re.escape(entry[7]) + '$', match[1], re.M):
            raise ValueError(f'{key}: missing/mismatched workflow input/default')
        env = re.search(r'^  ADDITIONALS_' + flag + r': (.+)$', workflow, re.M)
        if not env or not re.search(r'\binputs\.' + re.escape(toggle) + r'(?![\w-])', env[1]):
            raise ValueError(f'{key}: missing workflow environment forwarding')
        field = m['selection_field']
        serialized = f'"{m["identity_key"]}=${{{field}}}"'
        if m.get('identity_encoding') == 'enabled-only':
            serialized = f'{m["identity_key"]}=true'
            enabled_guard = f"if [[ \"${{{field}}}\" == 'true' ]]; then"
            enabled_variant = variant.replace(f'${{{field}:-false}}', f'${{{field}}}')
            if enabled_guard not in enabled_variant:
                raise ValueError(f'{key}: missing enabled-only identity guard')
        if serialized not in variant:
            raise ValueError(f'{key}: missing fingerprint assignment/serialization')
        required = re.search(r'local -a required_fields=\((.*?)\n  \)', variant, re.S)
        if m.get('identity_encoding') != 'enabled-only' and (
                not required or field not in required[1].split()):
            raise ValueError(f'{key}: missing required fingerprint field')
        health = m.get('health')
        if health:
            if health_registry.get(f'ADDITIONALS[{flag}]') != health or not (root / f'src/device/modos_health/checks/{health}.py').is_file():
                raise ValueError(f'{key}: missing/miswired health registration')
        elif not m.get('health_pending'):
            raise ValueError(f'{key}: missing health coverage needs an explicit reason')
        if m['route'] in {'local-adapter', 'helper-extension', 'catalog-locked'}:
            preparation = m['prepare']
            if preparation == 'prepare_locked_catalog_modules':
                function_body(setup, preparation)
                if 'selected_catalog_modules selected_modules' not in locked_prepare or \
                        'MODOS_CATALOG[@]' not in function_body(setup, 'selected_catalog_modules'):
                    raise ValueError(f'{key}: locked catalog selection is not consumed')
            else:
                function_body(setup, preparation)
                if not re.search(r'! ' + re.escape(preparation) + r' "\$\{my_avbroot_setup\}"', dispatch):
                    raise ValueError(f'{key}: missing adapter preparation call')
            local_prepare = m.get('local_prepare')
            if local_prepare:
                function_body(setup, local_prepare)
                if not re.search(r'! ' + re.escape(local_prepare) + r' "\$\{my_avbroot_setup\}"', dispatch):
                    raise ValueError(f'{key}: missing local adapter preconditions')
        elif m['route'] == 'locked-bundle':
            body = function_body(setup, m['prepare'])
            if '--module-lock' not in body or '--module-profile' not in body or 'module-tool.py' not in body:
                raise ValueError(f'{key}: missing locked-bundle routing')
        if m.get('exclusive') and m['exclusive'] not in keys:
            raise ValueError(f'{key}: unknown exclusive module')
    if not re.search(r'grapheneos\) ADDITIONALS\[BCR\]=false', function_body(profiles, 'apply_rom_module_policy')):
        raise ValueError('bcr: missing GrapheneOS exclusion policy')

    if 'SELECTION_ADAPTER_EXTENSION_SHA256' not in fingerprint or \
            'tools/modules/adapter_extension.json' not in fingerprint or \
            'tools/modules/build_adapter_extension.py' not in fingerprint or \
            'tools/modules/compose_locked_inputs.py' not in fingerprint or \
            'adapter_extension_sha256=${SELECTION_ADAPTER_EXTENSION_SHA256}' not in variant:
        raise ValueError('missing adapter extension selection identity')

    if sources[MAPPINGS] != render_mappings(modules):
        raise ValueError('stale module mappings: run python3 tools/modules/check_selection.py --write')


def check(root=ROOT, index_path=None, write=False):
    data = json.loads((index_path or root / 'tools/modules/selection.json').read_text())
    sources = {path: (root / path).read_text() for path in SOURCES if path != MAPPINGS}
    sources[MAPPINGS] = render_mappings(data['modules']) if write else (root / MAPPINGS).read_text()
    check_sources(root, data, sources)
    if write:
        (root / MAPPINGS).write_text(sources[MAPPINGS])


if __name__ == '__main__':
    try:
        if sys.argv[1:] == ['--write']:
            check(write=True)
        else:
            check(index_path=Path(sys.argv[1]) if len(sys.argv) > 1 else None)
    except (ValueError, KeyError, TypeError, OSError, SyntaxError) as exc:
        print(f'module selection contract: {exc}', file=sys.stderr)
        sys.exit(1)
    print('module selection contract: ok')
