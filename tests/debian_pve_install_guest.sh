#!/usr/bin/env bash
# Only deployed by debian_pve_install_smoke.py inside a disposable cloud VM.
set -euo pipefail
cd /var/lib/pve-install-smoke
[[ -f disposable-guest && -f install_pve.sh && $1 =~ ^[6789]$ ]] || exit 1
major=$1
# A getty can hang up ttyS0 during boot and sever tee mid-install. Use a
# dedicated QEMU serial port for the installer and its result markers.
exec > /dev/ttyS1 2>&1

finish() {
    local result=$?
    trap - EXIT
    if ((result == 0)); then
        echo "PVE_HOST_INSTALL_SMOKE=PASS major=$major"
    else
        echo "PVE_HOST_INSTALL_SMOKE=FAIL exit=$result"
        systemctl --failed --no-pager || true
    fi
    echo "PVE_HOST_INSTALL_EXIT=$result"
    sync
    systemctl --no-block poweroff
    exit "$result"
}
trap finish EXIT

reboot_into() {
    printf '%s\n' "$1" >stage
    cat /proc/sys/kernel/random/boot_id >previous-boot
    echo "PVE_HOST_INSTALL_REBOOT=$1"
    sync
    systemctl --no-block reboot
    trap - EXIT
    exit 0
}

# The installer itself switches to /root. Each boot gets a new environment.
export CN=false WITHOUTCDN=true noninteractive=true FORCE_INSTALL=true
export USE_PRIVATE_IP=true PVE_HOSTNAME=pveinstallsmoke PVE_INSTALL_CEPH=false
stage=prepare
if [[ -s stage ]]; then
    stage=$(cat stage)
    [[ $(cat previous-boot) != "$(cat /proc/sys/kernel/random/boot_id)" ]]
fi
echo "PVE_HOST_INSTALL_STAGE=$stage major=$major kernel=$(uname -r)"

# This disk and its swap file belong to the disposable guest only.
if [[ ! -s guest.swap ]]; then
    install -m 0600 /dev/null guest.swap
    fallocate -l 3G guest.swap
    mkswap guest.swap
fi
swapon guest.swap
swapon --show

case "$stage" in
    prepare)
        ip -o -4 addr show scope global | awk 'NR == 1 {sub(/:$/, "", $2); print $2}' >interface
        [[ -s interface ]]
        PVE_MAIN_INTERFACE=$(cat interface)
        export PVE_MAIN_INTERFACE
        bash ./install_pve.sh
        [[ -s /usr/local/bin/reboot_pve.txt ]]
        reboot_into install
        ;;
    install)
        # Some cloud images run a separate ifupdown2 unit that reboots once
        # more. Do not compete with its package transaction.
        sleep 20
        [[ ! -e /etc/systemd/system/ifupdown2-install.service ]]
        PVE_MAIN_INTERFACE=$(cat interface)
        export PVE_MAIN_INTERFACE
        bash ./install_pve.sh
        [[ ! -e /usr/local/bin/reboot_pve.txt ]]
        reboot_into verify
        ;;
    verify)
        [[ $(uname -r) == *-pve ]]
        version=$(pveversion)
        echo "$version"
        [[ $version == pve-manager/"$major".* ]]
        [[ -s /etc/ssh/ssh_host_rsa_key.pub ]]
        command -v xorriso
        command -v 7zz || command -v 7z || command -v 7za
        services=(pve-cluster pvedaemon pveproxy pvestatd)
        if ((major >= 7)); then services+=(pvescheduler); fi
        ready() {
            local service
            for service in "${services[@]}"; do
                systemctl is-active --quiet "$service" || return 1
            done
            ip -4 route show default | grep -q '^default ' || return 1
            # /api2/json/version requires a ticket on some PVE versions.
            # Exercise the local API and HTTPS UI independently.
            pvesh get /version --output-format json | python3 -c \
                'import json,sys; sys.exit(json.load(sys.stdin)["version"].split(".")[0] != sys.argv[1])' "$major" || return 1
            curl -kfsS --noproxy '*' --connect-timeout 3 --max-time 10 https://127.0.0.1:8006/ | grep -i 'Proxmox' >/dev/null
        }
        deadline=$((SECONDS + 600))
        until ready; do
            if ((SECONDS >= deadline)); then
                systemctl status --no-pager "${services[@]}" || true
                systemctl status --no-pager networking ifupdown2-pre || true
                cat /etc/network/interfaces
                ip -br addr
                ip -4 route
                exit 4
            fi
            sleep 5
        done
        audit=$(dpkg --audit)
        if [[ -n $audit ]]; then printf '%s\n' "$audit"; exit 5; fi
        echo "PVE_HOST_INSTALL_READY kernel=$(uname -r) services=${services[*]} local_api=ok https=ok"
        ;;
    *) echo "Unexpected stage $stage"; exit 6 ;;
esac
