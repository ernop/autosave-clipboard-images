#!/usr/bin/env bash
set -euo pipefail

source_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/snip-clipboard" && pwd)"
extension_dir="$HOME/.local/share/gnome-shell/extensions/snip-clipboard@ef"
mkdir -p "$extension_dir/schemas"

install -m 0644 "$source_dir/extension.js" "$extension_dir/extension.js"
install -m 0644 "$source_dir/metadata.json" "$extension_dir/metadata.json"
install -m 0644 "$source_dir/schemas/org.gnome.shell.extensions.snip-clipboard.gschema.xml" \
    "$extension_dir/schemas/org.gnome.shell.extensions.snip-clipboard.gschema.xml"
glib-compile-schemas "$extension_dir/schemas"

# Preserve other extensions and enable this one for subsequent logins too.
gjs -c 'const settings = new imports.gi.Gio.Settings({schema_id: "org.gnome.shell"});
const uuid = "snip-clipboard@ef";
const enabled = settings.get_strv("enabled-extensions");
if (!enabled.includes(uuid)) settings.set_strv("enabled-extensions", [...enabled, uuid]);
imports.gi.Gio.Settings.sync();'

echo "Installed snip-clipboard@ef v1. GNOME caches loaded JavaScript; updates take effect at next login."
