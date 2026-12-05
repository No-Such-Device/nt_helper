"""SANITIZER-002: structural metadata handling, preserving all candidate source."""
import ast
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
import audit_evidence as h


HEADER = 'diff --git a/lib/a.dart b/lib/a.dart\n'
INDEX = 'index 1234abcd..5678abcd 100644\n'
FILES = '--- a/lib/a.dart\n+++ b/lib/a.dart\n'
PATCH = HEADER + FILES + '@@ -1 +1 @@\n-old\n+new\n'
ALLOWED = ['lib/a.dart', 'test/preset_browser*.dart']


class SanitizerTests(unittest.TestCase):
    def test_selected_functions_match_the_frozen_subset(self):
        root = Path(__file__).resolve().parents[1]
        manifest = json.loads((root / 'docs/reports/agent-context/frozen-tooling.json').read_text())
        source = (root / 'scripts/audit_evidence.py').read_text()
        actual = {node.name: hashlib.sha256(ast.get_source_segment(source, node).encode()).hexdigest()
                  for node in ast.parse(source).body if isinstance(node, ast.FunctionDef)}
        self.assertEqual(actual, manifest['selected_function_sha256'])

    def test_legitimate_index_source_preserved_exactly(self):
        body = (' final index = depth(position);\n'
                ' return index == null ? null : selectedAt(index);\n'
                '-final index = siblings.indexWhere(old);\n'
                '+final index = siblings.indexWhere(next);\n'
                '+const text = "index 1234abcd..5678abcd 100644";\n'
                '+// From index Binary files GIT binary patch Submodule\n')
        raw = HEADER + INDEX + FILES + '@@ -1,3 +1,5 @@\n' + body
        self.assertEqual(h.sanitize_diff(raw, ALLOWED, ['private-condition-root']), raw.replace(INDEX, ''))
        h.validate_diff(raw.replace(INDEX, ''), ALLOWED)

    def test_header_looking_hunk_content_is_source_not_metadata(self):
        body = ('--- a/AGENTS.md\n+++ b/AGENTS.md\n'
                ' index 1234abcd..5678abcd 100644\n'
                '+GIT binary patch\n+Binary files a and b differ\n')
        raw = HEADER + INDEX + FILES + '@@ -1,2 +1,4 @@\n' + body
        self.assertEqual(h.sanitize_diff(raw, ALLOWED, []), raw.replace(INDEX, '', 1))

    def test_real_index_stripped_only_in_metadata_position(self):
        raw = HEADER + INDEX + FILES + '@@ -1 +1 @@\n-old\n+new\n'
        self.assertEqual(h.sanitize_diff(raw, ALLOWED, []), PATCH)
        for bad in [raw, PATCH + INDEX, HEADER + INDEX + INDEX + PATCH[len(HEADER):],
                    HEADER + 'index private-condition-root\n' + PATCH[len(HEADER):]]:
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                h.validate_diff(bad, ALLOWED)
        for bad in [PATCH + INDEX, HEADER + INDEX + INDEX + PATCH[len(HEADER):],
                    HEADER + 'index private-condition-root\n' + PATCH[len(HEADER):]]:
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                h.sanitize_diff(bad, ALLOWED, [])

    def test_actual_metadata_binary_and_provenance_rejected(self):
        for marker in ['GIT binary patch', 'Binary files a and b differ', 'Submodule lib/a.dart',
                       'From ' + 'ab' * 20, 'commit ' + 'ab' * 20, 'branch work',
                       'condition A', 'rename from AGENTS.md', 'old mode 100644', 'new mode 120000']:
            for bad in [marker + '\n' + PATCH, PATCH + marker + '\n',
                        HEADER + marker + '\n' + PATCH[len(HEADER):]]:
                with self.subTest(marker=marker), self.assertRaises(ValueError):
                    h.sanitize_diff(bad, ALLOWED, [])

    def test_file_allowlist_and_matching_headers_enforced(self):
        for bad in [PATCH.replace('lib/a.dart', 'AGENTS.md'), PATCH.replace('lib/a.dart', '/tmp/a.dart'),
                    PATCH.replace('lib/a.dart', '../lib/a.dart'), PATCH.replace('lib/a.dart', 'lib/a.dart\tprivate'),
                    PATCH.replace('+++ b/lib/a.dart', '+++ b/test/preset_browser_test.dart'),
                    PATCH.replace('diff --git a/lib/a.dart b/lib/a.dart', 'diff --git a/lib/a.dart b/test/preset_browser_test.dart'),
                    PATCH.replace('--- a/lib/a.dart\n+++ b/lib/a.dart', '--- /dev/null\n+++ /dev/null')]:
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                h.sanitize_diff(bad, ALLOWED, [])

    def test_provenance_in_source_rejected_without_rewriting(self):
        for marker in ['private-condition-root', 'feat/private-branch', 'condition_label=A',
                       '/private/tmp/private-source', 'ab' * 20]:
            with self.subTest(marker=marker), self.assertRaisesRegex(ValueError, 'private provenance'):
                h.sanitize_diff(PATCH.replace('+new', '+// ' + marker), ALLOWED, [marker])

    def test_incomplete_or_excess_hunk_body_rejected(self):
        for bad in [PATCH.replace('@@ -1 +1 @@', '@@ -1,2 +1 @@'), PATCH + '+extra\n',
                    PATCH.replace('@@ -1 +1 @@', '@@ -0,0 +0,0 @@'), HEADER + FILES,
                    PATCH + HEADER, PATCH.replace('@@ -1 +1 @@\n', '')]:
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                h.validate_diff(bad, ALLOWED)

    def test_new_deleted_and_no_newline_git_patches_preserve_bytes(self):
        cases = [HEADER + 'new file mode 100644\n' + INDEX + '--- /dev/null\n+++ b/lib/a.dart\n@@ -0,0 +1 @@\n+new\n',
                 HEADER + 'deleted file mode 100644\n' + INDEX + '--- a/lib/a.dart\n+++ /dev/null\n@@ -1 +0,0 @@\n-old\n',
                 HEADER + INDEX + FILES + '@@ -1 +1 @@\n-old\n\\ No newline at end of file\n+new\n\\ No newline at end of file\n']
        for raw in cases:
            with self.subTest(raw=raw):
                self.assertEqual(h.sanitize_diff(raw, ALLOWED, []), raw.replace(INDEX, ''))

    def test_patch_reconstruction_preserves_dart_bytes(self):
        before = b'final index = depth(position);\n// index context\n'
        after = b'final index = siblings.indexWhere(next);\n// index context\nconst text = "index ";'
        with tempfile.TemporaryDirectory(prefix='sanitizer-002-') as d:
            root = Path(d); (root/'lib').mkdir(); f = root/'lib/a.dart'
            h.git(root, 'init', '-q'); f.write_bytes(before); h.git(root, 'add', '.')
            f.write_bytes(after)
            raw = h.git(root, 'diff', '--no-ext-diff', '--no-textconv').decode()
            cleaned = h.sanitize_diff(raw, ALLOWED, [])
            self.assertEqual(cleaned, ''.join(line for line in raw.splitlines(True) if not line.startswith('index ')))
            f.write_bytes(before)
            subprocess.run(['git', '-C', d, 'apply', '-'], input=cleaned.encode(), check=True)
            self.assertEqual(f.read_bytes(), after)


if __name__ == '__main__':
    unittest.main()
