import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import {archiveFolder, archiveCompletedDays, writeBytes} from '../gnome/clipboard-saver/storage.js';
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
const dir = Gio.File.new_for_path(GLib.dir_make_tmp('clipboard-storage-js-XXXXXX'));
const old = '20250515123456.png', current = '20260923123456.png';
await writeBytes(dir, old, new GLib.Bytes(new TextEncoder().encode('original bytes')));
await writeBytes(dir, current, new GLib.Bytes(new TextEncoder().encode('current bytes')));
await writeBytes(dir, '20250515123457.png', new GLib.Bytes(new TextEncoder().encode('collision source')));
const target = dir.get_child('2025-05-15-images');
target.make_directory(null);
await writeBytes(target, '20250515123457.png', new GLib.Bytes(new TextEncoder().encode('collision destination')));
const outside = Gio.File.new_for_path(GLib.dir_make_tmp('clipboard-outside-js-XXXXXX'));
await writeBytes(outside, '20250401000000.png', new GLib.Bytes(new TextEncoder().encode('outside')));
dir.get_child('20250401000000.png').make_symbolic_link(outside.get_child('20250401000000.png').get_path(), null);
dir.get_child('2025-04-02-images').make_symbolic_link(outside.get_path(), null);
await writeBytes(dir, '20250402000000.png', new GLib.Bytes(new TextEncoder().encode('must stay')));
const bytes = file => new TextDecoder().decode(file.load_contents(null)[1]);
const info = file => file.query_info('unix::inode,time::modified,standard::size', Gio.FileQueryInfoFlags.NONE, null);
const before = info(dir.get_child(old));
const result = await archiveCompletedDays(dir, date('2026-09-23'));
assert(result.moved === 1 && result.errors.length === 2, JSON.stringify(result));
assert(bytes(target.get_child(old)) === 'original bytes', 'move contents');
const after = info(target.get_child(old));
for (const attribute of ['unix::inode', 'time::modified', 'standard::size'])
    assert(before.get_attribute_as_string(attribute) === after.get_attribute_as_string(attribute), attribute);
assert(bytes(dir.get_child(current)) === 'current bytes', 'current day');
assert(bytes(dir.get_child('20250515123457.png')) === 'collision source', 'collision source intact');
assert(bytes(target.get_child('20250515123457.png')) === 'collision destination', 'destination intact');
assert(bytes(dir.get_child('20250402000000.png')) === 'must stay', 'symlink directory refused');
assert(bytes(outside.get_child('20250401000000.png')) === 'outside', 'outside intact');
const second = await archiveCompletedDays(dir, date('2026-09-23'));
assert(second.moved === 0 && second.errors.length === 2, 'rerun');
// Resolve the conflict explicitly, then a resumed run finishes only that move.
target.get_child('20250515123457.png').delete(null);
const resumed = await archiveCompletedDays(dir, date('2026-09-23'));
assert(resumed.moved === 1 && resumed.errors.length === 1, 'resume');
const rollover = await archiveCompletedDays(dir, date('2026-09-24'));
assert(rollover.moved === 1, 'rollover');
print(`PASS GJS: ${cases.length} policy cases, ${secretCases.length} secret cases, big clips, moves, collisions, symlinks, metadata, resume, rollover (${dir.get_path()})`);
