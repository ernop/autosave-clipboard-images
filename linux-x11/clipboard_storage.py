"""What the Linux X11 clipboard saver does not save, and its daily archive policy."""

from __future__ import annotations

import json
import re
import sys
import unicodedata
from datetime import datetime
from pathlib import Path

from gi.repository import Gio, GLib

ARCHIVE_DIR = 'archives'
IMAGES = {'png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp', 'tif', 'tiff', 'svg',
          'svg+xml', 'avif', 'heic', 'heif', 'ico', 'x-icon',
          'vnd.microsoft.icon', 'x-bmp', 'x-ms-bmp'}
COMPACT = re.compile(r'(?:^|_)(\d{4})(\d{2})(\d{2})_?(\d{2})(\d{2})(\d{2})(?:_[a-fA-F0-9]{64})?(?:-\d+)?$')
SCREENSHOT = re.compile(r'^Screenshot [Ff]rom (\d{4})-(\d{2})-(\d{2})')
DAILY_DIR = re.compile(r'^(\d{4})-(\d{2})-(\d{2})-(images|txt)$')
MOVE_FLAGS = Gio.FileCopyFlags.NOFOLLOW_SYMLINKS | Gio.FileCopyFlags.NO_FALLBACK_FOR_MOVE

# Short clips, keys and passwords are not saved (SPEC.md). The same rule is in
# gnome/clipboard-saver/secrets.js and windows/ClipboardStorage.ps1, which must
# agree on tests/secret-cases.json.
PASSWORD_MANAGER_HINT = 'x-kde-passwordManagerHint'
# No clip this short is kept: typed passwords usually are.
LONGEST_SKIPPED = 18
# Keys, tokens and credentials, anywhere in a clip. Every repetition has an upper bound, as in
# secrets.js, where an unbounded run over a clip of tens of megabytes throws.
KEYS = [re.compile(pattern) for pattern in (
    r'\bsk-[A-Za-z0-9_-]{20}',                                  # OpenAI, Anthropic
    r'\b[rs]k_(?:live|test)_[A-Za-z0-9]{16}',                   # Stripe
    r'\b(?:ghp|gho|ghs|ghu)_[A-Za-z0-9]{30}|github_pat_',       # GitHub
    r'\bglpat-[A-Za-z0-9_-]{20}',                               # GitLab
    r'\bnpm_[A-Za-z0-9]{36}\b|\bpypi-[A-Za-z0-9_-]{50}',        # npm, PyPI
    r'\bAIza[0-9A-Za-z_-]{30}',                                 # Google API key
    r'\bya29\.|(?:^|\s)1//[0-9A-Za-z_-]{20}',                   # Google OAuth
    r'\bAKIA[0-9A-Z]{16}\b',                                    # AWS key ID
    r'\bxox[abprs]-',                                           # Slack
    r'\bSG\.[A-Za-z0-9_-]{16,64}\.[A-Za-z0-9_-]{16}',           # SendGrid
    r'\bhf_[A-Za-z0-9]{30}',                                    # Hugging Face
    r'(?:^|\s)K[0-9]{3}[A-Za-z0-9+/]{27}(?=\s|$)',              # B2 application key
    r'\beyJ[A-Za-z0-9_-]{10,8192}\.[A-Za-z0-9_-]{10,8192}\.',   # JSON web token
    r'-----BEGIN [A-Z ]{0,40}PRIVATE KEY',                      # private keys
    r'\b0x[0-9a-fA-F]{64}\b|(?<![A-Za-z0-9])[5KL][1-9A-HJ-NP-Za-km-z]{50,51}(?![A-Za-z0-9])',  # wallet keys
    r'(?:^|\s)[A-Za-z0-9+/]{40,4096}={1,2}(?=\s|$)',            # base64 keys
    r'(?<![A-Za-z0-9+.-])[A-Za-z][A-Za-z0-9+.-]{0,31}://[^\s/:@]{1,256}:[^\s/@]{1,256}@',  # a password in a link
    r'(?i)\b(?:bearer|basic)\s{1,8}[A-Za-z0-9._~+/=-]{16}',     # authorization headers
    # A secret's name and its value: password=..., "api_key": "...", SECRET_KEY = ...
    r'(?i)(?<![A-Za-z])(?:pass|password|passwd|passphrase|pwd|secret(?:[_ -]?key)?|token|api[_ -]?(?:key|secret|token)'
    r'|access[_ -]?(?:key|token)|private[_ -]?key|client[_ -]?secret|(?:auth|refresh|session)[_ -]?token)(?![A-Za-z])'
    r'\w{0,20}\W{0,3}[:=]\s{0,16}\S{4}',
    r'(?<=[a-z0-9])(?:Password|Passwd|Passphrase|Secret|Token)(?![a-z])\w{0,20}\W{0,3}[:=]\s{0,16}\S{4}',  # the same in camelCase: dbPassword, appSecret
)]
NOT_A_PASSWORD = re.compile(r'://|^www\.|[/\\]|^[^@\s]{1,64}@[^@\s]{1,255}\.[A-Za-z]{2,63}$|\.[A-Za-z]{2,4}$', re.IGNORECASE)


def character_kind(c: str) -> str:
    """'Lu' (upper case), 'Ll' (lower case) or another letter category, 'digit' or 'symbol'."""
    category = unicodedata.category(c)
    return 'digit' if c in '0123456789' else category if category.startswith('L') else 'symbol'


def looks_secret(text: str) -> bool:
    """18 characters or fewer; a key, token or credential anywhere; or a password: one word mixing
    three or more of upper case, lower case, digits and symbols, unless it is a link, path, email
    address or file name."""
    word = text.strip()
    if len(word) <= LONGEST_SKIPPED or any(key.search(word) for key in KEYS):
        return True
    if re.search(r'\s', word) or NOT_A_PASSWORD.search(word):
        return False
    kinds = set()
    for c in word:  # stops at the third kind; a clip can be tens of megabytes
        kinds.add(character_kind(c))
        if len(kinds & {'Lu', 'Ll', 'digit', 'symbol'}) >= 3:
            return True
    return False


def write_new(directory: Path, stem: str, suffix: str, data: bytes) -> Path:
    """Write to stem+suffix, or stem-2, stem-3, ... if that name is taken."""
    number = 1
    while True:
        path = directory / f"{stem}{'' if number == 1 else f'-{number}'}{suffix}"
        try:
            with path.open('xb') as handle:
                handle.write(data)
            return path
        except FileExistsError:
            number += 1


def completed_archive_dir(name: str, now: datetime) -> str | None:
    match = DAILY_DIR.fullmatch(name)
    if not match:
        return None
    date = datetime(*map(int, match.groups()[:3]))
    if date.date() >= now.date():
        return None
    return name


def archive_folder(name: str, modified: datetime, now: datetime) -> str | None:
    saved_image = re.fullmatch(r'\d{14}_[a-fA-F0-9]{64}\.([A-Za-z0-9.+-]+)', name)
    ext = (saved_image[1] if saved_image else name.rsplit('.', 1)[-1]).lower()
    kind = 'txt' if ext == 'txt' else 'images' if saved_image or ext in IMAGES else None
    if kind is None:
        return None
    match = COMPACT.search(name[:-len(ext) - 1]) or SCREENSHOT.match(name)
    date = datetime(*map(int, match.groups()[:3])) if match else modified
    if date.date() >= now.date():
        return None
    return f'{ARCHIVE_DIR}/{date:%Y-%m-%d}-{kind}'


def ensure_directory(path: Path) -> None:
    path.mkdir(exist_ok=True)
    if path.is_symlink() or not path.is_dir():
        raise ValueError(f'not a regular directory: {path}')


def _move_no_overwrite(src: Path, dst: Path) -> None:
    # Refuse replacement and cross-filesystem copy/delete moves.
    Gio.File.new_for_path(str(src)).move(
        Gio.File.new_for_path(str(dst)), MOVE_FLAGS, None, None)


def _merge_directory(src: Path, dst: Path, rel_folder: str, result: dict) -> None:
    ensure_directory(dst)
    for child in list(src.iterdir()):
        if child.is_symlink() or not child.is_file():
            result['errors'].append(f'{src.name}/{child.name}: skipped non-regular entry')
            continue
        try:
            _move_no_overwrite(child, dst / child.name)
            result['moved'] += 1
            result['folders'][rel_folder] = result['folders'].get(rel_folder, 0) + 1
        except Exception as exc:
            result['errors'].append(f'{src.name}/{child.name}: {exc}')
    if not any(src.iterdir()):
        src.rmdir()
        result['movedFolders'] += 1


def archive_completed_days(root: Path, now: datetime | None = None, dry_run: bool = False) -> dict:
    now = now or datetime.now()
    ensure_directory(root)
    result = {'moved': 0, 'movedFolders': 0, 'folders': {}, 'errors': []}
    archives_dir = root / ARCHIVE_DIR
    archives_prepared = False
    prepared: set[str] = set()
    entries = list(root.iterdir())

    def ensure_archives() -> None:
        nonlocal archives_prepared
        if not archives_prepared:
            ensure_directory(archives_dir)
            archives_prepared = True

    # Move top-level completed daily directories into archives/ before loose files
    # so whole-directory renames stay atomic whenever the target does not yet exist.
    for path in entries:
        if path.is_symlink() or not path.is_dir():
            continue
        try:
            day_dir = completed_archive_dir(path.name, now)
            if day_dir is None:
                continue
            rel_folder = f'{ARCHIVE_DIR}/{day_dir}'
            if dry_run:
                result['movedFolders'] += 1
                continue
            ensure_archives()
            dst = archives_dir / day_dir
            try:
                _move_no_overwrite(path, dst)
                result['movedFolders'] += 1
                prepared.add(day_dir)
            except GLib.Error as exc:
                if not exc.matches(Gio.io_error_quark(), Gio.IOErrorEnum.EXISTS):
                    raise
                _merge_directory(path, dst, rel_folder, result)
                prepared.add(day_dir)
        except Exception as exc:
            result['errors'].append(f'{path.name}: {exc}')

    for path in entries:
        if path.is_symlink() or not path.is_file():
            continue
        try:
            folder = archive_folder(path.name, datetime.fromtimestamp(path.stat().st_mtime), now)
            if folder is None:
                continue
            day_dir = folder[len(ARCHIVE_DIR) + 1:]
            if not dry_run:
                ensure_archives()
                target = archives_dir / day_dir
                if day_dir not in prepared:
                    ensure_directory(target)
                    prepared.add(day_dir)
                _move_no_overwrite(path, target / path.name)
            result['moved'] += 1
            result['folders'][folder] = result['folders'].get(folder, 0) + 1
        except Exception as exc:
            result['errors'].append(f'{path.name}: {exc}')
    return result


if __name__ == '__main__':
    args = sys.argv[1:]
    dry_run = '--dry-run' in args
    roots = [arg for arg in args if arg != '--dry-run']
    root = Path(roots[0]) if roots else Path.home() / 'Screenshots'
    try:
        summary = archive_completed_days(root, dry_run=dry_run)
        print(json.dumps(summary))
        if summary['errors']:
            sys.exit(1)
    except Exception as exc:
        print(exc, file=sys.stderr)
        sys.exit(1)
