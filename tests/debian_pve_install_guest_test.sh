#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
# Exercise the real three boot stages in a sandbox. No system service, reboot,
# package manager, network or root access is needed by the fixture.
sed -e 's|^cd /var/lib/pve-install-smoke$|:|' \
    -e '/^# This disk/,/^swapon --show/d' -e 's|^exec > .*|:|' -e 's|/proc/sys/kernel/random/boot_id|boot-id|g' \
    -e 's|/usr/local/bin/reboot_pve.txt|reboot_pve.txt|' \
    -e 's|/etc/systemd/system/ifupdown2-install.service|bootstrap|' \
    -e 's|/etc/ssh/ssh_host_rsa_key.pub|rsa.pub|' \
    "$root/tests/debian_pve_install_guest.sh" >runner
cat >install_pve.sh <<'INSTALL'
set -eu
[[ $noninteractive == true && $PVE_MAIN_INTERFACE == ens3 && $USE_PRIVATE_IP == true ]]
if [[ -f reboot_pve.txt ]]; then rm reboot_pve.txt; else echo 1 >reboot_pve.txt; fi
INSTALL
touch disposable-guest
echo test >rsa.pub
systemctl() { printf '%s\n' "$*" >>commands; }
sync() { :; }
sleep() { :; }
ip() {
    if [[ $1 == -o ]]; then echo '2: ens3 inet 10.0.2.15/24'; else echo 'default via 10.0.2.2'; fi
}
uname() { echo "$kernel"; }
pveversion() { echo "pve-manager/$major.4"; }
xorriso() { :; }
7z() { :; }
export -f xorriso 7z
pvesh() { printf '{"version":"%s.4"}\n' "$major"; }
dpkg() { :; }
curl() { echo 'Proxmox'; }
export -f systemctl sync sleep ip uname pveversion pvesh dpkg curl
for major in 6 7 8 9; do
    export major
    export kernel=6.1.0-amd64
    rm -f stage commands
    echo one >boot-id
    bash runner "$major" >out
    grep -Fq 'REBOOT=install' out
    if bash runner "$major" >out; then exit 1; fi
    grep -Fq 'SMOKE=FAIL' out
    echo two >boot-id
    bash runner "$major" >out
    grep -Fq 'REBOOT=verify' out
    echo three >boot-id
    if bash runner "$major" >out; then exit 1; fi
    grep -Fq 'SMOKE=FAIL' out
    kernel=6.1.0-pve
    bash runner "$major" >out
    grep -Fq "SMOKE=PASS major=$major" out
    grep -Fq 'PVE_HOST_INSTALL_EXIT=0' out
    if [[ $major == 6 ]]; then
        if grep -Fq pvescheduler commands; then exit 1; fi
    else
        grep -Fq pvescheduler commands
    fi
done
echo 'PVE 6-9 installer reboot, kernel and service checks passed'
