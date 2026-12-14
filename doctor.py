"""Read-only checks for Mac and Workspaces dotfiles. Run with python3 -B."""

import json
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parent
HOME = Path.home()


def includes(path, source):
    if path.name == '.gitconfig':
        values = subprocess.run(['git', 'config', '--file', str(path), '--get-all', 'include.path'],
                                capture_output=True, text=True).stdout.splitlines()
    else:
        lines = (line.split() for line in path.read_text().splitlines())
        values = [words[1] for words in lines if len(words) > 1 and words[0].lower() == 'include']
    return any(Path(value).expanduser() == source for value in values)


def mac_checks():
    for name, package in (('.gitconfig', 'git'), ('.ssh/config', 'apps')):
        path = HOME / name
        source = ROOT / package / name
        if path.is_file() and path.samefile(source):
            yield 'OK', f'managed {path}'
        elif path.is_file() and includes(path, source):
            yield 'LOCAL', f'wrapper includes {source}'
        else:
            yield 'BROKEN', f'expected link or managed include in {path}'


def workspace_checks():
    for name in ('.bash_profile', '.bashrc', '.zshrc'):
        path = HOME / name
        if not path.is_file():
            yield 'BROKEN', f'missing {path}'
        elif path.is_symlink():
            yield 'DRIFT', f'{path} is still linked; preserve changes before refresh'
        elif '# dotfiles: shell entry' not in path.read_text().splitlines():
            yield 'UNKNOWN', f'no managed shell marker in {path}'
        else:
            yield 'OK', f'local shell entry {path}'
    status = HOME / '.local/state/dotfiles/install.status'
    if not status.exists():
        yield 'UNKNOWN', 'no deferred installation status'
        return
    state = json.loads(status.read_text())['state']
    yield {'failed': 'BROKEN', 'succeeded': 'OK'}.get(state, 'UNKNOWN'), f'last deferred install: {state}'


def main():
    failed = False
    portable = HOME / '.gitconfig.portable'
    if not portable.is_file() or not portable.samefile(ROOT / 'git/.gitconfig.portable'):
        print('BROKEN  missing or misdirected portable Git config')
        failed = True
    if (HOME / '.config/herdr/config.toml').is_symlink():
        print('DRIFT   check retired terminal configuration link')
    for status, msg in mac_checks() if sys.platform == 'darwin' else workspace_checks():
        print(f'{status:7} {msg}')
        failed |= status == 'BROKEN'
    return int(failed)


if __name__ == '__main__':
    try:
        sys.exit(main())
    except (OSError, ValueError, KeyError, TypeError) as error:
        sys.exit(f'BROKEN  cannot inspect dotfiles: {error}')
