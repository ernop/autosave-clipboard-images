#!/usr/bin/python3
"""One-time move of the old monthly clipboard folders (2026-may-images, 2026-may-txt, ...) into the
daily folders (2026-05-15-images, ...), by the same rule as clipboard_storage.archive_folder.

Moves never overwrite; a name already present in the day folder is reported and both files stay.
A monthly folder is removed once it is empty. Usage: split-monthly-clipboard-folders.py [--dry-run] [root]
"""

import re
import sys
from datetime import datetime
from pathlib import Path

from gi.repository import Gio

from clipboard_storage import archive_folder, ensure_directory

MONTHLY = re.compile(r'^\d{4}-(?:january|february|march|april|may|june|july|august|september'
                     r'|october|november|december)-(?:images|txt)$')


def split(root: Path, dry_run: bool) -> dict:
    now = datetime.now()
    result = {'moved': 0, 'folders': {}, 'removed': [], 'errors': []}
    for monthly in sorted(p for p in root.iterdir() if MONTHLY.match(p.name)):
        if monthly.is_symlink() or not monthly.is_dir():
            result['errors'].append(f'{monthly.name}: not a regular directory')
            continue
        for path in list(monthly.iterdir()):
            if path.is_symlink() or not path.is_file():
                continue
            try:
                folder = archive_folder(path.name, datetime.fromtimestamp(path.stat().st_mtime), now)
                if folder is None:
                    continue
                if not dry_run:
                    target = root / folder
                    ensure_directory(target)
                    Gio.File.new_for_path(str(path)).move(
                        Gio.File.new_for_path(str(target / path.name)),
                        Gio.FileCopyFlags.NOFOLLOW_SYMLINKS | Gio.FileCopyFlags.NO_FALLBACK_FOR_MOVE,
                        None, None)
                result['moved'] += 1
                result['folders'][folder] = result['folders'].get(folder, 0) + 1
            except Exception as exc:
                result['errors'].append(f'{monthly.name}/{path.name}: {exc}')
        if not dry_run and not any(monthly.iterdir()):
            monthly.rmdir()
            result['removed'].append(monthly.name)
    return result


if __name__ == '__main__':
    args = sys.argv[1:]
    dry_run = '--dry-run' in args
    roots = [a for a in args if a != '--dry-run']
    result = split(Path(roots[0]) if roots else Path.home() / 'Screenshots', dry_run)
    print(f"moved {result['moved']} files into {len(result['folders'])} day folders; "
          f"removed {len(result['removed'])} empty monthly folders")
    for error in result['errors']:
        print(error, file=sys.stderr)
    sys.exit(1 if result['errors'] else 0)
