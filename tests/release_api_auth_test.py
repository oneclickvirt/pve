"""Keep PVE runtime-guest metadata requests inside GitHub's authenticated quota."""
import ast
import io
from pathlib import Path
import sys
import urllib.error
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'dockerfiles'))
from release_guest import release_by_tag
from release_assets import Publisher


class ReleaseApiAuthTests(unittest.TestCase):
    def test_inline_runtime_guest_download_imports_urllib(self):
        build_script = Path(__file__).resolve().parents[1] / 'dockerfiles' / 'build-modern.sh'
        source = build_script.read_text()
        inline = source.split("<<'PY'\n", 1)[1].split('\nPY\n', 1)[0]
        tree = ast.parse(inline)
        imported_roots = {
            alias.asname or alias.name.split('.')[0]
            for node in ast.walk(tree) if isinstance(node, ast.Import)
            for alias in node.names
        }
        references_urllib = any(
            isinstance(node, ast.Name) and node.id == 'urllib'
            for node in ast.walk(tree)
        )

        self.assertTrue(references_urllib)
        self.assertIn('urllib', imported_roots)

    def test_release_metadata_request_uses_bearer_credential(self):
        class Response:
            def __enter__(self):
                return self

            def __exit__(self, *_):
                return False

            def read(self):
                return b'{"assets": []}'

        with patch('release_assets.urllib.request.urlopen', return_value=Response()) as urlopen:
            value = Publisher('oneclickvirt/pve_kvm_images', 'test-token').request(
                '/repos/oneclickvirt/pve_kvm_images/releases/tags/alpine')

        self.assertEqual(value, {'assets': []})
        request = urlopen.call_args.args[0]
        self.assertEqual(request.get_header('Authorization'), 'Bearer test-token')
        self.assertEqual(request.get_header('Accept'), 'application/vnd.github+json')
        self.assertIn('_ci_read=', request.full_url)

    def test_runtime_guest_lookup_uses_available_workflow_credential(self):
        expected = {'assets': [{'name': 'alpine3.22.qcow2'}]}
        with patch('release_guest.Publisher') as publisher:
            publisher.return_value.request.return_value = expected
            result = release_by_tag('alpine', 'workflow-token')

        self.assertEqual(result, expected)
        publisher.assert_called_once_with('oneclickvirt/pve_kvm_images', 'workflow-token')
        publisher.return_value.request.assert_called_once_with(
            '/repos/oneclickvirt/pve_kvm_images/releases/tags/alpine')

    def test_anonymous_rate_limit_has_a_recovery_message(self):
        error = urllib.error.HTTPError(
                'https://api.github.com/repos/oneclickvirt/pve_kvm_images/releases/tags/alpine', 403,
                'Forbidden', {}, io.BytesIO(b'{"message":"API rate limit exceeded"}'))
        with patch('release_guest.urllib.request.urlopen', side_effect=error):
            with self.assertRaisesRegex(RuntimeError, 'Set GH_TOKEN or GITHUB_TOKEN'):
                release_by_tag('alpine')


if __name__ == '__main__':
    unittest.main()
