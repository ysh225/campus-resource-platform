#!/usr/bin/env bash
# Run from a reviewed copy on the host, after bootstrapping the two environments.
set -euo pipefail
cd /opt/campus
pub=${1:?dedicated public key file}
shift
[[ $# -gt 0 && $(id -u) == 0 ]]
for reviewer in "$@"; do [[ $reviewer =~ ^[0-9]+$ ]]; done
[[ "$(cat "$pub")" =~ ^ssh-ed25519\ [A-Za-z0-9+/=]+(\ [a-zA-Z0-9_-]+)?$ ]]
delivery-venv/bin/python -I -c 'import jwt, cryptography'
if ! id campus-delivery >/dev/null 2>&1; then
  useradd -r -M -d /var/lib/campus-delivery -s /bin/sh campus-delivery
fi
home=/var/lib/campus-delivery
install -d -o root -g root -m 755 "$home" "$home/.ssh"
command='/opt/campus/delivery-venv/bin/python -I /opt/campus/ops/receive.py'
echo "campus-delivery ALL=(root) NOPASSWD: $command" > ops/delivery.sudo
visudo -cf ops/delivery.sudo
install -m440 ops/delivery.sudo /etc/sudoers.d/campus-delivery
printf '%s\n' "$@" > ops/reviewers
# Only reviewed Compose, provisioning and host-side Python files may run.
python3 - <<'PY'
import hashlib, json
from pathlib import Path
root = Path('releases') / Path('shared/prod/current').read_text().strip()
files = [root / 'compose.yaml', *root.glob('deploy/*'), *root.glob('scripts/smoke*.py')]
pins = {str(f.relative_to(root)):hashlib.sha256(f.read_bytes()).hexdigest() for f in files if f.is_file()}
Path('ops/trusted.json').write_text(json.dumps(pins, indent=2))
PY
printf 'restrict,command="sudo -n %s" %s\n' "$command" "$(cat "$pub")" > "$home/.ssh/authorized_keys"
chmod 644 "$home/.ssh/authorized_keys"
if command -v restorecon >/dev/null; then restorecon -RF "$home/.ssh"; fi
