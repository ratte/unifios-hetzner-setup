#!/usr/bin/env bash
# Renders the cloud-init user_data with example values (tests/render, no
# Hetzner access) and checks it: valid YAML, below the 32 KiB limit, every
# embedded file decodes, embedded shell scripts pass "bash -n", and no
# placeholder or template residue is left.
set -uo pipefail

# shellcheck source=scripts/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
require_cmd python3

RENDER_DIR="$REPO_DIR/tests/render"
TFB="$(tf_bin)"
out="$(mktemp)"
trap 'rm -f "$out"' EXIT

"$TFB" -chdir="$RENDER_DIR" init -backend=false -input=false >/dev/null || die "init in tests/render failed"
for variant in with_floating_ip without_floating_ip; do
  echo "nonsensitive(module.${variant}.user_data)" \
    | "$TFB" -chdir="$RENDER_DIR" console > "$out" 2>&1 || { cat "$out" >&2; die "render failed ($variant)"; }
  python3 -I - "$out" "$variant" <<'PY' || exit 1
import base64, gzip, json, subprocess, sys, tempfile

raw_path, variant = sys.argv[1], sys.argv[2]
raw = open(raw_path, encoding="utf-8").read().strip()
# tofu console prints a heredoc (<<EOT ... EOT) or a quoted string.
if raw.startswith("<<EOT"):
    text = raw.split("\n", 1)[1].rsplit("\nEOT", 1)[0] + "\n"
else:
    text = json.loads(raw)

import yaml  # python3-yaml
size = len(text.encode())
assert text.startswith("#cloud-config\n"), "missing #cloud-config header"
assert size <= 32768, f"user_data too large: {size} bytes"
doc = yaml.safe_load(text)
files = {f["path"]: gzip.decompress(base64.b64decode(f["content"])).decode() for f in doc["write_files"]}
for path, content in files.items():
    for bad in ("${", "%{", "__"):
        if bad in content and path.endswith((".conf", ".env", ".yaml", ".local")):
            raise SystemExit(f"{path}: template residue {bad!r}")
    if path.startswith("/usr/local/sbin/"):
        with tempfile.NamedTemporaryFile("w", suffix=".sh") as tmp:
            tmp.write(content); tmp.flush()
            subprocess.run(["bash", "-n", tmp.name], check=True)
fip = "/etc/netplan/60-floating-ip.yaml" in files
assert fip == (variant == "with_floating_ip"), f"floating IP file present={fip} for {variant}"
assert 'UOS_DOMAIN="unifi.example.com"' in files["/etc/uos-setup/settings.env"]
assert doc["users"][0]["ssh_authorized_keys"], "no SSH key"
print(f"  ✔ {variant}: {size} bytes, {len(files)} files, YAML valid")
PY
done
ok "cloud-init render test passed"
