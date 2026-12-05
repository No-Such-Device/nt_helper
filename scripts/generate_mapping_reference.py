"""Generate the two mapping-version statements from the validated fixture."""
import argparse
import json
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]
FIXTURE = ROOT / 'test/fixtures/protocol/mapping_versions.json'
REFERENCE = ROOT / 'docs/SYSEX_REFERENCE.md'


def load_versions(path=FIXTURE):
    value = json.loads(path.read_text())
    if not isinstance(value, dict) or set(value) != {
            'schema_version', 'parameter_mapping_version',
            'performance_page_mapping_version', 'provenance'}:
        raise ValueError('unexpected mapping fixture keys')
    if type(value['schema_version']) is not int or value['schema_version'] != 1:
        raise ValueError('unsupported mapping fixture schema')
    for key in ('parameter_mapping_version', 'performance_page_mapping_version'):
        if type(value[key]) is not int or not 1 <= value[key] <= 127:
            raise ValueError('mapping versions must be nonzero MIDI-safe integers')
    provenance = value['provenance']
    if (not isinstance(provenance, dict)
            or set(provenance) != {'reference', 'source_commit', 'source_sha256'}
            or provenance['reference'] != 'docs/SYSEX_REFERENCE.md'
            or not isinstance(provenance['source_commit'], str)
            or not re.fullmatch(r'[0-9a-f]{40}', provenance['source_commit'])
            or not isinstance(provenance['source_sha256'], str)
            or not re.fullmatch(r'[0-9a-f]{64}', provenance['source_sha256'])):
        raise ValueError('missing source provenance')
    return value


def render(reference, versions):
    replacements = [
        (r'^\*\*Mapping version\*\*.*$',
         f"**Mapping version** is currently `{versions['parameter_mapping_version']}`. "
         'The version field controls which optional fields are present.'),
        (r'^\| `mappingVersion` \| Performance page mapping protocol version.*$',
         '| `mappingVersion` | Performance page mapping protocol version '
         f"(`{versions['performance_page_mapping_version']}`) |"),
    ]
    for pattern, text in replacements:
        reference, count = re.subn(pattern, lambda _: text, reference, flags=re.MULTILINE)
        if count != 1:
            raise ValueError('expected exactly one reference statement per version')
    return reference


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--check', action='store_true')
    args = parser.parse_args()
    original = REFERENCE.read_text()
    generated = render(original, load_versions())
    if args.check:
        if original != generated:
            raise SystemExit('mapping reference is stale')
    else:
        REFERENCE.write_text(generated)


if __name__ == '__main__':
    main()
