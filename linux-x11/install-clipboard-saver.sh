#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script_path="$script_dir/linux-clipboard-saver.py"
service_dir="$HOME/.config/systemd/user"
service_path="$service_dir/linux-clipboard-saver.service"
autostart_dir="$HOME/.config/autostart"
autostart_path="$autostart_dir/linux-clipboard-saver.desktop"
save_dir="$HOME/Screenshots"

if [[ ! -f "$script_path" || ! -f "$script_dir/clipboard_storage.py" ]]; then
  echo "Expected saver or storage module not found beside: $script_path" >&2
  exit 1
fi

mkdir -p "$save_dir" "$service_dir" "$autostart_dir"
chmod +x "$script_path"

# Remove any legacy default.target symlink so headless/lingering boots never crash-loop.
systemctl --user disable linux-clipboard-saver.service >/dev/null 2>&1 || true

cat > "$service_path" <<EOF
[Unit]
Description=Save clipboard text and images to ~/Screenshots
After=graphical-session.target
PartOf=graphical-session.target
ConditionEnvironment=DISPLAY
StartLimitIntervalSec=300
StartLimitBurst=5

[Service]
Type=simple
ExecStart=/usr/bin/python3 $script_path
Restart=on-failure
RestartSec=5
RestartPreventExitStatus=78
Environment=PYTHONUNBUFFERED=1

[Install]
WantedBy=graphical-session.target
EOF

# XDG autostart guarantees startup on X11 desktops (such as Cinnamon/XFCE/MATE)
# that do not activate systemd's graphical-session.target on login.
cat > "$autostart_path" <<EOF
[Desktop Entry]
Type=Application
Name=Linux Clipboard Saver
Comment=Start linux-clipboard-saver.service with the active X11 DISPLAY
Exec=/bin/sh -c 'systemctl --user import-environment DISPLAY XAUTHORITY && systemctl --user reset-failed linux-clipboard-saver.service 2>/dev/null; systemctl --user start linux-clipboard-saver.service'
X-GNOME-Autostart-enabled=true
NoDisplay=true
EOF

systemctl --user daemon-reload
systemctl --user enable linux-clipboard-saver.service
systemctl --user reset-failed linux-clipboard-saver.service >/dev/null 2>&1 || true

if [[ -n "${DISPLAY:-}" ]]; then
  systemctl --user import-environment DISPLAY XAUTHORITY
  systemctl --user restart linux-clipboard-saver.service
  echo "Installed and started linux-clipboard-saver.service (DISPLAY=$DISPLAY)"
elif systemctl --user show-environment 2>/dev/null | grep -q '^DISPLAY='; then
  systemctl --user restart linux-clipboard-saver.service
  echo "Installed and restarted linux-clipboard-saver.service using active session DISPLAY"
else
  systemctl --user stop linux-clipboard-saver.service >/dev/null 2>&1 || true
  echo "Installed linux-clipboard-saver.service and XDG autostart ($autostart_path)"
  echo "No X11 DISPLAY is active right now; the service will start automatically on next desktop login."
fi

echo "Saving to: $save_dir"
echo "Logs: journalctl --user -u linux-clipboard-saver"
