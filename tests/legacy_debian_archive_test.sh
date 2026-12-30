#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
eval "$(sed -n '/^archive_legacy_debian_sources() {/,/^}/p' "$root/scripts/install_pve.sh")"
if stat -c '%a' /dev/null >/dev/null 2>&1; then
    file_mode() { stat -c '%a' "$1"; }
else
    file_mode() { stat -f '%Lp' "$1"; }
    chown() {
        if [[ "${1:-}" == --reference=* ]]; then
            # Both source and staged file are created by this test user.
            return 0
        fi
        command chown "$@"
    }
    chmod() {
        if [[ "${1:-}" == --reference=* ]]; then
            command chmod "$(file_mode "${1#--reference=}")" "$2"
        else
            command chmod "$@"
        fi
    }
fi
mkdir "$dir/sources.list.d"
# These are the six entries shipped in debian-10-genericcloud-amd64.
# Modern awk would otherwise hide an accidental reintroduction of character
# classes that the image's mawk 1.3.3 cannot parse correctly.
if declare -f archive_legacy_debian_sources | grep -Fq '[:space:]'; then
    echo 'Buster mawk needs explicit horizontal whitespace' >&2
    exit 1
fi
cloud=$dir/sources.list.d/cloud.list
for suite in buster buster/updates buster-updates; do
    repo=deb.debian.org/debian
    if [[ $suite == buster/updates ]]; then repo=security.debian.org/debian-security; fi
    printf 'deb http://%s %s main\ndeb-src http://%s %s main\n' "$repo" "$suite" "$repo" "$suite"
done >"$cloud"
printf '\tdeb\t[arch=amd64]\thttp://deb.debian.org/debian\tbuster\tmain\n' >>"$cloud"
sed -e 's|deb.debian.org/|archive.debian.org/|g' -e 's|security.debian.org/|archive.debian.org/|g' "$cloud" >"$dir/expected"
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
cmp "$dir/expected" "$cloud"
archive_legacy_debian_sources 10 "$dir"
cmp "$dir/expected" "$cloud"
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
test "$(file_mode "$dir/sources.list")" = 640

# A cryptographically valid historical signature can still be expired. A
# zero exit status alone must never allow the preflight to pass.
eval "$(sed -n '/^check_stretch_pve_archive() (/,/^)/p' "$root/scripts/install_pve.sh")"
_red() { printf '%s\n' "$*"; }
# The preflight sets a local dir and removes it on exit. Record calls outside it.
request_log=$dir/requests
curl_status=0
curl() { printf 'called\n' >>"$request_log"; return "$curl_status"; }
gpgv() { printf '[GNUPG:] %s test\n' "$status"; }
status=EXPKEYSIG
check_stretch_pve_archive 10 x86_64
check_stretch_pve_archive 9 aarch64
test ! -e "$request_log"
if check_stretch_pve_archive 9 x86_64 >"$dir/result"; then exit 1; fi
test "$(wc -l <"$request_log")" -eq 2
grep -q EXPKEYSIG "$dir/result"
status=BADSIG
if check_stretch_pve_archive 9 x86_64; then exit 1; fi
status=GOODSIG
check_stretch_pve_archive 9 x86_64
curl_status=22
if check_stretch_pve_archive 9 x86_64; then exit 1; fi
