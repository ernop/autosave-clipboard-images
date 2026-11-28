#!/usr/bin/env bash
set -euo pipefail

tests_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

pwsh_bin=""
if command -v pwsh >/dev/null 2>&1; then
    pwsh_bin="$(command -v pwsh)"
elif [[ -x "$HOME/.dotnet/tools/pwsh" ]]; then
    pwsh_bin="$HOME/.dotnet/tools/pwsh"
else
    echo "pwsh not found on PATH or at $HOME/.dotnet/tools/pwsh" >&2
    exit 1
fi

gjs -m "$tests_dir/test-storage.js"
node "$tests_dir/test-capture.cjs"
/usr/bin/python3 "$tests_dir/test_storage.py"
/usr/bin/python3 "$tests_dir/test_x11_capture.py"
"$pwsh_bin" -NoProfile -File "$tests_dir/test-storage.ps1"
