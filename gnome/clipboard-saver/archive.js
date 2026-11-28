#!/usr/bin/gjs -m
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import System from 'system';
import {archiveCompletedDays} from './storage.js';

const dryRun = ARGV.includes('--dry-run');
const root = ARGV.find(arg => arg !== '--dry-run') ||
    GLib.build_filenamev([GLib.get_home_dir(), 'Screenshots']);
try {
    const result = await archiveCompletedDays(Gio.File.new_for_path(root), undefined, dryRun);
    print(JSON.stringify(result));
    if (result.errors.length)
        System.exit(1);
} catch (error) {
    printerr(error.message);
    System.exit(1);
}
