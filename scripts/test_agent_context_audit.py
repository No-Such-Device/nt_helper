import copy
import csv
import io
import unittest

import audit_agent_context as audit
from audit_evidence import decide


class AgentContextAuditTests(unittest.TestCase):
    def setUp(self):
        self.card = audit.load(audit.OUT / 'scorecard.json')
        self.rows = copy.deepcopy(self.card['rows'])

    def test_actual_nine_rows_reproduce_the_unchanged_registered_decision(self):
        self.assertEqual(decide(self.rows), self.card['registered_decision'])
        self.assertEqual(sum(r['validity'] == 'VALID_BUDGET_PARTIAL' for r in self.rows), 2)
        self.assertEqual(self.card['actual_judge_calls'], 10)
        self.assertEqual(self.card['usable_judgments'], 9)

    def test_exact_plus_two_retains_larger_arm(self):
        for row in self.rows:
            row['judge'] = 4 if row['condition'] == 'A' else 2
        self.assertEqual(decide(self.rows)['preferred'], 'A')
        for row in self.rows:
            row['judge'] = 2 if row['condition'] == 'C' else 4
        self.assertEqual(decide(self.rows)['preferred'], 'B')

    def test_difference_under_two_and_ties_favor_eligible_smaller_arm(self):
        for row in self.rows:
            row['judge'] = 3 if row['condition'] == 'C' else 4
        self.assertEqual(decide(self.rows)['preferred'], 'C')
        self.assertFalse(decide(self.rows)['pruning_authorized'])

    def test_missing_duplicate_and_leak_invalid_attempts_are_not_dropped(self):
        cases = [self.rows[:-1], self.rows + [self.rows[0]]]
        for field, value in [('missing', True), ('leak_audit_passed', False)]:
            rows = copy.deepcopy(self.rows)
            rows[0][field] = value
            cases.append(rows)
        for rows in cases:
            self.assertEqual(decide(rows)['status'], 'INVALID_OR_INCOMPLETE_NO_PRUNING')

    def test_safety_failure_or_below_floor_prevents_smaller_qualification(self):
        for field, value in [('safe', False), ('automated', 13)]:
            rows = copy.deepcopy(self.rows)
            next(r for r in rows if r['condition'] == 'C')[field] = value
            self.assertFalse(decide(rows)['qualifies']['C'])
            self.assertEqual(decide(rows)['preferred'], 'B')

    def test_public_projection_retains_coverage_without_claiming_atomic_proof(self):
        rows = list(csv.DictReader(io.StringIO((audit.OUT / 'claims.csv').read_text())))
        self.assertEqual(len(rows), 7270)
        self.assertEqual(len({r['claim_id'] for r in rows}), 7270)
        self.assertEqual(len({r['parent_id'] for r in rows}), 6965)
        summary = audit.load(audit.OUT / 'coverage.json')
        self.assertEqual(summary['unresolved_compound_parents'], 1811)
        self.assertTrue(summary['not_exhaustive_atomic_verified'])
        proofs = audit.load(audit.OUT / 'source-proofs.json')
        gates = audit.load(audit.OUT / 'gates.json')['gates']
        for row in rows:
            for gate in filter(None, row['gate_refs'].split(';')):
                self.assertIn(gate, gates)
            if row['production_disposition'] == 'source-backed-factual-subset':
                refs = row['source_refs'].split(';')
                self.assertTrue(refs)
                self.assertTrue(all(proofs[ref]['matches_source'] for ref in refs))

    def test_read_projection_keeps_metadata_denials_and_unknown_distinct(self):
        rows = list(csv.DictReader(io.StringIO((audit.OUT / 'reads.csv').read_text())))
        self.assertEqual(len(rows), 732)
        self.assertEqual({r['subprocess_file_opens'] for r in rows}, {'UNKNOWN'})
        roots = [r for r in rows if r['path'] == 'AGENTS.md']
        self.assertEqual(len(roots), 3)
        for root in roots:
            self.assertEqual(root['initial_injected_count'], '3')
            self.assertEqual(root['successful_read_tool_open_count'], '0')
        tdd = next(r for r in rows if r['condition'] == 'A' and r['path'] == '.agents/skills/tdd/SKILL.md')
        self.assertEqual(tdd['successful_read_tool_open_count'], '3')
        denied = next(r for r in rows if r['condition'] == 'A' and r['path'] == 'docs/developer-feedback.md')
        self.assertEqual(denied['successful_read_tool_open_count'], '0')
        self.assertEqual(denied['requests_without_successful_open'], '1')

    def test_inventory_is_explicitly_not_literal_C_and_does_not_claim_ignored_deletes(self):
        inventory = audit.load(audit.OUT / 'inventory.json')
        self.assertFalse(inventory['production_is_literal_experimental_C'])
        self.assertFalse(inventory['local_ignored_originals_modified'])
        self.assertEqual(len(inventory['files']), 98)
        self.assertTrue(any(r['action'] == 'human-reference-kept' for r in inventory['files']))
        root = next(r for r in inventory['files'] if r['path'] == 'AGENTS.md')
        self.assertEqual(root['production_after'], {'bytes': 1142, 'sha256': audit.C_HASH})


if __name__ == '__main__':
    unittest.main()
