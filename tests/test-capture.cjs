const fs = require('node:fs');
const vm = require('node:vm');
const crypto = require('node:crypto');
const assert = require('node:assert/strict');
const path = require('node:path');
const source = fs.readFileSync(path.join(__dirname, '../gnome/clipboard-saver/extension.js'), 'utf8')
  .replace(/^import .*;\r?\n/gm, '')
  .replace('export default class ClipboardImageSaverExtension', 'globalThis.Saver = class ClipboardImageSaverExtension');
const secrets = fs.readFileSync(path.join(__dirname, '../gnome/clipboard-saver/secrets.js'), 'utf8')
  .replace(/^export /gm, '');
const secretCases = JSON.parse(fs.readFileSync(path.join(__dirname, 'secret-cases.json'), 'utf8'));
const date = stamp => ({format: pattern => pattern === '%Y-%m-%d' ? `${stamp.slice(0,4)}-${stamp.slice(4,6)}-${stamp.slice(6,8)}` : stamp});
let now = date('20260930235959');
const callbacks = [], writes = [], errors = [], archiveRequests = [], logs = [];
let activeWrites = 0, maxActiveWrites = 0, failNext = false;
class Bytes { constructor(data) { this.data = data; } get_size() { return this.data.length; } }
const GLib = {Bytes, DateTime: {new_now_local: () => now}, ChecksumType: {SHA256: 1},
  compute_checksum_for_bytes: (_type, bytes) => crypto.createHash('sha256').update(bytes.data).digest('hex')};
const context = vm.createContext({Extension: class {}, TextEncoder, GLib,
  Meta: {SelectionType: {SELECTION_CLIPBOARD: 1}}, St: {ClipboardType: {CLIPBOARD: 1}},
  dayKey: value => value.format('%Y-%m-%d'),
  writeBytes: async (_root, name, bytes) => {
    activeWrites++; maxActiveWrites = Math.max(maxActiveWrites, activeWrites);
    await new Promise(resolve => setTimeout(resolve, 2));
    activeWrites--;
    if (failNext) { failNext = false; throw new Error('synthetic disk failure'); }
    writes.push({name, text: Buffer.from(bytes.data).toString()});
  },
  console: {log: message => logs.push(message)}, logError: () => {}, Main: {notifyError: (...args) => errors.push(args)}
});
vm.runInContext(secrets, context);
vm.runInContext(source, context);
for (const item of secretCases) {
  const text = item.parts ? item.parts.join('') : item.text;
  assert.equal(context.looksSecret(text), item.secret, `secret: ${item.why}`);
}
(async () => {
  const saver = new context.Saver();
  const state = {root: {}, tail: Promise.resolve(), lastValueKey: null};
  saver._state = state;
  saver._selection = {get_mimetypes: () => ['text/plain']};
  saver._clipboard = {get_text: (_type, callback) => callbacks.push(callback)};
  saver._checkDay = () => {};
  saver._requestArchive = () => archiveRequests.push(true);
  saver._onOwnerChanged(null, 1, null);
  now = date('20261001000001');
  saver._onOwnerChanged(null, 1, null);
  callbacks[1](null, 'second copied note today');
  callbacks[0](null, 'first copied note today');
  await state.tail;
  assert.equal(writes.length, 2);
  assert.match(writes[0].name, /^firstcopiednotetoday_20260930235959_/);
  assert.match(writes[1].name, /^secondcopiednotetoda_20261001000001_/);
  assert.equal(archiveRequests.length, 1, 'late previous-day save is archived');
  assert.equal(maxActiveWrites, 1, 'saves cannot race duplicate checks');
  await saver._save(state, 'second copied note today', {isImage: false}, now);
  assert.equal(writes.length, 2, 'consecutive duplicates unchanged');
  const previousKey = state.lastValueKey;
  failNext = true;
  await assert.rejects(saver._save(state, 'a note whose write failed', {isImage: false}, now), /disk failure/);
  assert.equal(state.lastValueKey, previousKey, 'failed write does not advance dedupe');
  await saver._save(state, '日本語のメモ café au lait\n  ', {isImage: false}, now);
  assert.equal(writes.at(-1).text, '日本語のメモ café au lait\n  ');

  const saved = writes.length, keyBefore = state.lastValueKey;
  await saver._save(state, 'see you at 5, ok?', {isImage: false}, now);
  await saver._save(state, '  Hunter2!Secret\n', {isImage: false}, now);
  await saver._save(state, 'aws_access_key_id = AKIAABCDEFGHIJKLMNOP', {isImage: false}, now);
  assert.equal(writes.length, saved, 'short clips, keys and passwords are not saved');
  assert.equal(state.lastValueKey, keyBefore, 'a skipped clip does not count as the last value');
  assert.equal(logs.filter(line => line.includes('skipped a short or secret-looking clip')).length, 3);
  saver._selection = {get_mimetypes: () => ['text/plain;charset=utf-8', 'x-kde-passwordManagerHint']};
  saver._onOwnerChanged(null, 1, null);
  await state.tail;
  assert.equal(callbacks.length, 2, 'a clip a password manager marked is not even read');
  assert.equal(writes.length, saved);
  assert.ok(logs.some(line => line.includes('saved a text clip of 24 bytes')), logs.join('\n'));
  for (const text of ['first', 'second', 'see you', 'Hunter2', 'AKIA', '日本語'])
    assert.ok(!logs.some(line => line.includes(text)), `the log holds no clip text: ${text}`);
  console.log(`PASS capture: initiation timestamps, reversed reads, serialized writes, rollover, dedupe, failed writes, Unicode, ${secretCases.length} secret cases, skipped short clips, keys and passwords`);
})().catch(error => { console.error(error); process.exitCode = 1; });
