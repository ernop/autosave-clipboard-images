#!/usr/bin/env bash
set -euo pipefail

source_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/clipboard-saver" && pwd)"
extension_dir="$HOME/.local/share/gnome-shell/extensions/clipboard-image-saver@ernop"
mkdir -p "$extension_dir"
for file in secrets.js storage.js archive.js extension.js metadata.json; do
    install -m 0644 "$source_dir/$file" "$extension_dir/$file"
done

# Preserve other extensions and enable this one for subsequent logins too.
gjs -c 'const settings = new imports.gi.Gio.Settings({schema_id: "org.gnome.shell"});
const uuid = "clipboard-image-saver@ernop";
const enabled = settings.get_strv("enabled-extensions");
if (!enabled.includes(uuid)) settings.set_strv("enabled-extensions", [...enabled, uuid]);
imports.gi.Gio.Settings.sync();'

echo "Installed clipboard-image-saver@ernop v6. GNOME caches loaded JavaScript; updates take effect at next login."
echo "The currently loaded saver continues capturing until then."
