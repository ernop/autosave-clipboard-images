#!/usr/bin/env bash
# Bind Print / Alt+Print to screenshot-to-clipboard.py on Cinnamon (X11).
# Unbinds Cinnamon's own full-screen and window screenshot keys; area keys
# (Shift+Print, Ctrl+Shift+Print) keep the Cinnamon defaults.
set -euo pipefail

script="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/screenshot-to-clipboard.py"
media=org.cinnamon.desktop.keybindings.media-keys
for key in screenshot screenshot-clip window-screenshot window-screenshot-clip; do
  gsettings set "$media" "$key" "[]"
done

bind() {  # id name command binding
  local path="/org/cinnamon/desktop/keybindings/custom-keybindings/$1/"
  local schema="org.cinnamon.desktop.keybindings.custom-keybinding:$path"
  gsettings set "$schema" name "$2"
  gsettings set "$schema" command "$3"
  gsettings set "$schema" binding "$4"
}
bind myb-screenshot "Screenshot to clipboard" "/usr/bin/python3 $script" "['Print']"
bind myb-window-screenshot "Window screenshot to clipboard" "/usr/bin/python3 $script --window" "['<Alt>Print']"

python3 - <<'PY'
import ast, subprocess
key = ["org.cinnamon.desktop.keybindings", "custom-list"]
current = ast.literal_eval(subprocess.check_output(["gsettings", "get", *key], text=True).replace("@as ", ""))
wanted = current + [i for i in ("myb-screenshot", "myb-window-screenshot") if i not in current]
subprocess.check_call(["gsettings", "set", *key, str(wanted)])
PY

echo "Print -> $script; Alt+Print -> $script --window"
