// Clipboard Image Saver — GNOME Shell extension.
//
// Saves clipboard images (and text) to ~/Screenshots, event-driven via the
// compositor's selection. GNOME Shell runs inside Mutter and is the one process
// Wayland lets read the clipboard freely, so this is the supported way to
// auto-capture on GNOME Wayland. No polling: we react only to the
// `owner-changed` signal, so idle cost is zero and the UI is never touched.
//
// owner-changed (+ Meta.Selection.get_mimetypes) tells us WHEN the clipboard
// changed and WHAT types are on offer; St.Clipboard.get_content/get_text does
// the actual read. (Meta.Selection has no get_async on this Mutter — use St.)

import Meta from 'gi://Meta';
import St from 'gi://St';
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';

import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import {archiveCompletedDays, dayKey, writeBytes} from './storage.js';
import {looksSecret, PASSWORD_MANAGER_HINT} from './secrets.js';

const SAVE_SUBDIR = 'Screenshots';

export default class ClipboardImageSaverExtension extends Extension {
    enable() {
        const state = {
            root: Gio.File.new_for_path(GLib.build_filenamev([GLib.get_home_dir(), SAVE_SUBDIR])),
            lastValueKey: null,
            tail: Promise.resolve(),
            day: dayKey(GLib.DateTime.new_now_local()),
            archiving: false,
            archiveRequested: false,
            active: true,
        };
        this._state = state;
        this._clipboard = St.Clipboard.get_default();
        this._selection = global.display.get_selection();
        this._ownerChangedId = this._selection.connect(
            'owner-changed', this._onOwnerChanged.bind(this));
        this._requestArchive(state);
        this._armDayTimer(state);
        console.log('clipboard-image-saver: enabled (v7: daily archive folders under archives/)');
    }

    disable() {
        if (this._ownerChangedId) {
            this._selection.disconnect(this._ownerChangedId);
            this._ownerChangedId = null;
        }
        if (this._dayTimer) {
            GLib.source_remove(this._dayTimer);
            this._dayTimer = null;
        }
        // Accepted transfers retain their state and finish saving after disable.
        if (this._state)
            this._state.active = false;
        this._selection = null;
        this._clipboard = null;
        this._state = null;
    }

    _reportError(error, operation) {
        logError(error, `clipboard-image-saver: ${operation}`);
        Main.notifyError('Clipboard saver failed', `${operation}: ${error.message}`);
    }

    async _requestArchive(state) {
        state.archiveRequested = true;
        if (state.archiving)
            return;
        state.archiving = true;
        try {
            while (state.archiveRequested) {
                state.archiveRequested = false;
                const result = await archiveCompletedDays(state.root);
                const foldersNote = result.movedFolders ? `, ${result.movedFolders} folders` : '';
                console.log(`clipboard-image-saver: archived ${result.moved} files${foldersNote}`);
                if (result.errors.length)
                    throw new Error(result.errors.join('\n'));
            }
        } catch (error) {
            this._reportError(error, 'daily archive incomplete; original files retained for failed moves');
        } finally {
            state.archiving = false;
        }
    }

    _checkDay(state) {
        const day = dayKey(GLib.DateTime.new_now_local());
        if (day !== state.day) {
            state.day = day;
            this._requestArchive(state);
        }
    }

    _armDayTimer(state) {
        const now = GLib.DateTime.new_now_local();
        const next = GLib.DateTime.new_local(now.get_year(), now.get_month(), now.get_day_of_month(),
            0, 0, 0).add_days(1);
        const seconds = Math.max(1, Math.ceil(next.difference(now) / 1000000));
        this._dayTimer = GLib.timeout_add_seconds(GLib.PRIORITY_DEFAULT, seconds, () => {
            this._dayTimer = null;
            if (state.active) {
                this._checkDay(state);
                this._armDayTimer(state);
            }
            return GLib.SOURCE_REMOVE;
        });
    }

    _pickMime(mimetypes) {
        if (mimetypes.includes('image/png'))
            return {mime: 'image/png', isImage: true};
        for (const t of mimetypes) {
            if (t.startsWith('image/'))
                return {mime: t, isImage: true};
        }
        for (const t of mimetypes) {
            if (t.startsWith('text/plain'))
                return {mime: t, isImage: false};
        }
        return null;
    }

    _onOwnerChanged(_selection, selectionType, _source) {
        if (selectionType !== Meta.SelectionType.SELECTION_CLIPBOARD)
            return;
        const captured = GLib.DateTime.new_now_local();
        const state = this._state;
        this._checkDay(state);
        try {
            const mimetypes = this._selection.get_mimetypes(selectionType) || [];
            if (mimetypes.includes(PASSWORD_MANAGER_HINT)) {
                console.log('clipboard-image-saver: skipped a clip a password manager marked secret');
                return;
            }
            const choice = this._pickMime(mimetypes);
            if (!choice)
                return;
            const read = new Promise((resolve, reject) => {
                try {
                    if (choice.isImage) {
                        // Copy inside the callback. St.Clipboard hands the GBytes
                        // over transfer-none and unrefs it as soon as this callback
                        // returns; GJS does not take its own ref, so the object
                        // resolve() would hold dangles once the save runs later on
                        // state.tail. 2026-09-25: that produced g_atomic_ref_count
                        // assertions, "Error writing to file: Bad address" from the
                        // async write, and a SIGSEGV in compute_checksum_for_bytes
                        // that took down gnome-shell. get_data() returns a fresh
                        // Uint8Array; new GLib.Bytes() copies it into memory we own.
                        this._clipboard.get_content(St.ClipboardType.CLIPBOARD, choice.mime,
                            (_cb, bytes) => resolve(bytes ? new GLib.Bytes(bytes.get_data()) : null));
                    } else {
                        this._clipboard.get_text(St.ClipboardType.CLIPBOARD,
                            (_cb, text) => resolve(text));
                    }
                } catch (error) { reject(error); }
            }).then(data => ({data}), error => ({error}));
            // Start reads immediately, but serialize saves to preserve deduplication.
            state.tail = state.tail.then(async () => {
                const result = await read;
                if (result.error)
                    throw result.error;
                await this._save(state, result.data, choice, captured);
            }).catch(error => this._reportError(error, 'could not save clipboard'));
        } catch (error) {
            this._reportError(error, 'could not read clipboard');
        }
    }

    async _save(state, data, choice, captured) {
        let bytes, hash, valueKey, name;
        const timestamp = captured.format('%Y%m%d%H%M%S');
        if (choice.isImage) {
            if (!data || data.get_size() === 0)
                throw new Error('clipboard returned no image data');
            bytes = data;
            hash = GLib.compute_checksum_for_bytes(GLib.ChecksumType.SHA256, bytes);
            valueKey = `${choice.mime}:${hash}`;
            const ext = choice.mime === 'image/png' ? 'png' : choice.mime.split('/')[1];
            name = `${timestamp}_${hash}.${ext}`;
        } else {
            if (!data || !data.trim())
                return;
            if (looksSecret(data)) {
                console.log('clipboard-image-saver: skipped a short or secret-looking clip');
                return;
            }
            bytes = new GLib.Bytes(new TextEncoder().encode(data));
            hash = GLib.compute_checksum_for_bytes(GLib.ChecksumType.SHA256, bytes);
            valueKey = `text:${hash}`;
            const slug = data.replace(/[^A-Za-z0-9]+/g, '').slice(0, 20) || 'clipboard-text';
            name = `${slug}_${timestamp}_${hash}.txt`;
        }
        if (valueKey === state.lastValueKey)
            return;
        await writeBytes(state.root, name, bytes);
        state.lastValueKey = valueKey;
        // A text clip's name starts with its text, and the journal cannot be cleaned file by file.
        console.log(`clipboard-image-saver: saved ${choice.isImage ? name : `a text clip of ${bytes.get_size()} bytes`}`);
        // A transfer started before midnight may finish after the rollover scan.
        if (dayKey(captured) < dayKey(GLib.DateTime.new_now_local()))
            this._requestArchive(state);
    }
}
