import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import {ARCHIVE_DIR, archiveFolder, archiveCompletedDays, writeBytes} from '../gnome/clipboard-saver/storage.js';
import {looksSecret} from '../gnome/clipboard-saver/secrets.js';

const assert = (condition, message) => { if (!condition) throw new Error(message); };
const date = value => GLib.DateTime.new_from_iso8601(`${value}T12:00:00`, GLib.TimeZone.new_local());
const base = Gio.File.new_for_uri(import.meta.url).get_parent();
const [, contents] = base.get_child('cases.json').load_contents(null);
const cases = JSON.parse(new TextDecoder().decode(contents));
for (const item of cases) {
    let error = false, actual;
    try { actual = archiveFolder(item.name, date(item.modified), date(item.now)); }
    catch (_e) { error = true; }
    assert(item.error ? error : !error && actual === item.folder, `policy: ${item.name}`);
}
const secretCases = JSON.parse(new TextDecoder().decode(base.get_child('secret-cases.json').load_contents(null)[1]));
for (const item of secretCases) {
    const text = item.parts ? item.parts.join('') : item.text;
    assert(looksSecret(text) === item.secret, `secret: ${item.why}`);
}
// Clips of tens of megabytes: a repetition like {20,} with no upper bound throws
// "too much recursion" here.
for (const start of ['', 'sk-', 'eyJ', 'password='])
    looksSecret(start + 'a'.repeat(8e6));

const bytes = file => new TextDecoder().decode(file.load_contents(null)[1]);
const info = file => file.query_info('unix::inode,time::modified,standard::size', Gio.FileQueryInfoFlags.NONE, null);

const dir = Gio.File.new_for_path(GLib.dir_make_tmp('clipboard-storage-js-XXXXXX'));
const archives = dir.get_child(ARCHIVE_DIR);
archives.make_directory(null);
const old = '20250515123456.png', current = '20260923123456.png';
await writeBytes(dir, old, new GLib.Bytes(new TextEncoder().encode('original bytes')));
await writeBytes(dir, current, new GLib.Bytes(new TextEncoder().encode('current bytes')));
await writeBytes(dir, '20250515123457.png', new GLib.Bytes(new TextEncoder().encode('collision source')));
const target = archives.get_child('2025-05-15-images');
target.make_directory(null);
await writeBytes(target, '20250515123457.png', new GLib.Bytes(new TextEncoder().encode('collision destination')));

// Legacy top-level daily folders: whole-folder rename, merge with collision,
// today/future/unrelated/invalid-date handling.
const legacyDir = dir.get_child('2025-05-14-images');
legacyDir.make_directory(null);
await writeBytes(legacyDir, '20250514111111.png', new GLib.Bytes(new TextEncoder().encode('legacy dir bytes')));
const legacyBefore = info(legacyDir.get_child('20250514111111.png'));

const mergeSrc = dir.get_child('2025-05-15-txt');
mergeSrc.make_directory(null);
await writeBytes(mergeSrc, 'unique_20250515100000.txt', new GLib.Bytes(new TextEncoder().encode('merge unique')));
await writeBytes(mergeSrc, 'clash_20250515100001.txt', new GLib.Bytes(new TextEncoder().encode('merge source')));
const mergeDst = archives.get_child('2025-05-15-txt');
mergeDst.make_directory(null);
await writeBytes(mergeDst, 'clash_20250515100001.txt', new GLib.Bytes(new TextEncoder().encode('merge dest')));

dir.get_child('2026-09-23-images').make_directory(null);
dir.get_child('2026-10-01-images').make_directory(null);
dir.get_child('notes').make_directory(null);
dir.get_child('2025-02-30-images').make_directory(null);

const outside = Gio.File.new_for_path(GLib.dir_make_tmp('clipboard-outside-js-XXXXXX'));
await writeBytes(outside, '20250401000000.png', new GLib.Bytes(new TextEncoder().encode('outside')));
dir.get_child('20250401000000.png').make_symbolic_link(outside.get_child('20250401000000.png').get_path(), null);
dir.get_child('2025-04-03-images').make_symbolic_link(outside.get_path(), null);
archives.get_child('2025-04-02-images').make_symbolic_link(outside.get_path(), null);
await writeBytes(dir, '20250402000000.png', new GLib.Bytes(new TextEncoder().encode('must stay')));

const before = info(dir.get_child(old));
const result = await archiveCompletedDays(dir, date('2026-09-23'));
// Moved files: old (1) + unique_20250515100000.txt from mergeSrc (1) = 2.
// Moved folders: legacyDir (1). mergeSrc stays because clash collided.
// Errors: 2025-02-30-images invalid date, mergeSrc clash, file collision, symlink dir = 4.
assert(result.moved === 2 && result.movedFolders === 1 && result.errors.length === 4, JSON.stringify(result));
assert(bytes(target.get_child(old)) === 'original bytes', 'move contents');
const after = info(target.get_child(old));
for (const attribute of ['unix::inode', 'time::modified', 'standard::size'])
    assert(before.get_attribute_as_string(attribute) === after.get_attribute_as_string(attribute), attribute);
const movedLegacyFile = archives.get_child('2025-05-14-images').get_child('20250514111111.png');
assert(!legacyDir.query_exists(null) && bytes(movedLegacyFile) === 'legacy dir bytes', 'legacy folder moved');
const legacyAfter = info(movedLegacyFile);
for (const attribute of ['unix::inode', 'time::modified', 'standard::size'])
    assert(legacyBefore.get_attribute_as_string(attribute) === legacyAfter.get_attribute_as_string(attribute), `legacy ${attribute}`);
assert(bytes(mergeDst.get_child('unique_20250515100000.txt')) === 'merge unique', 'merge moved unique');
assert(bytes(mergeSrc.get_child('clash_20250515100001.txt')) === 'merge source', 'merge collision source intact');
assert(bytes(mergeDst.get_child('clash_20250515100001.txt')) === 'merge dest', 'merge collision dest intact');
assert(dir.get_child('2026-09-23-images').query_exists(null), 'today dir kept');
assert(dir.get_child('2026-10-01-images').query_exists(null), 'future dir kept');
assert(dir.get_child('notes').query_exists(null), 'unrelated dir kept');
assert(dir.get_child('2025-02-30-images').query_exists(null), 'invalid date dir kept');
assert(dir.get_child('2025-04-03-images').query_exists(null), 'symlink top-level dir untouched');
assert(bytes(dir.get_child(current)) === 'current bytes', 'current day');
assert(bytes(dir.get_child('20250515123457.png')) === 'collision source', 'collision source intact');
assert(bytes(target.get_child('20250515123457.png')) === 'collision destination', 'destination intact');
assert(bytes(dir.get_child('20250402000000.png')) === 'must stay', 'symlink directory refused');
assert(bytes(outside.get_child('20250401000000.png')) === 'outside', 'outside intact');

const second = await archiveCompletedDays(dir, date('2026-09-23'));
assert(second.moved === 0 && second.movedFolders === 0 && second.errors.length === 4, 'rerun');
// Resolve both collisions explicitly, then a resumed run finishes moves and removes empty mergeSrc.
target.get_child('20250515123457.png').delete(null);
mergeDst.get_child('clash_20250515100001.txt').delete(null);
const resumed = await archiveCompletedDays(dir, date('2026-09-23'));
assert(resumed.moved === 2 && resumed.movedFolders === 1 && resumed.errors.length === 2, `resume: ${JSON.stringify(resumed)}`);
assert(!mergeSrc.query_exists(null), 'empty merged source dir removed');
const rollover = await archiveCompletedDays(dir, date('2026-09-24'));
assert(rollover.moved === 1 && rollover.movedFolders === 1, `rollover: ${JSON.stringify(rollover)}`);
assert(archives.get_child('2026-09-23-images').get_child(current).query_exists(null), 'rollover into archives');

// Symlinked archives/ directory must be rejected without moving anything.
const symRoot = Gio.File.new_for_path(GLib.dir_make_tmp('clipboard-symarch-js-XXXXXX'));
symRoot.get_child(ARCHIVE_DIR).make_symbolic_link(outside.get_path(), null);
await writeBytes(symRoot, '20250501000000.png', new GLib.Bytes(new TextEncoder().encode('stay put')));
symRoot.get_child('2025-05-02-images').make_directory(null);
const symResult = await archiveCompletedDays(symRoot, date('2026-09-23'));
assert(symResult.moved === 0 && symResult.movedFolders === 0 && symResult.errors.length === 2, JSON.stringify(symResult));
assert(symRoot.get_child('20250501000000.png').query_exists(null), 'file stays when archives is symlink');
assert(symRoot.get_child('2025-05-02-images').query_exists(null), 'folder stays when archives is symlink');

// Dry-run must not create archives/ or move anything.
const dryRoot = Gio.File.new_for_path(GLib.dir_make_tmp('clipboard-dry-js-XXXXXX'));
await writeBytes(dryRoot, '20250501000000.png', new GLib.Bytes(new TextEncoder().encode('dry')));
dryRoot.get_child('2025-05-02-images').make_directory(null);
const dryResult = await archiveCompletedDays(dryRoot, date('2026-09-23'), true);
assert(dryResult.moved === 1 && dryResult.movedFolders === 1 && dryResult.errors.length === 0, JSON.stringify(dryResult));
assert(!dryRoot.get_child(ARCHIVE_DIR).query_exists(null), 'dry-run creates no archives dir');

// Merge must preserve unexpected subdirectories and not delete a non-empty source dir.
const nestedRoot = Gio.File.new_for_path(GLib.dir_make_tmp('clipboard-nested-js-XXXXXX'));
const nestedSrc = nestedRoot.get_child('2025-05-15-images');
nestedSrc.make_directory(null);
nestedSrc.get_child('nested').make_directory(null);
await writeBytes(nestedSrc, '20250515000000.png', new GLib.Bytes(new TextEncoder().encode('ok')));
const nestedArch = nestedRoot.get_child(ARCHIVE_DIR);
nestedArch.make_directory(null);
const nestedDst = nestedArch.get_child('2025-05-15-images');
nestedDst.make_directory(null);
const nestedResult = await archiveCompletedDays(nestedRoot, date('2026-09-23'));
assert(nestedResult.moved === 1 && nestedResult.movedFolders === 0 && nestedResult.errors.length === 1, JSON.stringify(nestedResult));
assert(nestedDst.get_child('20250515000000.png').query_exists(null), 'nested merge moved file');
assert(nestedSrc.get_child('nested').query_exists(null), 'nested subdir preserved');

print(`PASS GJS: ${cases.length} policy cases, ${secretCases.length} secret cases, big clips, archives/ moves, folder consolidation, merge, collisions, symlinks, metadata, resume, rollover, dry-run (${dir.get_path()})`);
