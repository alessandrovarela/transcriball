"""Read the product version and prepare release notes without publishing anything."""
import argparse
from dataclasses import dataclass
import json
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]
CORE = r'(?:0|[1-9][0-9]*)'
SEMVER = rf'{CORE}\.{CORE}\.{CORE}'


@dataclass(frozen=True)
class Version:
    version: str
    build: int

    def __post_init__(self):
        if not isinstance(self.version, str) or not re.fullmatch(SEMVER, self.version):
            raise ValueError('Expected a numeric MAJOR.MINOR.PATCH version without leading zeros')
        if type(self.build) is not int or self.build <= 0:
            raise ValueError('Build must be a positive integer')

    @classmethod
    def read(cls, path=ROOT / 'VERSION.json'):
        data = json.loads(path.read_text(encoding='utf-8'))
        if not isinstance(data, dict) or set(data) != {'version', 'build'}:
            raise ValueError('VERSION.json must contain only version and build')
        return cls(**data)

    @property
    def tag(self):
        return 'v' + self.version

    @property
    def heading(self):
        return f'## {self.version} (build {self.build})'

    @property
    def numbers(self):
        return tuple(map(int, self.version.split('.')))

    def bump(self, level):
        index = ('major', 'minor', 'patch').index(level)
        parts = list(self.numbers)
        parts[index] += 1
        for i in range(index + 1, len(parts)):
            parts[i] = 0
        return Version('.'.join(map(str, parts)), self.build + 1)


def release_notes(current, changelog):
    """Validate the most recent recorded release and return the current section."""
    sections = re.split(r'(?m)^## ', changelog)[1:]
    if not sections:
        raise ValueError('Missing changelog sections')
    heading, _, body = sections[0].partition('\n')
    pending = heading == 'Unreleased'
    if not pending and '## ' + heading != current.heading:
        raise ValueError('Expected Unreleased or the current release as the first section')
    if len(sections) > 1:
        match = re.match(rf'({SEMVER}) \(build ([1-9][0-9]*)\)(?:\s|$)', sections[1])
        if not match:
            raise ValueError('Invalid previous release heading')
        previous = Version(match[1], int(match[2]))
        if current.numbers <= previous.numbers or current.build <= previous.build:
            raise ValueError('Version and build must both increase after a release')
    return body.strip()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('command', nargs='?', default='show',
                        choices=['show', 'tag', 'notes', 'finalize', 'bump'])
    parser.add_argument('level', nargs='?', choices=['patch', 'minor', 'major'])
    args = parser.parse_args()
    if (args.command == 'bump') != bool(args.level):
        parser.error('Specify patch, minor or major only with bump')
    path = ROOT / 'CHANGELOG.md'
    try:
        current = Version.read()
        log = path.read_text(encoding='utf-8')
        notes = release_notes(current, log)
    except (ValueError, OSError) as error:
        parser.error(str(error))
    if args.command == 'show':
        print(f'{current.version} (build {current.build})')
    elif args.command == 'tag':
        print(current.tag)
    elif args.command == 'bump':
        if '## Unreleased' in log.splitlines():
            parser.error('Finalize the current release before opening the next one')
        new = current.bump(args.level)
        (ROOT / 'VERSION.json').write_text(json.dumps(vars(new), indent=2) + '\n', encoding='utf-8')
        path.write_text(log.replace(current.heading, '## Unreleased\n\n' + current.heading, 1), encoding='utf-8')
        print(f'{new.version} (build {new.build})')
    elif not notes:
        parser.error('Add release notes to CHANGELOG.md first')
    elif args.command == 'notes':
        print(notes)
    else:
        path.write_text(log.replace('## Unreleased\n', current.heading + '\n', 1), encoding='utf-8')
        print(f'{current.version} (build {current.build})')


if __name__ == '__main__':
    main()
