"""What the Linux X11 clipboard saver does not save, and its daily archive policy."""

from __future__ import annotations

import re
import unicodedata
from datetime import datetime
from pathlib import Path

from gi.repository import Gio

IMAGES = {'png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp', 'tif', 'tiff', 'svg',
          'svg+xml', 'avif', 'heic', 'heif', 'ico', 'x-icon',
          'vnd.microsoft.icon', 'x-bmp', 'x-ms-bmp'}
COMPACT = re.compile(r'(?:^|_)(\d{4})(\d{2})(\d{2})_?(\d{2})(\d{2})(\d{2})(?:_[a-fA-F0-9]{64})?(?:-\d+)?$')
SCREENSHOT = re.compile(r'^Screenshot [Ff]rom (\d{4})-(\d{2})-(\d{2})')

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
    return f'{date:%Y-%m-%d}-{kind}'


def ensure_directory(path: Path) -> None:
    path.mkdir(exist_ok=True)
    if path.is_symlink() or not path.is_dir():
        raise ValueError(f'not a regular directory: {path}')


def archive_completed_days(root: Path, now: datetime | None = None) -> dict:
    now = now or datetime.now()
    ensure_directory(root)
    result = {'moved': 0, 'folders': {}, 'errors': []}
    for path in list(root.iterdir()):
        if path.is_symlink() or not path.is_file():
            continue
        try:
            folder = archive_folder(path.name, datetime.fromtimestamp(path.stat().st_mtime), now)
            if folder is None:
                continue
            target = root / folder
            ensure_directory(target)
            # Refuse replacement and cross-filesystem copy/delete moves.
            Gio.File.new_for_path(str(path)).move(
                Gio.File.new_for_path(str(target / path.name)),
                Gio.FileCopyFlags.NOFOLLOW_SYMLINKS | Gio.FileCopyFlags.NO_FALLBACK_FOR_MOVE,
                None, None)
            result['moved'] += 1
            result['folders'][folder] = result['folders'].get(folder, 0) + 1
        except Exception as exc:
            result['errors'].append(f'{path.name}: {exc}')
    return result
