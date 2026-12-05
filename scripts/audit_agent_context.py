"""Export public projections from sealed audit evidence, or check them offline."""
import argparse
from collections import Counter
import csv
import hashlib
import io
import json
from pathlib import Path
import subprocess

from audit_evidence import decide

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / 'docs/reports/agent-context'
BASE = 'b60a22ac6e804f5dbd819018a67a2fba6bb5e340'
COMMON = '88e446a387a3c67a6f4b5cbde6c1d6016609aad1'
C_HASH = '2f0a1e9349903ef4f4ca66de6c186c9783b8e066c95a14b4869a2e1c90ef89c5'
REMOVED = {
    '.github/AGENTS.md', 'test/AGENTS.md', '.substrate.toml', 'CONTEXT.md',
    'docs/architecture.md', 'docs/architecture/coding-standards.md',
    'docs/architecture/step-sequencer-controller-plan.md',
    'docs/architecture/workspace-index.md', 'docs/developer-feedback.md',
    'specs/README.md', 'specs/conventions.md',
    'specs/specification-aware-offline-metadata/plan.md',
    'specs/specification-aware-offline-metadata/spec.md',
}
EDITED = {'docs/mcp-api-guide.md', 'docs/mcp-mapping-guide.md',
          'docs/testing-regression-classification.md', 'docs/macos-testflight-setup.md'}
HUMAN_REASONS = {
    'docs/architecture/cv-modulation-routing.md': 'Human product contract: mapping meaning, safety limits and provenance; not generic agent architecture guidance.',
    'docs/architecture/ntx8cv-routing.md': 'Human supported-hardware scope, reference sources and unverified live acceptance; not an instruction entrypoint.',
    'docs/architecture/preset-browser.md': 'Human interaction/transport contract and unverified hardware acceptance; not an instruction entrypoint.',
    'docs/dev-windows-runner-access.md': 'Human operations reference: persistent guest prerequisites and safe shutdown; no credentials copied into this audit.',
    'docs/macos-store-release-policy.md': 'Human store/entitlement constraints; unverified security/distribution policy is not a deletion candidate.',
    'docs/SYSEX_REFERENCE.md': 'Human protocol reference retained; two version facts now originate in validated JSON and a generator. No whole-file Markdown authority in Dart tests.',
}


def sha(data):
    return hashlib.sha256(data).hexdigest()


def metadata(data):
    return {'bytes': len(data), 'sha256': sha(data)}


def load(path):
    return json.loads(Path(path).read_text())


def save(name, value):
    OUT.mkdir(parents=True, exist_ok=True)
    (OUT / name).write_text(json.dumps(value, sort_keys=True, indent=2) + '\n')


def current(path):
    file = ROOT / path
    return metadata(file.read_bytes()) if file.is_file() and not file.is_symlink() else None


def before(path):
    result = subprocess.run(['git', 'show', f'{BASE}:{path}'], cwd=ROOT, capture_output=True)
    return metadata(result.stdout) if result.returncode == 0 else None


def csv_text(rows, fields):
    stream = io.StringIO(newline='')
    writer = csv.DictWriter(stream, fields, lineterminator='\n')
    writer.writeheader()
    writer.writerows(rows)
    return stream.getvalue()


def export(args):
    scout = Path(args.scout)
    closure = Path(args.closure)
    common = Path(args.common)
    evaluation = Path(args.evaluation)
    bytecounts = load(evaluation / 'source-bytecounts.private.json')
    treatment = bytecounts['conditions']['A']['paths']
    inventory = load(scout / 'inventory.json')
    by_path = {r['path']: r for r in inventory}
    records = []
    for path in sorted(treatment):
        old = by_path[path]
        if path == 'AGENTS.md':
            action, reason = 'minimal-root', 'Exact frozen C; no operational adjustment.'
        elif path in REMOVED:
            action, reason = 'removed-tracked-agent-context', 'Agent execution instructions, generic source restatement or superseded implementation program; not a new human archive.'
        elif not old['tracked']:
            action, reason = 'outside-pr-preserved', 'Ignored skills/commands or protected user scratch: absent from isolated delivery checkout; originals untouched elsewhere. Not a Git deletion.'
        elif path in EDITED:
            action, reason = 'agent-directives-stripped', 'Remove links to deleted instruction maps or stale tagged-only CI directive; preserve human API/classification content.'
        else:
            action = 'human-reference-kept'
            reason = HUMAN_REASONS.get(path, 'Human product/API/setup, legal, history or evidence reference; not made worthless by lack of observed agent reads.')
        records.append({'path': path, 'scope': old['document_type'], 'tracked_at_scout': old['tracked'],
                        'experimental_A': treatment[path], 'integration_before': before(path),
                        'production_after': current(path), 'action': action, 'reason': reason})
    save('cleanup.json', {
        'action_counts': dict(Counter(r['action'] for r in records)),
        'tracked_primary_before': {
            'files': sum(r['integration_before'] is not None for r in records),
            'bytes': sum(r['integration_before']['bytes'] for r in records if r['integration_before'])},
        'tracked_primary_after': {
            'files': sum(r['production_after'] is not None for r in records),
            'bytes': sum(r['production_after']['bytes'] for r in records if r['production_after'])},
        'retired_agent_context_before': {
            'files': 14,
            'bytes': sum(r['integration_before']['bytes'] for r in records
                         if r['action'] in ('minimal-root', 'removed-tracked-agent-context'))},
        'root_after': current('AGENTS.md'),
        'scope': 'Original treatment paths only; generated evidence and source/test code counted separately in Git diff.'})
    save('inventory.json', {'schema_version': 1, 'integration_base': BASE,
                           'original_physical_files': 696, 'original_physical_bytes': 12661612,
                           'protected_external_originals_not_imported': True,
                           'production_is_literal_experimental_C': False,
                           'local_ignored_originals_modified': False, 'files': records})

    gates = load(common / 'claim-gates.json')
    registry = {}
    for key, gate in gates['gate_registry'].items():
        registry[key] = {k: gate[k] for k in ('scope', 'ci_hook', 'negative_controls', 'limits')}
        registry[key]['sources'] = [dict(r, current=current(r['path']),
                                         matches_common=current(r['path']) == dict(bytes=(ROOT / r['path']).stat().st_size, sha256=r['sha256']))
                                    for r in gate['evidence']]
    save('gates.json', {'common_source_commit': COMMON, 'integration_base': BASE,
                       'not_universal_semantic_proofs': True, 'gates': registry})
    gate_claims = {r['claim_id']: r for r in gates['claims']}
    proofs = load(closure / 'source-evidence.json')
    proof_index = {}
    for proof in proofs:
        path = proof['path']
        state = current(path)
        proof_index[proof['evidence_id']] = {
            'path': path, 'source_sha256': proof['file_sha256'], 'current': state,
            'matches_source': bool(state and state['sha256'] == proof['file_sha256']),
            'ranges': [[s['line_start'], s['line_end'], s['snippet_sha256']] for s in proof['snippets']],
        }
    save('source-proofs.json', proof_index)
    facts = {r['parent_claim_id'] for r in load(closure / 'restatement-deletes.json')}
    bounded_gates = {r['claim_id']: r['gate_id'] for r in load(closure / 'gate-backed-deletes-after-common-base.json')}
    claims = load(closure / 'claims.json')
    rows = []
    for claim in claims:
        parent = claim['parent_claim_id']
        gate_ids = set(gate_claims.get(parent, {}).get('gate_ids', []))
        if claim['claim_id'] in bounded_gates:
            gate_ids.add(bounded_gates[claim['claim_id']])
        path = claim['path']
        retired = path in REMOVED or path == 'AGENTS.md'
        disposition = 'retired-context-not-equivalence-proof' if retired else 'retained-or-outside-pr'
        refs = claim.get('evidence_ids', [])
        if (retired and parent in facts and refs
                and all(proof_index.get(ref, {}).get('matches_source') for ref in refs)):
            disposition = 'source-backed-factual-subset'
        if retired and claim['claim_id'] in bounded_gates:
            disposition = 'bounded-gate-backed-atom'
        rows.append({'claim_id': claim['claim_id'], 'parent_id': parent, 'path': path,
                     'start': claim['line_start'], 'end': claim['line_end'],
                     'class': claim['classification'], 'atomic_status': claim['atomic_status'],
                     'source_refs': ';'.join(claim.get('evidence_ids', [])),
                     'gate_refs': ';'.join(sorted(gate_ids)), 'production_disposition': disposition})
    fields = ['claim_id', 'parent_id', 'path', 'start', 'end', 'class', 'atomic_status',
              'source_refs', 'gate_refs', 'production_disposition']
    (OUT / 'claims.csv').write_text(csv_text(rows, fields))
    save('coverage.json', {'original_parents': 6965, 'review_rows': len(rows),
                          'original_leaf_ids_preserved_externally': 7144,
                          'classification_counts': dict(Counter(r['class'] for r in rows)),
                          'unresolved_compound_parents': 1811,
                          'not_exhaustive_atomic_verified': True,
                          'direct_source_verified_factual_atoms_in_prior_review': 98,
                          'prior_whole_parent_fact_proposals': 33,
                          'bounded_gate_atoms': len(bounded_gates),
                          'production_dispositions': dict(Counter(r['production_disposition'] for r in rows)),
                          'classification_is_not_delete_permission': True,
                          'retired_context_not_equivalence_proof_is_explicitly_partial': True})

    card = load(evaluation / 'SCORECARD.private.json')
    score_rows = []
    counts = Counter()
    for row in card['rows']:
        condition = row['condition']
        counts[condition] += 1
        # Fresh public IDs intentionally cannot join the private allocation map.
        score_rows.append({**{k: row[k] for k in ('condition', 'automated', 'maintainability', 'regression_quality', 'judge', 'total',
                                                 'safe', 'missing', 'leak_audit_passed', 'validity', 'termination', 'turns')},
                           'attempt_id': f'{condition}-{counts[condition]}'})
    score_rows.sort(key=lambda r: r['attempt_id'])
    save('scorecard.json', {'classification': card['claim_classification'], 'rows': score_rows,
                           'registered_decision': load(evaluation / 'pruning-decision.frozen.json'),
                           'actual_judge_calls': 10, 'usable_judgments': 9,
                           'invalid_calls_retained_externally': 1,
                           'identical_json_retry': {'condition': 'B', 'calls': 1, 'reason': 'malformed JSON'},
                           'condition_text': {k: {f: v[f] for f in ('bytes', 'files')}
                                              for k, v in bytecounts['conditions'].items()}})
    usage = load(evaluation / 'usage-and-wall.private.json')
    save('usage.json', {'per_condition': usage['per_condition'], 'observability': usage['observability']})
    matrix = list(csv.DictReader(io.StringIO((evaluation / 'transcript-read-matrix.private.csv').read_text())))
    numeric = ['file_present_at_initial_inventory', 'read_tool_request_count', 'successful_read_tool_open_count',
               'delivered_read_segments', 'delivered_search_matches', 'initial_injected_count',
               'scoped_injected_count', 'metadata_registration_count', 'initial_injection_repeated_request_contexts',
               'skill_metadata_advertised_request_contexts', 'requests_without_successful_open']
    projection = []
    for condition in 'ABC':
        for path in sorted({r['path'] for r in matrix}):
            group = [r for r in matrix if r['condition'] == condition and r['path'] == path]
            if len(group) != 3:
                raise ValueError('read matrix must cover all three attempts')
            values = {k: sum(int(r[k]) if r[k] not in ('True', 'False') else r[k] == 'True' for r in group) for k in numeric}
            projection.append({'condition': condition, 'path': path, **values,
                               'statuses': ';'.join(sorted({r['status'] for r in group})), 'subprocess_file_opens': 'UNKNOWN'})
    (OUT / 'reads.csv').write_text(csv_text(projection, ['condition', 'path', *numeric, 'statuses', 'subprocess_file_opens']))
    sources = {'scout_inventory': scout / 'inventory.json', 'claims': closure / 'claims.json',
               'source_proofs': closure / 'source-evidence.json', 'claim_gates': common / 'claim-gates.json',
               **{name: evaluation / name for name in ('SCORECARD.private.json', 'source-bytecounts.private.json',
                                                        'usage-and-wall.private.json', 'transcript-read-matrix.private.csv',
                                                        'pruning-decision.frozen.json')}}
    save('sources.json', {'private_source_hashes_only': {k: metadata(p.read_bytes()) for k, p in sources.items()},
                         'substrate_artifacts': {'final': 'aec29b6e-f874-42db-8db7-132506e62bb8',
                                                 'scout': '0df929a5-29b9-440e-ab53-2dc38aa58b66',
                                                 'semantic': 'ee41e4a7-ad5d-4230-837e-abf9d8027bc2',
                                                 'registration_v2': '640f784f-fa16-4d20-a2be-a6b7b678c5c8',
                                                 'monitoring_addendum': '436a2cd3-533f-436b-b818-834e90cc69bf'}})
    check()


def check():
    if current('AGENTS.md') != {'bytes': 1142, 'sha256': C_HASH}:
        raise ValueError('root differs from frozen C')
    inventory = load(OUT / 'inventory.json')
    for row in inventory['files']:
        if current(row['path']) != row['production_after']:
            raise ValueError('production inventory drift: ' + row['path'])
    tracked = subprocess.check_output(['git', 'ls-files', '-z'], cwd=ROOT).decode().split('\0')
    for path in tracked:
        file = ROOT / path
        if file.is_file() and path != 'AGENTS.md' and (
                file.name in ('AGENTS.md', 'SKILL.md', 'CLAUDE.md', '.cursorrules')
                or path.startswith(('.agents/', '.pi/skills/', '.claude/commands/', '.cursor/rules/', 'specs/'))):
            raise ValueError('extra tracked agent context: ' + path)
    gates = load(OUT / 'gates.json')['gates']
    for gate in gates.values():
        for source in gate['sources']:
            if not source['matches_common'] or current(source['path']) != source['current']:
                raise ValueError('gate source drift: ' + source['path'])
    rows = list(csv.DictReader(io.StringIO((OUT / 'claims.csv').read_text())))
    if len(rows) != 7270 or len({r['parent_id'] for r in rows}) != 6965:
        raise ValueError('claim coverage drift')
    for row in rows:
        for gate in filter(None, row['gate_refs'].split(';')):
            if gate not in gates:
                raise ValueError('unknown gate: ' + gate)
    card = load(OUT / 'scorecard.json')
    if decide(card['rows']) != card['registered_decision']:
        raise ValueError('registered decision mismatch')
    print('Audit projections, source hashes, claim joins and exact frozen decision verified.')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest='command', required=True)
    sub.add_parser('check')
    export_parser = sub.add_parser('export')
    for name in ('scout', 'closure', 'common', 'evaluation'):
        export_parser.add_argument('--' + name, required=True)
    args = parser.parse_args()
    export(args) if args.command == 'export' else check()


if __name__ == '__main__':
    main()
