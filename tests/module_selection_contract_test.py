#!/usr/bin/env python3
"""Prove the selection checker detects missing production consumers."""
import copy
import importlib.util
import json
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('selection', ROOT / 'tools/modules/check_selection.py')
checker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(checker)


class SelectionContractTest(unittest.TestCase):
    def setUp(self):
        self.index = json.loads((ROOT / 'tools/modules/selection.json').read_text())
        self.sources = {p: (ROOT / p).read_text() for p in checker.SOURCES}

    def check(self):
        checker.check_sources(ROOT, self.index, self.sources)

    def replace(self, path, before, after):
        self.assertIn(before, self.sources[path], 'mutation must change a real consumer')
        self.sources[path] = self.sources[path].replace(before, after, 1)

    def test_current_consumers(self):
        self.check()

    def test_duplicate_module_default_in_core_schema(self):
        self.sources['src/config_schema.sh'] += self.sources[checker.MODULE_CONFIG]
        with self.assertRaisesRegex(ValueError, 'duplicate typed config'):
            self.check()

    def test_unindexed_module(self):
        self.index['modules'].pop()
        with self.assertRaisesRegex(ValueError, 'coverage'):
            self.check()

    def test_duplicate_identity(self):
        self.index['modules'].append(copy.deepcopy(self.index['modules'][0]))
        with self.assertRaisesRegex(ValueError, 'unique'):
            self.check()

    def test_miswired_config(self):
        self.index['modules'][0]['config'] = 'unknown_toggle'
        with self.assertRaisesRegex(ValueError, 'config identity'):
            self.check()

    def test_missing_helper_argument(self):
        self.replace(checker.ARGUMENTS, 'MODOS_CLI[@]', 'OMITTED[@]')
        with self.assertRaisesRegex(ValueError, 'argument or acquisition routing'):
            self.check()

    def test_stale_generated_mapping(self):
        self.replace(checker.MAPPINGS, '"bcr:BCR"', '"bcr:CUSTOTA"')
        with self.assertRaisesRegex(ValueError, 'stale module mappings'):
            self.check()

    def test_ambiguous_orders_rejected(self):
        for order in ('cli_order', 'catalog_order', 'download_order'):
            with self.subTest(order=order):
                modules = copy.deepcopy(self.index['modules'])
                first, second = [m for m in modules if order in m][:2]
                second[order] = first[order]
                with self.assertRaisesRegex(ValueError, order):
                    checker.render_mappings(modules)
                del second[order]
                with self.assertRaisesRegex(ValueError, order):
                    checker.render_mappings(modules)

    def test_shell_metacharacters_rejected(self):
        for field in ('helper_id', 'selection_field', 'key'):
            with self.subTest(field=field):
                modules = copy.deepcopy(self.index['modules'])
                modules[0][field] = 'bad$(command)'
                with self.assertRaises(ValueError):
                    checker.render_mappings(modules)

    def test_order_is_independent_of_index_position(self):
        modules = self.index['modules']
        rendered = checker.render_mappings(list(reversed(modules)))
        # Only the unordered extension and boolean field tables may differ.
        self.assertEqual(rendered.split('declare -ga MODOS_EXTENSIONS')[0],
                         self.sources[checker.MAPPINGS].split('declare -ga MODOS_EXTENSIONS')[0])

    def test_missing_workflow_forwarding(self):
        self.replace('.github/workflows/build-rom.yml', '  ADDITIONALS_SHIZUKU:', '  OMITTED_SHIZUKU:')
        with self.assertRaisesRegex(ValueError, 'workflow environment'):
            self.check()

    def test_miswired_workflow_input(self):
        self.replace('.github/workflows/build-rom.yml', 'ADDITIONALS_SHIZUKU: ${{ inputs.shizuku }}', 'ADDITIONALS_SHIZUKU: ${{ inputs.msd }}')
        with self.assertRaisesRegex(ValueError, 'workflow environment'):
            self.check()

    def test_workflow_default_drift(self):
        self.replace('.github/workflows/build-rom.yml', '      shizuku:\n', '      omitted-shizuku:\n')
        with self.assertRaisesRegex(ValueError, 'workflow input'):
            self.check()

    def test_missing_identity_assignment(self):
        self.replace(checker.FINGERPRINT, 'printf -v "$field" ', ':')
        with self.assertRaisesRegex(ValueError, 'fingerprint assignment'):
            self.check()

    def test_missing_identity_serialization(self):
        self.replace('src/ci/selection_variant.sh', '"module.bcr=${SELECTION_MODULE_BCR}"', '"omitted=true"')
        with self.assertRaisesRegex(ValueError, 'fingerprint assignment/serialization'):
            self.check()

    def test_missing_required_identity_field(self):
        self.replace('src/ci/selection_variant.sh', '    SELECTION_MODULE_BCR\n', '')
        with self.assertRaisesRegex(ValueError, 'required fingerprint'):
            self.check()

    def test_missing_health_registration(self):
        self.replace('src/device/check_pdx235_modules.py', '("bcr", "ADDITIONALS[BCR]", bcr),', '("bcr", "OMITTED[BCR]", bcr),')
        with self.assertRaisesRegex(ValueError, 'health registration'):
            self.check()

    def test_missing_module_dispatch(self):
        self.replace(checker.PATCH_OTA, 'prepare_enabled_adapters', 'omitted_dispatch')
        with self.assertRaisesRegex(ValueError, 'argument dispatch'):
            self.check()

    def test_missing_patch_ota_source(self):
        self.replace('src/util_functions.sh', 'source "${_util_functions_source_dir}/patch_ota.sh" || return 1', ':')
        with self.assertRaisesRegex(ValueError, 'source src/patch_ota.sh'):
            self.check()

    def test_missing_adapter_preparation(self):
        self.replace(checker.PREPARATION, '! prepare_shizuku_module "${my_avbroot_setup}"', '! omitted_preparation "${my_avbroot_setup}"')
        with self.assertRaisesRegex(ValueError, 'local adapter preconditions'):
            self.check()

    def test_missing_catalog_composer(self):
        self.replace(checker.PREPARATION, 'compose_locked_inputs.py', 'removed_catalog_composer.py')
        with self.assertRaisesRegex(ValueError, 'combined locked catalog preparation'):
            self.check()

    def test_missing_extension_staging_boundary(self):
        self.replace(checker.PREPARATION, 'tools/modules/build_adapter_extension.py', 'removed_adapter_builder.py')
        with self.assertRaisesRegex(ValueError, 'trusted adapter extension staging'):
            self.check()

    def test_missing_extension_identity_input(self):
        self.replace(checker.FINGERPRINT, 'tools/modules/adapter_extension.json', 'tools/modules/removed.json')
        with self.assertRaisesRegex(ValueError, 'adapter extension selection identity'):
            self.check()

    def test_missing_composition_identity_input(self):
        self.replace(checker.FINGERPRINT, 'tools/modules/compose_locked_inputs.py', 'tools/modules/removed_composer.py')
        with self.assertRaisesRegex(ValueError, 'adapter extension selection identity'):
            self.check()

    def test_unbounded_catalog_minimum_api(self):
        self.replace('tools/modules/catalog/shizuku.toml', 'min_api = 24', 'min_api = 1')
        with self.assertRaisesRegex(ValueError, 'build/install minimum API'):
            self.check()

    def test_selected_modules_must_reach_the_locked_catalog(self):
        self.replace(checker.PREPARATION, 'selected_catalog_modules selected_modules', 'omitted selected_modules')
        with self.assertRaisesRegex(ValueError, 'locked catalog selection'):
            self.check()

    def test_missing_rom_policy(self):
        self.replace('src/rom_profiles.sh', 'grapheneos) ADDITIONALS[BCR]=false', 'grapheneos) :')
        with self.assertRaisesRegex(ValueError, 'GrapheneOS exclusion'):
            self.check()


if __name__ == '__main__':
    unittest.main()
