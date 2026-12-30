#!/usr/bin/env bash
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
script="$repo/scripts/install_pve.sh"
eval "$(sed -n '/^configure_bullseye_cloud_udev_wait() {/,/^}/p' "$script")"
grep -Fq "configure_bullseye_cloud_udev_wait \"\$version\"" "$script"
unit=ifupdown2-pre.service
dir="$root/etc/systemd/system/$unit.d"
vendor="$root/lib/systemd/system/$unit"
output="$dir/oneclickvirt-cloud-udev.conf"
mkdir -p "$dir" "$(dirname "$vendor")" "$root/etc/cloud" "$root/etc/udev/rules.d" "$root/etc/network"
printf '%s\n' '[Service]' 'TimeoutSec=180' 'ExecStart=/bin/udevadm settle' >"$vendor"
touch "$root/etc/cloud/cloud-init.disabled" "$root/etc/network/cloud-ifupdown-helper"
chmod +x "$root/etc/network/cloud-ifupdown-helper"
configure_bullseye_cloud_udev_wait bullseye "$root"
test ! -e "$output"
echo 'SUBSYSTEM=="net", ACTION=="add", ENV{INTERFACE}=="eth*|en*", RUN+="/etc/network/cloud-ifupdown-helper"' >"$root/etc/udev/rules.d/75-cloud-ifupdown.rules"
for suite in stretch buster bookworm trixie; do
    configure_bullseye_cloud_udev_wait "$suite" "$root"
    test ! -e "$output"
done
touch "$dir/admin.conf"
configure_bullseye_cloud_udev_wait bullseye "$root"
test ! -e "$output"
rm "$dir/admin.conf"
cp "$vendor" "$vendor.orig"
echo 'ExecStart=/bin/true' >>"$vendor"
configure_bullseye_cloud_udev_wait bullseye "$root"
test ! -e "$output"
cp "$vendor.orig" "$vendor"
configure_bullseye_cloud_udev_wait bullseye "$root"
diff -u <(printf '%s\n' '[Service]' 'TimeoutStartSec=450' 'ExecStart=' 'ExecStart=/bin/udevadm settle --timeout=400') "$output"
echo '# locally modified' >>"$output"
configure_bullseye_cloud_udev_wait bullseye "$root"
grep -Fxq '# locally modified' "$output"
cmp "$vendor.orig" "$vendor"
echo 'Bullseye cloud udev wait tests passed'
