# Storage and Filtering Specification

This specification defines the shared storage layout, secret-filtering rules,
and move safety guarantees implemented identically across GNOME Wayland,
Linux X11, and Windows.

## Storage contract

- **Output directory:**
  - Linux: `~/Screenshots` (capital `S`)
  - Windows: `C:\Screenshots`
- **Capture timestamps:** Taken when capture begins, before reading or writing
  clipboard data.
- **Daily archive folders:** Today's files remain in the root directory.
  Completed days move into `archives/YYYY-MM-DD-images` and
  `archives/YYYY-MM-DD-txt` (for example, `archives/2025-05-15-images`,
  `archives/2025-05-15-txt`) so the root holds only one archive folder plus
  today's captures.
- **Top-level daily folder consolidation:** Any completed top-level
  `YYYY-MM-DD-images` or `YYYY-MM-DD-txt` directory found in the root is moved
  into `archives/` on the archive pass (atomically renamed when the destination
  does not exist; merged file-by-file without overwriting when it already
  exists, removing the source directory only when empty). Today's and
  future-dated daily folders, symlinks/reparse points, and unrelated
  directories remain untouched; invalid calendar dates (such as
  `2025-02-30-images`) record an error and stay in place.
- **Rollover timing:** The organizer runs on startup and at local midnight. A
  clipboard event also checks for a changed day (handling suspend or clock
  adjustments). A capture that begins before midnight and finishes afterward
  triggers another archive pass.
- **No deletion or compression:** Future-dated files remain in the root.
  Subdirectories inside `archives/` and unrelated top-level directories are not
  scanned or rearranged. No one-time migration marker is used: startup scans
  top-level entries so partial moves resume cleanly and older files or daily
  folders dropped into the root are archived on the next pass.
- **Non-intrusive capture:** None of the savers modify or write back to the
  clipboard. Copied text and images remain available to paste.
- **No polling:** Every platform uses event-driven OS/compositor notifications.
  (Polling clipboard tools like `wl-paste` disrupts desktop focus and dismisses
  open context menus.)

### Filename conventions

| Platform | Image filename | Text filename |
|---|---|---|
| GNOME Wayland | `YYYYMMDDHHMMSS_<sha256>.<ext>` | `<first-20-alnum>_YYYYMMDDHHMMSS_<sha256>.txt` |
| Linux X11 | `YYYYMMDDHHMMSS[-N].png` | `<first-20-alnum>_YYYYMMDDHHMMSS[-N].txt` |
| Windows | `YYYYMMDD_HHMMSS.png` | `<first-20-alnum>_YYYYMMDD_HHMMSS.txt` |

On X11, if a filename already exists in the same second, `-2`, `-3`, ... is
appended before the extension rather than overwriting.

## Short clips, keys, and passwords are not saved

Every platform's saver skips:

1. **Password-manager secret hints** (not read at all):
   - Linux: clips offering the `x-kde-passwordManagerHint` MIME type
     (KeePassXC and compatible managers).
   - Windows: clips carrying `ExcludeClipboardContentFromMonitorProcessing` or
     `Clipboard Viewer Ignore`.
2. **Short clips:** Text of 18 characters or fewer after trimming surrounding
   whitespace (counted in Unicode code points, not UTF-16 units).
3. **Keys, tokens, and credentials anywhere in the clip:**
   - OpenAI / Anthropic `sk-...` and Stripe `sk_live_...`, `rk_test_...`, etc.
   - GitHub `ghp_`, `gho_`, `ghs_`, `ghu_`, `github_pat_`; GitLab `glpat-`;
     npm `npm_`; PyPI `pypi-`
   - Google API keys (`AIza...`) and OAuth tokens (`ya29....`, `1//...`)
   - AWS key IDs (`AKIA...`), Slack tokens (`xoxb-...`, etc.), SendGrid keys
     (`SG.….…`), Hugging Face tokens (`hf_...`)
   - Backblaze B2 application keys (`K`, 3 digits, and 27 characters as a word)
   - JSON Web Tokens (`eyJ….….`), PEM private keys (`-----BEGIN ... PRIVATE KEY`),
     wallet private keys (`0x` + 64 hex digits, or 51–52 Base58 WIF characters
     starting with `5`, `K`, or `L`)
   - Base64 keys: a word of 40 to 4,096 Base64 characters ending in `=` or `==`
   - Passwords embedded in URLs (`scheme://user:password@`) and `Bearer` /
     `Basic` authorization headers
   - Named secret assignments (`password`, `pass`, `passwd`, `passphrase`,
     `pwd`, `secret`, `secret key`, `token`, `api key`, `api secret`,
     `api token`, `access key`, `access token`, `private key`, `client secret`,
     `auth token`, `refresh token`, `session token` — plus camelCase forms like
     `dbPassword`, `appSecret` — followed by `:` or `=` and a value of 4+
     non-whitespace characters)
4. **Password-shaped single words:** The entire trimmed clip is a single
   whitespace-free word of 19+ characters mixing at least three of: uppercase
   letters, lowercase letters, digits, and symbols (Unicode letters count as
   upper/lowercase). URLs (`://` or `www.`), filesystem paths (`/` or `\`),
   email addresses, and filenames ending in `.` + 2–4 letters are excluded from
   this rule.

Still saved: text of 19+ characters matching none of the above (sentences,
URLs, paths, email addresses, filenames, hex hashes, etc.).

### Bounded regexes for large clips

Every repetition quantifier in the secret patterns has an explicit upper bound
(such as `{20}` or `{40,4096}`, never `{20,}`). Unbounded repetitions over
multi-megabyte clips throw `"too much recursion"` in GNOME Shell's GJS engine.
The GJS test suite exercises four 8-million-character clips.

### Mixed image + text offers and logging

- When a clip offers both image and text: GNOME and Windows save the image;
  Linux X11 saves the text (and falls back to saving the image if the text is
  empty or skipped).
- Logs never include clip text or text filenames (since text filenames begin
  with the clip's text):
  - Skipped clips log only `skipped a short or secret-looking clip` (or
    `skipped a clip a password manager marked secret`).
  - Saved text clips log only byte or character counts.

### Shared implementations and test fixtures

The secret-filtering rule lives in three places:
- [`gnome/clipboard-saver/secrets.js`](gnome/clipboard-saver/secrets.js)
- [`linux-x11/clipboard_storage.py`](linux-x11/clipboard_storage.py)
- [`windows/ClipboardStorage.ps1`](windows/ClipboardStorage.ps1)

All three must agree on every case in [`tests/secret-cases.json`](tests/secret-cases.json)
(51 cases), and all three storage modules must agree on [`tests/cases.json`](tests/cases.json)
(18 filename/date cases).

## Legacy dates and formats

The daily organizer recognizes:
- `20250515123456.png`, `20250515_123456.png`
- `TextPrefix_20250515123456.txt`, `TextPrefix_20250515_123456.txt`
- Same-second X11 suffixes: `20250515123456-2.png`
- GNOME timestamp + 64-hex SHA-256 names (including arbitrary `image/*` MIME
  subtype extensions)
- `Screenshot From YYYY-MM-DD ...png` and `Screenshot from YYYY-MM-DD ...png`

For recognized dated names, the filename date is authoritative even if the file
was copied later; an invalid calendar date (such as `20250230`) raises an error
and leaves the file in place rather than falling back to mtime. Other
recognized image and `.txt` files use their local last-modified date. Logs,
directories, symlinks, and unrecognized file types are left untouched.

## Move safety

- Moves never overwrite an existing destination file. A name collision records
  an error and leaves both source and destination intact.
- Linux uses GIO native moves with `NOFOLLOW_SYMLINKS` and
  `NO_FALLBACK_FOR_MOVE` (refusing cross-filesystem copy+delete).
- Windows uses the non-overwriting `[System.IO.File]::Move(src, dst)` overload
  between sibling directories.
- Both `archives` and each daily archive target directory must be real
  directories (symlinks and Windows reparse points/junctions are rejected).
- Directory enumeration completes before any move begins. Other files continue
  processing when one file errors, and all errors are reported visibly.
