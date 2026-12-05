import json
from pathlib import Path
import tempfile
import unittest

import generate_mapping_reference as generator


class MappingReferenceTests(unittest.TestCase):
    def test_reference_is_generated_from_structured_versions(self):
        text = generator.REFERENCE.read_text()
        self.assertEqual(generator.render(text, generator.load_versions()), text)

    def test_stale_reference_is_repaired_not_treated_as_authority(self):
        text = generator.REFERENCE.read_text()
        stale = text.replace('**Mapping version** is currently `8`.',
                             '**Mapping version** is currently `7`.')
        self.assertNotEqual(stale, text)
        self.assertEqual(generator.render(stale, generator.load_versions()), text)

    def test_missing_or_duplicated_reference_statements_fail_closed(self):
        text = generator.REFERENCE.read_text()
        for invalid in ('', text + '\n**Mapping version** is currently `8`.\n'):
            with self.assertRaises(ValueError):
                generator.render(invalid, generator.load_versions())

    def test_schema_rejects_missing_extra_and_invalid_versions(self):
        original = generator.load_versions()
        invalids = [None, [], {}, {**original, 'unknown': 1},
                    {**original, 'schema_version': 2}, {**original, 'schema_version': True}]
        for key in ('parameter_mapping_version', 'performance_page_mapping_version'):
            for value in (True, 0, 128, '8', None):
                invalids.append({**original, key: value})
        invalids.extend({**original, 'provenance': provenance} for provenance in (
            None, {}, {**original['provenance'], 'source_sha256': 8},
        ))
        for invalid in invalids:
            with tempfile.TemporaryDirectory() as directory:
                path = Path(directory) / 'versions.json'
                path.write_text(json.dumps(invalid))
                with self.assertRaises(ValueError):
                    generator.load_versions(path)
