#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
eval "$(sed -n '/^archive_legacy_debian_sources() {/,/^}/p' "$root/scripts/install_pve.sh")"
mkdir "$dir/sources.list.d"
cat >"$dir/sources.list" <<'LIST'
deb http://deb.debian.org/debian buster main contrib
deb [arch=amd64 signed-by=/key.gpg] https://security.debian.org/ buster/updates main
deb https://deb.debian.org/debian-security bullseye-security main
deb https://deb.debian.org/debian bullseye main
deb https://deb.debian.org/debian bookworm main
deb https://my.mirror.invalid/debian buster main
# deb https://deb.debian.org/debian buster main
LIST
cp "$dir/sources.list" "$dir/original"
extra=$dir/sources.list.d/backports.list
printf '%s\n' 'deb-src http://deb.debian.org/debian/ bullseye-backports main # keep' >"$extra"
chmod 640 "$dir/sources.list"
archive_legacy_debian_sources 12 "$dir"
archive_legacy_debian_sources 13 "$dir"
cmp "$dir/original" "$dir/sources.list"
test ! -e "$dir/sources.list.ocv-original"
archive_legacy_debian_sources 10 "$dir"
grep -Fxq 'deb http://archive.debian.org/debian buster main contrib' "$dir/sources.list"
grep -Fxq 'deb [arch=amd64 signed-by=/key.gpg] https://archive.debian.org/debian-security buster/updates main' "$dir/sources.list"
grep -Fxq 'deb https://deb.debian.org/debian-security bullseye-security main' "$dir/sources.list"
test ! -e "$extra.ocv-original"
archive_legacy_debian_sources 11 "$dir"
grep -Fxq 'deb https://archive.debian.org/debian-security bullseye-security main' "$dir/sources.list"
grep -Fxq 'deb-src http://archive.debian.org/debian/ bullseye-backports main # keep' "$extra"
cmp <(tail -n4 "$dir/original") <(tail -n4 "$dir/sources.list")
cp "$dir/sources.list" "$dir/after"
archive_legacy_debian_sources 11 "$dir"
cmp "$dir/after" "$dir/sources.list"
cmp "$dir/original" "$dir/sources.list.ocv-original"
test "$(stat -c%a "$dir/sources.list")" = 640
