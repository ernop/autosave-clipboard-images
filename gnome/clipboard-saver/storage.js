import Gio from 'gi://Gio';
import GLib from 'gi://GLib';

export const ARCHIVE_DIR = 'archives';

const IMAGES = new Set(['png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp', 'tif',
    'tiff', 'svg', 'svg+xml', 'avif', 'heic', 'heif', 'ico', 'x-icon',
    'vnd.microsoft.icon', 'x-bmp', 'x-ms-bmp']);
const DAILY_DIR = /^(\d{4})-(\d{2})-(\d{2})-(images|txt)$/;
const ATTRS = 'standard::name,standard::type,standard::is-symlink,time::modified';
const NOFOLLOW = Gio.FileQueryInfoFlags.NOFOLLOW_SYMLINKS;

function call(object, method, finish, ...args) {
    return new Promise((resolve, reject) => {
        object[method](...args, (obj, result) => {
            try { resolve(obj[finish](result)); } catch (error) { reject(error); }
        });
    });
}

export function dayKey(date) {
    return date.format('%Y-%m-%d');
}

export function completedArchiveDir(name, now) {
    const match = name.match(DAILY_DIR);
    if (!match)
        return null;
    const [year, month, day] = match.slice(1, 4).map(Number);
    const date = GLib.DateTime.new_local(year, month, day, 12, 0, 0);
    if (!date)
        throw new Error(`invalid date in ${name}`);
    if (dayKey(date) >= dayKey(now))
        return null;
    return name;
}

export function archiveFolder(name, modified, now) {
    const savedImage = name.match(/^\d{14}_[a-fA-F0-9]{64}\.([A-Za-z0-9.+-]+)$/);
    const ext = (savedImage ? savedImage[1] : name.slice(name.lastIndexOf('.') + 1)).toLowerCase();
    const kind = ext === 'txt' ? 'txt' : savedImage || IMAGES.has(ext) ? 'images' : null;
    if (!kind)
        return null;
    const stem = name.slice(0, -ext.length - 1);
    const compact = stem.match(/(?:^|_)(\d{4})(\d{2})(\d{2})_?(\d{2})(\d{2})(\d{2})(?:_[a-fA-F0-9]{64})?$/);
    const screenshot = name.match(/^Screenshot [Ff]rom (\d{4})-(\d{2})-(\d{2})/);
    let date = modified;
    const match = compact || screenshot;
    if (match) {
        const [year, month, day] = match.slice(1, 4).map(Number);
        // A dated filename is authoritative; invalid dates must not use mtime.
        date = GLib.DateTime.new_local(year, month, day, 12, 0, 0);
        if (!date)
            throw new Error(`invalid date in ${name}`);
    }
    if (dayKey(date) >= dayKey(now))
        return null;
    return `${ARCHIVE_DIR}/${dayKey(date)}-${kind}`;
}

export async function ensureDirectory(dir) {
    try {
        await call(dir, 'make_directory_async', 'make_directory_finish', GLib.PRIORITY_DEFAULT, null);
    } catch (error) {
        if (!error.matches(Gio.io_error_quark(), Gio.IOErrorEnum.EXISTS))
            throw error;
    }
    const info = await call(dir, 'query_info_async', 'query_info_finish',
        'standard::type,standard::is-symlink', NOFOLLOW, GLib.PRIORITY_DEFAULT, null);
    if (info.get_is_symlink() || info.get_file_type() !== Gio.FileType.DIRECTORY)
        throw new Error(`not a regular directory: ${dir.get_path()}`);
    return dir;
}

export async function writeBytes(root, name, bytes) {
    await ensureDirectory(root);
    const file = root.get_child(name);
    // GBytes owns the buffer until the asynchronous write completes.
    await call(file, 'replace_contents_bytes_async', 'replace_contents_finish',
        bytes, null, false, Gio.FileCreateFlags.NONE, null);
}

async function listChildren(dir) {
    const enumerator = await call(dir, 'enumerate_children_async', 'enumerate_children_finish',
        ATTRS, NOFOLLOW, GLib.PRIORITY_DEFAULT, null);
    const entries = [];
    // Finish enumeration before changing directory entries; readdir under mutation
    // is not a stable snapshot on every filesystem.
    try {
        while (true) {
            const batch = await call(enumerator, 'next_files_async', 'next_files_finish',
                100, GLib.PRIORITY_DEFAULT, null);
            if (!batch.length)
                break;
            entries.push(...batch);
        }
    } finally {
        await call(enumerator, 'close_async', 'close_finish', GLib.PRIORITY_DEFAULT, null);
    }
    return entries;
}

async function moveNoOverwrite(src, dst) {
    await call(src, 'move_async', 'move_finish', dst,
        Gio.FileCopyFlags.NOFOLLOW_SYMLINKS | Gio.FileCopyFlags.NO_FALLBACK_FOR_MOVE,
        GLib.PRIORITY_DEFAULT, null, null);
}

async function mergeDirectory(src, dst, relFolder, summary) {
    await ensureDirectory(dst);
    const dirName = src.get_basename();
    const children = await listChildren(src);
    for (const child of children) {
        const childName = child.get_name();
        if (child.get_is_symlink() || child.get_file_type() !== Gio.FileType.REGULAR) {
            summary.errors.push(`${dirName}/${childName}: skipped non-regular entry`);
            continue;
        }
        try {
            await moveNoOverwrite(src.get_child(childName), dst.get_child(childName));
            summary.moved++;
            summary.folders[relFolder] = (summary.folders[relFolder] || 0) + 1;
        } catch (error) {
            summary.errors.push(`${dirName}/${childName}: ${error.message}`);
        }
    }
    const remaining = await listChildren(src);
    if (!remaining.length) {
        await call(src, 'delete_async', 'delete_finish', GLib.PRIORITY_DEFAULT, null);
        summary.movedFolders++;
    }
}

export async function archiveCompletedDays(root, now = GLib.DateTime.new_now_local(), dryRun = false) {
    await ensureDirectory(root);
    const summary = {moved: 0, movedFolders: 0, folders: {}, errors: []};
    const archivesDir = root.get_child(ARCHIVE_DIR);
    let archivesPrepared = false;
    const prepared = new Set();
    const entries = await listChildren(root);

    const ensureArchives = async () => {
        if (!archivesPrepared) {
            await ensureDirectory(archivesDir);
            archivesPrepared = true;
        }
    };

    // Move top-level completed daily directories into archives/ before loose files
    // so whole-directory renames stay atomic whenever the target does not yet exist.
    for (const info of entries) {
        if (info.get_is_symlink() || info.get_file_type() !== Gio.FileType.DIRECTORY)
            continue;
        const name = info.get_name();
        try {
            const dayDir = completedArchiveDir(name, now);
            if (!dayDir)
                continue;
            const relFolder = `${ARCHIVE_DIR}/${dayDir}`;
            if (dryRun) {
                summary.movedFolders++;
                continue;
            }
            await ensureArchives();
            const src = root.get_child(dayDir);
            const dst = archivesDir.get_child(dayDir);
            try {
                await moveNoOverwrite(src, dst);
                summary.movedFolders++;
                prepared.add(dayDir);
            } catch (error) {
                if (!error.matches(Gio.io_error_quark(), Gio.IOErrorEnum.EXISTS))
                    throw error;
                await mergeDirectory(src, dst, relFolder, summary);
                prepared.add(dayDir);
            }
        } catch (error) {
            summary.errors.push(`${name}: ${error.message}`);
        }
    }

    for (const info of entries) {
        if (info.get_is_symlink() || info.get_file_type() !== Gio.FileType.REGULAR)
            continue;
        const name = info.get_name();
        try {
            const folder = archiveFolder(name,
                GLib.DateTime.new_from_unix_local(info.get_attribute_uint64('time::modified')), now);
            if (!folder)
                continue;
            const dayDir = folder.slice(ARCHIVE_DIR.length + 1);
            if (!dryRun) {
                await ensureArchives();
                const dir = archivesDir.get_child(dayDir);
                if (!prepared.has(dayDir)) {
                    await ensureDirectory(dir);
                    prepared.add(dayDir);
                }
                await moveNoOverwrite(root.get_child(name), dir.get_child(name));
            }
            summary.moved++;
            summary.folders[folder] = (summary.folders[folder] || 0) + 1;
        } catch (error) {
            summary.errors.push(`${name}: ${error.message}`);
        }
    }
    return summary;
}
