#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script_path="$script_dir/linux-clipboard-saver.py"
service_dir="$HOME/.config/systemd/user"
service_path="$service_dir/linux-clipboard-saver.service"
log_dir="$HOME/.local/state/autosave-clipboard-images"
save_dir="$HOME/Screenshots"

if [[ ! -f "$script_path" || ! -f "$script_dir/clipboard_storage.py" ]]; then
  echo "Expected saver or storage module not found beside: $script_path" >&2
  exit 1
fi

mkdir -p "$save_dir" "$service_dir" "$log_dir"
chmod +x "$script_path"

cat > "$service_path" <<EOF
[Unit]
Description=Save clipboard text and images to ~/Screenshots
After=graphical-session.target

[Service]
Type=simple
ExecStart=/usr/bin/python3 $script_path
Restart=always
RestartSec=5
Environment=PYTHONUNBUFFERED=1
StandardOutput=append:$log_dir/linux-clipboard-saver.log
StandardError=append:$log_dir/linux-clipboard-saver.log

[Install]
WantedBy=default.target
EOF

systemctl --user daemon-reload
systemctl --user enable linux-clipboard-saver.service
systemctl --user restart linux-clipboard-saver.service

echo "Installed and started linux-clipboard-saver.service"
echo "Saving to: $save_dir"
echo "Logs: $log_dir/linux-clipboard-saver.log"
