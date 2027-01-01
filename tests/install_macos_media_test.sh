#!/usr/bin/env bash
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
script="$repo/scripts/install_macos_images.sh"
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
cd "$work"
export DOWNLOAD_DIR="$work/media" noninteractive=true
DOWNLOAD_TASKS="$DOWNLOAD_DIR/download.tasks"
DECOMPRESS_TASKS="$DOWNLOAD_DIR/decompress.tasks"
mkdir -p "$DOWNLOAD_DIR/output"
echo keep >"$DOWNLOAD_DIR/output/other"
# Load just the menu and extraction functions. No network or host package changes.
# shellcheck disable=SC1090
source <(sed -n '/^_red() /,/^export DEBIAN_FRONTEND/{ /^export DEBIAN_FRONTEND/!p; }
    /^find_7zip()/,/^check_cdn()/{ /^check_cdn()/!p; }
    /^media_iso_name()/,/^run_noninteractive_action()/{ /^run_noninteractive_action()/!p; }' "$script")
LANG_MODE=en
[[ $(grep -Ec '/-/lfs/[a-f0-9]{64}\|' "$script") == 8 ]]
[[ $(media_iso_name ventura.iso.7z) == ventura.iso ]]
[[ $(media_iso_name plain.7z) == plain.iso ]]
printf '123|ventura.iso.7z\n' >"$DOWNLOAD_TASKS"
remove_media_task "$DOWNLOAD_TASKS" 123
[[ ! -s "$DOWNLOAD_TASKS" ]]
if [[ ${OCV_MEDIA_USE_7ZIP:-} != 1 ]]; then
    cat >7zz <<'STUB'
#!/bin/sh
for opt; do case "$opt" in -o*) dir=${opt#-o} ;; esac; done
printf 'sample' >"$dir/Install macOS.iso"
[ "$(cat "$opt")" != corrupt ]
STUB
    chmod +x 7zz
    export PATH="$work:$PATH"
fi
zip=$(find_7zip)
pid=
archive="$DOWNLOAD_DIR/ventura.iso.7z"
iso="$DOWNLOAD_DIR/ventura.iso"
printf sample >'Install macOS.iso'
if [[ ${OCV_MEDIA_USE_7ZIP:-} == 1 ]]; then
    "$zip" a -t7z "$archive" 'Install macOS.iso' >/dev/null
else
    echo archive >"$archive"
fi
extract_7z
wait "$pid" || { cat "$archive.extract.log"; exit 1; }
show_extracts
cmp 'Install macOS.iso' "$iso"
[[ ! -s "$DECOMPRESS_TASKS" && ! -e "$archive" && ! -e "$archive.extract.ok" ]]
echo corrupt >"$archive"
if extract_7z; then exit 1; fi
cmp 'Install macOS.iso' "$iso"
rm "$iso"
extract_7z
if wait "$pid"; then exit 1; fi
show_extracts
[[ -s "$archive" && ! -e "$iso" && ! -s "$DECOMPRESS_TASKS" && -s "$DOWNLOAD_DIR/output/other" ]]
if compgen -G "$DOWNLOAD_DIR/.macos-extract.*" >/dev/null; then exit 1; fi
echo 'macOS media extraction and preservation checks passed'

# Verify the optional tools independently of the PVE core package transaction.
# shellcheck disable=SC1090
source <(sed -n '/^install_optional_pve_packages()/,/^}/p' "$repo/scripts/install_pve.sh")
(
    # The fixture must not see any locally installed media tools.
    # shellcheck disable=SC2123
    PATH=/nonexistent
    export PVE_INSTALL_RECOMMENDED_PACKAGES=false
    _yellow() { :; }
    apt-get() { echo "$*" >>calls; return 1; }
    for version in buster bullseye bookworm trixie; do
        : >calls
        install_optional_pve_packages
        mapfile -t commands <calls
        [[ ${commands[0]} == *" --no-remove xorriso" ]]
        case "$version" in
            buster|bullseye) [[ ${commands[1]} == *" --no-remove p7zip-full" ]] ;;
            *) [[ ${commands[1]} == *" --no-remove 7zip" ]] ;;
        esac
    done
    xorriso() { :; }
    7zz() { :; }
    : >calls
    install_optional_pve_packages
    [[ ! -s calls ]]
)
