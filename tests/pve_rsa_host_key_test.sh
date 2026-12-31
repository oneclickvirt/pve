#!/usr/bin/env bash
# Exercise real OpenSSH keys only in this test directory.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
sed -n '/^ensure_pve_rsa_host_key() {/,/^}/p' "$root/scripts/install_pve.sh" |
    sed 's|key=/etc/ssh/ssh_host_rsa_key|key=host|' >helper
grep -q 'local key=host ' helper
# shellcheck disable=SC1091
source ./helper

ssh-keygen -q -t ed25519 -N '' -f ed
cp ed original-ed
ensure_pve_rsa_host_key
cp host original
cp host.pub original.pub
echo 'ssh-rsa not-the-same-key' >host.pub
if ensure_pve_rsa_host_key; then exit 1; fi
grep -Fxq 'ssh-rsa not-the-same-key' host.pub
cmp host original
rm host.pub
ensure_pve_rsa_host_key
cmp host original
[[ $(cut -d' ' -f1,2 host.pub) == "$(cut -d' ' -f1,2 original.pub)" ]]
awk '{print $1, $2, "custom label"}' original.pub >host.pub
ensure_pve_rsa_host_key
grep -q 'custom label' host.pub
rm host
if ensure_pve_rsa_host_key; then exit 1; fi
[[ ! -e host ]]
rm host.pub
ln -s not-a-file host.pub
if ensure_pve_rsa_host_key; then exit 1; fi
[[ ! -e not-a-file && ! -e host ]]
rm host.pub
cp ed host
if ensure_pve_rsa_host_key; then exit 1; fi
cmp ed original-ed
cmp host original-ed
echo 'PVE cloud host RSA key creation, repair and preservation passed'
