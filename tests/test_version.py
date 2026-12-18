"""Version changes and release metadata must work outside the developer checkout."""
from pathlib import Path
import json
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'scripts'))
from version import Version, release_notes


class ReleaseTests(unittest.TestCase):
    def test_current_release(self):
        release_notes(Version.read(), (ROOT / 'CHANGELOG.md').read_text())

    def test_semver_and_build(self):
        version = Version('0.9.12', 123)
        self.assertEqual(version.bump('patch'), Version('0.9.13', 124))
        self.assertEqual(version.bump('minor'), Version('0.10.0', 124))
        self.assertEqual(version.bump('major'), Version('1.0.0', 124))
        for invalid in ['v1.0.0', '1.0', '1.2.03', '1.0.0-beta', '1.0.0+17', '1.2.-1']:
            with self.assertRaises(ValueError):
                Version(invalid, 124)
        for build in [True, 0, -1, '123', 1.5]:
            with self.assertRaises(ValueError):
                Version('1.0.0', build)

    def test_regressions(self):
        changelog = '## Unreleased\n\n- New\n\n## 0.9.12 (build 123) · Private test\n\n- Old\n'
        self.assertEqual(release_notes(Version('0.10.0', 124), changelog), '- New')
        for version in [Version('0.9.12', 124), Version('0.9.8', 124), Version('0.10.0', 123)]:
            with self.assertRaises(ValueError):
                release_notes(version, changelog)

    def test_end_to_end(self):
        with tempfile.TemporaryDirectory(prefix='release test ') as folder:
            root = Path(folder)
            for name in ['scripts/version.py', 'apps/macos-manual/Info.plist']:
                (root / name).parent.mkdir(parents=True)
                shutil.copyfile(ROOT / name, root / name)
            shutil.copytree(ROOT / 'packaging/macos', root / 'packaging/macos')
            version = root / 'VERSION.json'
            version.write_text(json.dumps({'version': '0.9.12', 'build': 123}))
            changelog = root / 'CHANGELOG.md'
            changelog.write_text('# Changelog\n\n## Unreleased\n\n- Fix\n\n## 0.9.11 (build 122)\n\n- Older\n')

            def cli(*args, script='scripts/version.py', fail=False):
                p = subprocess.run([sys.executable, '-B', root / script, *args], capture_output=True, text=True)
                self.assertEqual(p.returncode != 0, fail, p.stderr)
                return p.stdout.strip()

            def mac(*args, **kwargs):
                return cli(*args, script='packaging/macos/release.py', **kwargs)

            self.assertEqual(cli('tag'), 'v0.9.12')
            self.assertEqual(cli('notes'), '- Fix')
            cli('bump', 'minor', fail=True)
            cli('finalize')
            self.assertEqual(cli('notes'), '- Fix')
            cli('bump', 'minor')
            self.assertEqual(cli('tag'), 'v0.10.0')
            self.assertIn('## 0.9.12 (build 123)\n\n- Fix', changelog.read_text())
            self.assertEqual(changelog.read_text().count('## Unreleased'), 1)
            cli('notes', fail=True)
            cli('finalize', fail=True)
            cli('bump', 'patch', fail=True)
            self.assertEqual(cli('show'), '0.10.0 (build 124)')
            self.assertEqual(mac('basename'), 'Transcriball-0.10.0-124-AppleSilicon')
            self.assertEqual(mac('package-version'), '0.10.0.124')
            app = root / '.build/installer-base/Transcriball.app'
            (app / 'Contents/Resources').mkdir(parents=True)
            mac('bundle', app)
            plist = app / 'Contents/Info.plist'
            info = plistlib.loads(plist.read_bytes())
            self.assertEqual(info['CFBundleVersion'], '124')
            self.assertEqual(info['CFBundleShortVersionString'], '0.10.0')
            self.assertIn('0.10.0 (124)', (app / 'Contents/Resources/Notices.txt').read_text())
            parts = root / 'parts'
            parts.mkdir()
            info['TranscriballEmbeddedRuntime'] = True
            plist.write_bytes(plistlib.dumps(info))
            mac('installer', parts)
            dist = ET.parse(parts / 'distribution.xml')
            self.assertEqual(dist.findtext('title'), 'Transcriball 0.10.0')
            self.assertEqual(dist.find("pkg-ref[@id='app.transcriball.private.mac'][@version]").get('version'), '0.10.0.124')
            for name in ['welcome.html', 'done.html']:
                self.assertIn('0.10.0', (parts / 'resources' / name).read_text())
            version.write_text(json.dumps({'version': '0.10.0', 'build': 125}))
            mac('installer', parts, fail=True)


if __name__ == '__main__':
    unittest.main()
