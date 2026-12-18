"""Generate macOS metadata in the build directory from VERSION.json."""
import argparse
from pathlib import Path
import plistlib
import shutil
import sys

MAC = Path(__file__).resolve().parent
ROOT = MAC.parents[1]
sys.path.insert(0, str(ROOT / 'scripts'))
from version import Version

RELEASE = Version.read()
VERSION = RELEASE.version
BUILD = str(RELEASE.build)
PACKAGE_VERSION = f'{VERSION}.{BUILD}'
BASENAME = f'Transcriball-{VERSION}-{BUILD}-AppleSilicon'


def render(source):
    return (source.read_text(encoding='utf-8')
            .replace('@VERSION@', VERSION)
            .replace('@BUILD@', BUILD)).encode('utf-8')


def check_bundle(info):
    if (info.get('CFBundleShortVersionString'), info.get('CFBundleVersion')) != (VERSION, BUILD):
        raise ValueError('Stale app version or build. Rebuild from VERSION.json.')


def bundle(app):
    contents = app / 'Contents'
    info = plistlib.loads((ROOT / 'apps/macos-manual/Info.plist').read_bytes())
    info.update(CFBundleShortVersionString=VERSION, CFBundleVersion=BUILD)
    (contents / 'Info.plist').write_bytes(plistlib.dumps(info))
    (contents / 'Resources/Notices.txt').write_bytes(render(MAC / 'Notices.txt'))


def installer(parts):
    root = ROOT / '.build/installer-base'
    if [p.name for p in root.iterdir()] != ['Transcriball.app']:
        raise ValueError('Unexpected files at package root')
    info = plistlib.loads((root / 'Transcriball.app/Contents/Info.plist').read_bytes())
    check_bundle(info)
    if not info.get('TranscriballEmbeddedRuntime'):
        raise ValueError('Missing embedded runtime')
    config = [dict(RootRelativeBundlePath='Transcriball.app', BundleIsRelocatable=False,
                   BundleHasStrictIdentifier=True, BundleIsVersionChecked=True,
                   BundleOverwriteAction='upgrade')]
    (parts / 'bundle.plist').write_bytes(plistlib.dumps(config))
    (parts / 'distribution.xml').write_bytes(render(MAC / 'distribution.xml'))
    resources = parts / 'resources'
    resources.mkdir(exist_ok=True)
    for resource in (MAC / 'resources').iterdir():
        if resource.suffix == '.html':
            (resources / resource.name).write_bytes(render(resource))
        elif resource.is_file() and not resource.name.startswith('.'):
            shutil.copyfile(resource, resources / resource.name)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action', choices=['basename', 'package-version', 'bundle', 'installer'])
    parser.add_argument('directory', nargs='?', type=Path)
    args = parser.parse_args()
    if args.action in ('bundle', 'installer'):
        if not args.directory:
            parser.error('Expected output directory')
        (bundle if args.action == 'bundle' else installer)(args.directory)
    else:
        print(BASENAME if args.action == 'basename' else PACKAGE_VERSION)
