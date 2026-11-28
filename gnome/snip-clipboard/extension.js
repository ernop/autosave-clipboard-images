// Snip to Clipboard - GNOME 50 Wayland
// Print: whole screen, Alt+Print: focused window -> clipboard at once, with no
// overlay, pointer grab, flash, sound or file, so hover state and tooltips stay.
// Shift+Print: drag a region -> clipboard. No button, no memory, no sound, no file.

import Gio from 'gi://Gio';
import Meta from 'gi://Meta';
import Shell from 'gi://Shell';
import St from 'gi://St';

import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import * as Screenshot from 'resource:///org/gnome/shell/ui/screenshot.js';
import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';

const KEY_SCREEN = 'screen-to-clipboard';
const KEY_WINDOW = 'window-to-clipboard';
const KEY_REGION = 'region-to-clipboard';

function toClipboard(capture) {
    const stream = Gio.MemoryOutputStream.new_resizable();
    return new Promise((resolve, reject) => {
        capture(stream, resolve, reject);
    }).then(() => {
        stream.close(null);
        St.Clipboard.get_default().set_content(
            St.ClipboardType.CLIPBOARD, 'image/png', stream.steal_as_bytes());
    });
}

export default class SnipClipboardExtension extends Extension {
    enable() {
        this._settings = this.getSettings();
        this._busy = false;

        const add = (key, handler) => Main.wm.addKeybinding(
            key, this._settings, Meta.KeyBindingFlags.NONE,
            Shell.ActionMode.NORMAL | Shell.ActionMode.OVERVIEW, handler);
        add(KEY_SCREEN, () => this._run(() => this._screen()));
        add(KEY_WINDOW, () => this._run(() => this._window()));
        add(KEY_REGION, () => this._run(() => this._region()));
    }

    disable() {
        for (const key of [KEY_SCREEN, KEY_WINDOW, KEY_REGION])
            Main.wm.removeKeybinding(key);
        this._settings = null;
    }

    async _run(action) {
        // Ignore a second press while a capture or selection is in progress.
        if (this._busy)
            return;
        this._busy = true;
        try {
            await action();
        } catch (e) {
            console.error(`snip-clipboard: ${e}`);
        } finally {
            this._busy = false;
        }
    }

    _screen() {
        const shooter = new Shell.Screenshot();
        return toClipboard((stream, resolve, reject) =>
            shooter.screenshot(false, stream, (o, res) => {
                try { shooter.screenshot_finish(res); resolve(); } catch (e) { reject(e); }
            }));
    }

    _window() {
        if (!global.display.focus_window)
            throw new Error('no focused window');
        const shooter = new Shell.Screenshot();
        return toClipboard((stream, resolve, reject) =>
            shooter.screenshot_window(true, false, stream, (o, res) => {
                try { shooter.screenshot_window_finish(res); resolve(); } catch (e) { reject(e); }
            }));
    }

    async _region() {
        // Fresh selector every time -> never remembers the previous region.
        const area = new Screenshot.SelectArea();
        const geometry = await area.selectAsync();
        if (!geometry)
            return; // cancelled with Escape / zero drag

        // SelectArea reports logical (stage) coordinates; screenshot_area
        // wants device pixels, so scale by the stage scale factor.
        const scale = St.ThemeContext.get_for_stage(global.stage).scale_factor;
        const x = Math.floor(geometry.x * scale);
        const y = Math.floor(geometry.y * scale);
        const width = Math.floor(geometry.width * scale);
        const height = Math.floor(geometry.height * scale);
        if (width <= 0 || height <= 0)
            return;

        const shooter = new Shell.Screenshot();
        await toClipboard((stream, resolve, reject) =>
            shooter.screenshot_area(x, y, width, height, stream, (o, res) => {
                try { shooter.screenshot_area_finish(res); resolve(); } catch (e) { reject(e); }
            }));
    }
}
