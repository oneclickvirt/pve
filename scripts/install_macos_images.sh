#!/bin/bash
# BEGIN shared image_mirror.sh (keep in sync with scripts/image_mirror.sh)
#!/bin/sh
# Shared POSIX helpers for node-first image downloads.
# Existing callers pass their CDN and upstream URLs after the node candidate.

: "${DUFS_MIRROR_BASE:=${ONECLICKVIRT_IMAGE_MIRROR_URL:-https://www.spiritlhl.com}}"

image_mirror_system() {
    _mirror_name=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | tr '-' '_')
    for _mirror_os in rockylinux almalinux openwrt openeuler opensuse archlinux debian ubuntu alpine centos oracle fedora gentoo kali void freebsd devuan windows macos; do
        case "$_mirror_name" in
            *"$_mirror_os"*) printf '%s\n' "$_mirror_os"; return 0 ;;
        esac
    done
    printf '%s\n' misc
}

image_mirror_arch() {
    _mirror_name=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
    case "$_mirror_name" in
        *arm64*|*aarch64*) printf '%s\n' arm64 ;;
        *armv7*|*armhf*|*arm_*) printf '%s\n' arm ;;
        *) printf '%s\n' amd64 ;;
    esac
}

image_mirror_path_for_release() {
    _mirror_repo=$1
    _mirror_tag=$2
    _mirror_asset=$3
    case "$_mirror_repo" in
        template) printf 'pve/kvm/macos/amd64/%s\n' "$_mirror_asset"; return 0 ;;
        pve_kvm_images|kvm_images) _mirror_root=pve/kvm ;;
        pve_lxc_images|lxc_amd64_images|lxc_arm_images) _mirror_root=pve/lxc ;;
        incus_images|lxd_images)
            _mirror_kind=lxc
            case "$(printf '%s %s' "$_mirror_tag" "$_mirror_asset" | tr '[:upper:]' '[:lower:]')" in *kvm*) _mirror_kind=kvm ;; esac
            _mirror_root=${_mirror_repo%_images}/$_mirror_kind
            ;;
        docker|containerd|podman) _mirror_root=runtime/$_mirror_repo ;;
        *) return 1 ;;
    esac
    printf '%s/%s/%s/%s\n' "$_mirror_root" "$(image_mirror_system "$_mirror_asset")" "$(image_mirror_arch "$_mirror_asset")" "$_mirror_asset"
}

image_mirror_url() {
    [ "${ONECLICKVIRT_IMAGE_MIRROR_DISABLE:-false}" != true ] || return 0
    printf '%s/%s\n' "${DUFS_MIRROR_BASE%/}" "${1#/}"
}

# Print node URL, then every supplied CDN/upstream URL in the original order.
image_mirror_candidates_for_release() {
    _mirror_path=$(image_mirror_path_for_release "$1" "$2" "$3") || return 1
    image_mirror_url "$_mirror_path"
    shift 3
    for _mirror_url in "$@"; do
        [ -n "$_mirror_url" ] && printf '%s\n' "$_mirror_url"
    done
}

# Infer a release candidate list from an original URL.  CDN wrappers used by
# existing scripts often contain the GitHub URL after the CDN prefix; those
# wrappers are retained after the node candidate.
image_mirror_candidates_for_url() {
    _mirror_url=$1
    case "$_mirror_url" in
        *https://github.com/oneclickvirt/*/releases/download/*)
            _mirror_origin=${_mirror_url#*https://github.com/oneclickvirt/}
            _mirror_repo=${_mirror_origin%%/*}
            _mirror_release=${_mirror_origin#*/releases/download/}
            _mirror_tag=${_mirror_release%%/*}
            _mirror_asset=${_mirror_release#*/}
            if _mirror_path=$(image_mirror_path_for_release "$_mirror_repo" "$_mirror_tag" "$_mirror_asset"); then
                image_mirror_url "$_mirror_path"
            fi
            printf '%s\n' "$_mirror_url"
            _mirror_canonical="https://github.com/oneclickvirt/${_mirror_origin}"
            [ "$_mirror_canonical" = "$_mirror_url" ] || printf '%s\n' "$_mirror_canonical"
            ;;
        *https://cnb.cool/oneclickvirt/template/-/git/raw/*/macos/*)
            _mirror_asset=${_mirror_url##*/}
            image_mirror_url "pve/kvm/macos/amd64/$_mirror_asset"
            printf '%s\n' "$_mirror_url"
            _mirror_canonical="https://cnb.cool/oneclickvirt/template/-/git/raw/${_mirror_url#*https://cnb.cool/oneclickvirt/template/-/git/raw/}"
            [ "$_mirror_canonical" = "$_mirror_url" ] || printf '%s\n' "$_mirror_canonical"
            ;;
        *https://cnb.cool/oneclickvirt/template/-/lfs/*)
            _mirror_canonical="https://cnb.cool/oneclickvirt/template/-/lfs/${_mirror_url#*https://cnb.cool/oneclickvirt/template/-/lfs/}"
            image_mirror_url "__mirror/resolve?source=$_mirror_canonical"
            printf '%s\n' "$_mirror_url"
            [ "$_mirror_canonical" = "$_mirror_url" ] || printf '%s\n' "$_mirror_canonical"
            ;;
        *)
            printf '%s\n' "$_mirror_url"
            if [ -n "${cdn_success_url:-}" ]; then
                case "$_mirror_url" in
                    "$cdn_success_url"https://*) printf '%s\n' "${_mirror_url#"$cdn_success_url"}" ;;
                esac
            fi
            ;;
    esac
}

# Download with the node first.  The output is replaced only after a complete
# successful transfer; callers retain their historical fallback URLs.
image_mirror_download_release() (
    _mirror_output=$1
    _mirror_repo=$2
    _mirror_tag=$3
    _mirror_asset=$4
    shift 4
    image_mirror_download_candidates "$_mirror_output" <<EOF_CANDIDATES
$(image_mirror_candidates_for_release "$_mirror_repo" "$_mirror_tag" "$_mirror_asset" "$@")
EOF_CANDIDATES
)

image_mirror_download_url() (
    _mirror_output=$1
    _mirror_url=$2
    shift 2
    image_mirror_download_candidates "$_mirror_output" "$@" <<EOF_CANDIDATES
$(image_mirror_candidates_for_url "$_mirror_url")
EOF_CANDIDATES
)

# A subshell owns its temporary-file trap, leaving the caller's traps intact.
image_mirror_download_candidates() (
    _mirror_output=$1
    _mirror_attempts=${2:-4}
    _mirror_delay=1
    shift "$#"
    _mirror_seen='|'
    while IFS= read -r _mirror_candidate; do
        [ -n "$_mirror_candidate" ] || continue
        case "$_mirror_seen" in *"|$_mirror_candidate|"*) continue ;; esac
        _mirror_seen="$_mirror_seen$_mirror_candidate|"
        set -- "$@" "$_mirror_candidate"
    done

    _mirror_tmp=$(mktemp "${_mirror_output}.dufs.XXXXXX") || return 1
    trap 'rm -f -- "$_mirror_tmp"' 0
    trap 'exit 130' INT
    trap 'exit 143' TERM
    _mirror_unreachable=false
    while [ "$_mirror_attempts" -gt 0 ] && [ "$#" -gt 0 ]; do
        # Each candidate gets one attempt before any transient failures are retried.
        for _mirror_candidate do
            shift
            case "$_mirror_candidate" in
                "${DUFS_MIRROR_BASE%/}/"*)
                    [ "$_mirror_unreachable" = false ] || continue
                    _mirror_primary=true
                    _mirror_connect=${DUFS_MIRROR_CONNECT_TIMEOUT:-3}
                    _mirror_idle=${DUFS_MIRROR_IDLE_TIMEOUT:-10}
                    ;;
                *)
                    _mirror_primary=false
                    _mirror_connect=${DUFS_FALLBACK_CONNECT_TIMEOUT:-8}
                    _mirror_idle=${DUFS_FALLBACK_IDLE_TIMEOUT:-20}
                    ;;
            esac

            printf '[image-mirror] trying %s\n' "$_mirror_candidate" >&2
            if _mirror_http=$(curl -fL --retry 0 --connect-timeout "$_mirror_connect" \
                --speed-time "$_mirror_idle" --speed-limit 1024 \
                --max-time "${DUFS_DOWNLOAD_MAX_TIME:-86400}" -w '%{http_code}' \
                -o "$_mirror_tmp" -- "$_mirror_candidate"); then
                if [ -s "$_mirror_tmp" ] &&
                    ! LC_ALL=C head -c 512 "$_mirror_tmp" | LC_ALL=C grep -aEiq '<!doctype[[:space:]]+html|<html([[:space:]>]|$)'; then
                    mv -f -- "$_mirror_tmp" "$_mirror_output"
                    return $?
                fi
                printf '[image-mirror] empty or HTML response from %s\n' "$_mirror_candidate" >&2
            else
                _mirror_rc=$?
                if [ "$_mirror_primary" = true ]; then
                    case "$_mirror_rc" in
                        5|6|7|28|35|60) _mirror_unreachable=true ;;
                    esac
                else
                    case "$_mirror_rc:$_mirror_http" in
                        5:*|6:*|7:*|18:*|28:*|35:*|52:*|55:*|56:*|22:408|22:429|22:5??)
                            set -- "$@" "$_mirror_candidate"
                            ;;
                    esac
                fi
            fi
            rm -f -- "$_mirror_tmp"
        done
        _mirror_attempts=$((_mirror_attempts - 1))
        if [ "$_mirror_attempts" -gt 0 ] && [ "$#" -gt 0 ]; then
            sleep "$_mirror_delay"
            _mirror_delay=$((_mirror_delay * 2))
        fi
    done
    printf '[image-mirror] all candidates failed for %s\n' "$_mirror_output" >&2
    return 1
)
# END shared image_mirror.sh
# images build from https://github.com/oneclickvirt/macos
# https://github.com/oneclickvirt/pve
# 2025.05.09

set -e
LANG_MODE="zh"
while [[ $# -gt 0 ]]; do
    case "$1" in
    --lang=*)
        LANG_MODE="${1#*=}"
        shift
        ;;
    *)
        echo "Unknown option: $1"
        echo "Available options: --lang=zh|en"
        exit 1
        ;;
    esac
done

_red() { echo -e "\033[31m\033[01m$*\033[0m"; }
_green() { echo -e "\033[32m\033[01m$*\033[0m"; }
_yellow() { echo -e "\033[33m\033[01m$*\033[0m"; }
_blue() { echo -e "\033[36m\033[01m$*\033[0m"; }

_text() {
    local zh="$1"
    local en="$2"
    if [[ "$LANG_MODE" == "en" ]]; then
        echo "$en"
    else
        echo "$zh"
    fi
}

is_noninteractive() {
    case "${noninteractive:-}" in
    true | TRUE | True | 1 | yes | YES | Yes | y | Y)
        return 0
        ;;
    esac
    case "${NONINTERACTIVE:-}" in
    true | TRUE | True | 1 | yes | YES | Yes | y | Y)
        return 0
        ;;
    esac
    return 1
}

reading() {
    local prompt="$1"
    local var_name="$2"
    local default_value="${3:-}"
    if is_noninteractive; then
        printf -v "$var_name" '%s' "$default_value"
        _yellow "noninteractive=true, using default for ${var_name}: ${default_value:-<empty>}"
    else
        read -rp "$(_green "$prompt")" "$var_name"
    fi
}
return_action_error() {
    if is_noninteractive; then
        return 1
    fi
    return 0
}
export DEBIAN_FRONTEND=noninteractive
utf8_locale=$(locale -a 2>/dev/null | grep -i -m 1 -E "UTF-8|utf8")
if [[ -z "$utf8_locale" ]]; then
    _yellow "$(_text "未找到 UTF-8 本地化" "No UTF-8 locale found")"
else
    export LC_ALL="$utf8_locale"
    export LANG="$utf8_locale"
    export LANGUAGE="$utf8_locale"
    _green "$(_text "本地化已设置为 $utf8_locale" "Locale set to $utf8_locale")"
fi

DOWNLOAD_DIR="/var/lib/vz/template/iso"
DOWNLOAD_TASKS="$DOWNLOAD_DIR/download.tasks"
DECOMPRESS_TASKS="$DOWNLOAD_DIR/decompress.tasks"
if [ ! -d "$DOWNLOAD_DIR" ]; then
    _red "$(_text "目录 $DOWNLOAD_DIR 不存在。请检查路径是否正确。" "Directory $DOWNLOAD_DIR does not exist. Please check the path.")"
    exit 1
fi
touch "$DOWNLOAD_TASKS" "$DECOMPRESS_TASKS"
rm -f "${DOWNLOAD_TASKS}.tmp" "${DECOMPRESS_TASKS}.tmp"

find_7zip() {
    command -v 7zz || command -v 7z || command -v 7za
}

remove_media_task() {
    local tasks=$1 id=$2
    awk -F '|' -v id="$id" '$1 != id' "$tasks" >"$tasks.tmp" && mv "$tasks.tmp" "$tasks"
}

check_cdn() {
    local o_url=$1
    local shuffled_cdn_urls=($(shuf -e "${cdn_urls[@]}")) # 打乱数组顺序
    for cdn_url in "${shuffled_cdn_urls[@]}"; do
        if curl -4 -sL -k "$cdn_url$o_url" --max-time 6 | grep -q "success" >/dev/null 2>&1; then
            export cdn_success_url="$cdn_url"
            return
        fi
        sleep 0.5
    done
    export cdn_success_url=""
}

check_cdn_file() {
    if [ "${WITHOUTCDN^^}" = "TRUE" ]; then
        export cdn_success_url=""
        _yellow "WITHOUTCDN=TRUE, skip CDN acceleration"
        return
    fi
    check_cdn "https://raw.githubusercontent.com/spiritLHLS/ecs/main/back/test"
    if [ -n "$cdn_success_url" ]; then
        _yellow "CDN available, using CDN"
    else
        _yellow "No CDN available, using original links"
        export cdn_success_url=""
    fi
}

cdn_urls=("https://cdn0.spiritlhl.top/" "http://cdn1.spiritlhl.net/" "http://cdn2.spiritlhl.net/" "http://cdn3.spiritlhl.net/" "http://cdn4.spiritlhl.net/")
check_cdn_file
target_path="/var/lib/vz/template/iso/opencore.iso"
origin_url="https://github.com/oneclickvirt/macos/raw/refs/heads/main/EFI/opencore.iso"
final_url="${cdn_success_url}${origin_url}"
if [ ! -f "$target_path" ]; then
    _yellow "File not found: $target_path"
    _yellow "Downloading opencore.iso from: $([ -n "$cdn_success_url" ] && echo "$final_url" || echo "$origin_url")"
    wget "$([ -n "$cdn_success_url" ] && echo "$final_url" || echo "$origin_url")" -O "$target_path" && chmod 644 "$target_path"
    _yellow "Download completed and permissions set."
fi

declare -A files=(
    [1]="high-sierra.iso.7z|5.23|https://cnb.cool/oneclickvirt/template/-/lfs/81ae1e766f12f94a283ee51a2b3a0c274ce31b578acdce7eddd22c5ff8cd045e|5226471630"
    [2]="mojave.iso.7z|6.03|https://cnb.cool/oneclickvirt/template/-/lfs/4145b12588e14c933ad0d3e527b4e1f701b882d505d9dae463349f5062f7b6b1|6032600963"
    [3]="catalina.iso.7z|8.33|https://cnb.cool/oneclickvirt/template/-/lfs/660078c8a258c8bcde62c49897e5415751f5a17d30d40749a06ae81dc9b1c424|8178081717"
    [4]="big‑sur.iso.7z|12.21|https://cnb.cool/oneclickvirt/template/-/lfs/e15404924199bcf92c6421980a74ad5fdde1dd18a83551726648bd0a1417133a|13154181520"
    [5]="monterey.iso.7z|12.36|https://cnb.cool/oneclickvirt/template/-/lfs/520f9e35fb4981bc171945d398f4587f780ab2f8dbfb4bf3a9463b2401ccb148|13257099123"
    [6]="ventura.iso.7z|12.31|https://cnb.cool/oneclickvirt/template/-/lfs/5f735c627d352f0677b6594e3e5f783467a35e34512fc8c6ae31349fce0c9677|13212673700"
    [7]="sonoma.iso.7z|14.41|https://cnb.cool/oneclickvirt/template/-/lfs/b35ff92067171d72519df05a066d3494b7fdb0eac1603b0a8803c98716707e9c|14644126387"
    [8]="sequoia.iso.7z|15.02|https://cnb.cool/oneclickvirt/template/-/lfs/f22ad0a9eba713645b566fd6a45f55a0daf9f481e6872cca2407856c6fd33b45|16398983272"
)

print_menu() {
    _blue "=== $(_text "macOS 下载器 菜单" "macOS Downloader Menu") ==="
    for i in {1..8}; do
        IFS='|' read -r name size url <<<"${files[$i]}"
        _yellow "  $i) $(_text "下载" "Download") $name ($(_text "大小" "Size"): ${size}GB)"
    done
    _yellow "100) $(_text "显示当前下载任务" "Show current download tasks")"
    _yellow "101) $(_text "删除下载任务及文件" "Delete a download task and file")"
    _yellow "102) $(_text "解压 .7z 文件" "Extract 7z archives")"
    _yellow "103) $(_text "显示当前解压任务" "Show current extraction tasks")"
    _yellow "104) $(_text "删除解压任务及文件" "Delete an extraction task and file")"
    _yellow "  0) $(_text "退出" "Exit")"
}

get_remote_size() {
    local url=$1
    local file_hash=$(basename "$url")
    for i in {1..8}; do
        IFS='|' read -r name size url_info exact_size <<<"${files[$i]}"
        if [[ "$url_info" == *"$file_hash"* ]]; then
            echo "$exact_size"
            return
        fi
    done
    echo "5368709120"
}

get_avail_space() {
    df --output=avail -B1 "$DOWNLOAD_DIR" | tail -1
}

start_download() {
    local fileName=$1 url=$2
    local size avail req
    for i in {1..8}; do
        IFS='|' read -r name _ url_info exact_size <<<"${files[$i]}"
        if [[ "$name" == "$fileName" ]]; then
            size="$exact_size"
            break
        fi
    done
    if [[ -z "$size" ]]; then
        _red "$(_text "错误：无法获取文件大小" "Error: Unable to determine file size")"
        return_action_error; return $?
    fi
    avail=$(get_avail_space)
    req=$((size * 2 + 2 * 1024 * 1024 * 1024))
    if ((avail < req)); then
        _red "$(_text "空间不足: 可用=${avail} 字节, 需要=${req} 字节" "Insufficient space: available=${avail} bytes, required=${req} bytes")"
        return_action_error; return $?
    fi
    # Keep the original CNB LFS link after the classified node candidate.
    # A standalone worker keeps working when this interactive menu exits.
    local worker
    worker=$(mktemp "$DOWNLOAD_DIR/.mirror-worker.XXXXXX") || return 1
    {
        printf '%s\n' '#!/usr/bin/env bash'
        declare -f image_mirror_system image_mirror_arch image_mirror_path_for_release \
            image_mirror_url image_mirror_candidates_for_release \
            image_mirror_download_release image_mirror_download_candidates
        printf 'DUFS_MIRROR_BASE=%q\n' "$DUFS_MIRROR_BASE"
        printf 'ONECLICKVIRT_IMAGE_MIRROR_DISABLE=%q\n' "${ONECLICKVIRT_IMAGE_MIRROR_DISABLE:-false}"
        printf 'trap %q EXIT\n' 'rm -f -- "$0"'
        printf 'image_mirror_download_release %q template main %q %q\n' \
            "$DOWNLOAD_DIR/$fileName" "$fileName" "$url"
    } >"$worker"
    nohup bash "$worker" >"$DOWNLOAD_DIR/$fileName.log" 2>&1 </dev/null &
    pid=$!
    echo "$pid|$fileName|$url|$size" >>"$DOWNLOAD_TASKS"
    _green "$(_text "下载开始: PID=$pid, 文件路径=$DOWNLOAD_DIR/$fileName" "Download started: PID=$pid, path=$DOWNLOAD_DIR/$fileName")"
}

show_downloads() {
    if [[ ! -s "$DOWNLOAD_TASKS" ]]; then
        _yellow "$(_text "没有下载任务" "No download tasks")"
        return
    fi
    while IFS='|' read -r pid file url size_bytes; do
        if ps -p "$pid" >/dev/null 2>&1; then
            downloaded=$(find "$DOWNLOAD_DIR" -maxdepth 1 -type f \( -name "$file" -o -name "$file.dufs.*" \) -printf '%s\n' 2>/dev/null | sort -nr | head -n 1)
            downloaded=${downloaded:-0}
            if [[ -n "$size_bytes" && "$size_bytes" -gt 0 ]]; then
                pct=$(awk "BEGIN{printf \"%.2f\", $downloaded*100/$size_bytes}")
                _blue "PID $pid: $file — $downloaded/$size_bytes 字节 ($pct%)，路径=$DOWNLOAD_DIR/$file"
            else
                _blue "PID $pid: $file — $downloaded 字节 (总大小未知)，路径=$DOWNLOAD_DIR/$file"
            fi
        else
            _yellow "PID $pid: $(_text "未运行 ▶ 从任务列表移除" "not running ▶ removing from task list")"
            remove_media_task "$DOWNLOAD_TASKS" "$pid"
        fi
    done <"$DOWNLOAD_TASKS"
}

delete_download() {
    reading "$(_text "输入要删除的下载 PID" "Enter download PID to delete"): " pid "${MACOS_DOWNLOAD_PID:-${MACOS_TASK_PID:-}}"
    if ! [[ "$pid" =~ ^[1-9][0-9]+$ ]]; then
        _red "$(_text "未指定下载 PID" "Download PID is required")"
        return_action_error; return $?
    fi
    if ! grep -q "^$pid|" "$DOWNLOAD_TASKS"; then
        _red "$(_text "PID $pid 未找到" "PID $pid not found")"
        return_action_error; return $?
    fi
    line=$(grep "^$pid|" "$DOWNLOAD_TASKS")
    file=${line#*|}
    file=${file%%|*}
    kill "$pid" 2>/dev/null || true
    rm -f "$DOWNLOAD_DIR/$file" "$DOWNLOAD_DIR/$file.log"
    remove_media_task "$DOWNLOAD_TASKS" "$pid"
    _green "$(_text "已删除下载任务: $file，路径=$DOWNLOAD_DIR/$file" "Deleted download task for $file, path=$DOWNLOAD_DIR/$file")"
}

media_iso_name() {
    local name=${1%.7z}
    printf '%s.iso\n' "${name%.iso}"
}

extract_media_worker() {
    local sevenzip=$1 archive=$2 target=$3 work child
    local -a images
    work=$(mktemp -d "${archive%/*}/.macos-extract.XXXXXXXX") || return 1
    trap 'rm -rf -- "$work"' EXIT
    trap 'kill "$child" 2>/dev/null || true; wait "$child" || true; exit 143' TERM
    "$sevenzip" e -y -aou -ssc- '-ir!*.iso' "-o$work" -- "$archive" &
    child=$!
    wait "$child" || exit 1
    trap - TERM
    shopt -s nullglob nocaseglob
    images=("$work"/*.iso)
    [[ ${#images[@]} == 1 && -f "${images[0]}" && ! -L "${images[0]}" && -s "${images[0]}" ]] || exit 1
    [[ ! -e "$target" && ! -L "$target" ]] || exit 1
    ln -n "${images[0]}" "$target" || exit 1
    [[ "${images[0]}" -ef "$target" ]] || exit 1
    printf '%s\n' "$$" >"$archive.extract.ok"
    exit 0
}

extract_7z() {
    local -a archives=("$DOWNLOAD_DIR"/*.7z)
    [[ -f "${archives[0]:-}" ]] || archives=()
    if [[ ${#archives[@]} -eq 0 ]]; then
        _yellow "$(_text "目录中无 .7z 文件" "No .7z archives found in $DOWNLOAD_DIR")"
        return_action_error; return $?
    fi
    _blue "$(_text "可用 .7z 归档:" "Available .7z archives:")"
    for i in "${!archives[@]}"; do
        num=$((i + 1))
        _yellow "  $num) $(basename "${archives[i]}")"
    done
    reading "$(_text "选择要解压的索引" "Select index to extract"): " idx "${MACOS_EXTRACT_INDEX:-${MACOS_IMAGE_INDEX:-1}}"
    if ! [[ "$idx" =~ ^[0-9]+$ ]] || ((idx < 1 || idx > ${#archives[@]})); then
        _red "$(_text "无效选择" "Invalid selection")"
        return_action_error; return $?
    fi
    local sevenzip archive expected_iso
    if ! sevenzip=$(find_7zip); then
        apt-get install -y --no-install-recommends --no-remove 7zip ||
            apt-get install -y --no-install-recommends --no-remove p7zip-full || true
        sevenzip=$(find_7zip) || { _red "7-Zip unavailable"; return 1; }
    fi
    archive="${archives[$((idx - 1))]}"
    [[ -f "$archive" && ! -L "$archive" && "$archive" != *"|"* && "$archive" != *$'\n'* ]] || return 1
    expected_iso=$(media_iso_name "$(basename "$archive")")
    if [[ -e "$DOWNLOAD_DIR/$expected_iso" || -L "$DOWNLOAD_DIR/$expected_iso" ]]; then
        _red "$(_text "目标文件已存在" "Target already exists"): $expected_iso"
        return_action_error; return $?
    fi
    # Keep partial extractions out of PVE's ISO list. A successful 7-Zip
    # exit and a single regular ISO are required before publishing.
    nohup bash -c "$(declare -f extract_media_worker); extract_media_worker \"\$@\"" ocv-extract \
        "$sevenzip" "$archive" "$DOWNLOAD_DIR/$expected_iso" >"$archive.extract.log" 2>&1 </dev/null &
    pid=$!
    echo "$pid|$(basename "$archive")" >>"$DECOMPRESS_TASKS"
    _green "$(_text "开始解压: PID=$pid, 归档路径=$DOWNLOAD_DIR/$(basename "$archive")" "Extraction started: PID=$pid, path=$DOWNLOAD_DIR/$(basename "$archive")")"
}

show_extracts() {
    local pid archive expected_iso
    if [[ ! -s "$DECOMPRESS_TASKS" ]]; then
        _yellow "$(_text "没有解压任务" "No extraction tasks")"
        return
    fi
    while IFS='|' read -r pid archive; do
        if ps -p "$pid" >/dev/null 2>&1; then
            _blue "PID $pid: $(_text "正在解压" "extracting") $archive，路径=$DOWNLOAD_DIR/$archive"
        else
            expected_iso=$(media_iso_name "$archive")
            if [[ -s "$DOWNLOAD_DIR/$expected_iso" && -f "$DOWNLOAD_DIR/$archive.extract.ok" &&
                  $(cat "$DOWNLOAD_DIR/$archive.extract.ok") == "$pid" ]]; then
                _green "$(_text "解压成功: $expected_iso 已创建" "Extraction successful: $expected_iso created")"
                rm -f -- "$DOWNLOAD_DIR/$archive" "$DOWNLOAD_DIR/$archive.extract.log" "$DOWNLOAD_DIR/$archive.log" "$DOWNLOAD_DIR/$archive.extract.ok"
            else
                _red "$(_text "解压结果未确认，已保留原始文件" "Extraction unconfirmed, original files retained")"
            fi
            remove_media_task "$DECOMPRESS_TASKS" "$pid"
        fi
    done <"$DECOMPRESS_TASKS"
    if [[ ! -s "$DECOMPRESS_TASKS" ]]; then
        _yellow "$(_text "没有活跃的解压任务" "No active extraction tasks")"
    fi
}

delete_extract() {
    reading "$(_text "输入要删除的解压 PID" "Enter extraction PID to delete"): " pid "${MACOS_EXTRACT_PID:-${MACOS_TASK_PID:-}}"
    if ! [[ "$pid" =~ ^[1-9][0-9]+$ ]]; then
        _red "$(_text "未指定解压 PID" "Extraction PID is required")"
        return_action_error; return $?
    fi
    if ! grep -q "^$pid|" "$DECOMPRESS_TASKS"; then
        _red "$(_text "PID $pid 未找到" "PID $pid not found")"
        return_action_error; return $?
    fi
    line=$(grep "^$pid|" "$DECOMPRESS_TASKS")
    archive=${line#*|}
    if ps -p "$pid" >/dev/null 2>&1; then
        kill "$pid" 2>/dev/null && _yellow "$(_text "已终止解压进程 PID=$pid" "Terminated extraction process PID=$pid")" || _red "$(_text "无法终止进程 PID=$pid" "Could not terminate process PID=$pid")"
    fi
    rm -f "$DOWNLOAD_DIR/$archive.extract.log" 2>/dev/null
    rm -f -- "$DOWNLOAD_DIR/$archive.extract.ok"
    remove_media_task "$DECOMPRESS_TASKS" "$pid"
    _green "$(_text "已删除解压任务: $archive，路径=$DOWNLOAD_DIR/$archive" "Deleted extraction task for $archive, path=$DOWNLOAD_DIR/$archive")"
}

run_noninteractive_action() {
    local action="${MACOS_IMAGE_ACTION:-status}"
    local idx pair fname fsize furl fexact_size
    case "$action" in
    status | show)
        show_downloads
        show_extracts
        ;;
    show-downloads)
        show_downloads
        ;;
    show-extracts)
        show_extracts
        ;;
    download)
        idx="${MACOS_IMAGE_INDEX:-}"
        if ! [[ "$idx" =~ ^[1-8]$ ]]; then
            _red "$(_text "MACOS_IMAGE_INDEX 必须是 1 到 8" "MACOS_IMAGE_INDEX must be between 1 and 8")"
            return 1
        fi
        pair=${files[$idx]}
        IFS='|' read -r fname fsize furl fexact_size <<<"$pair"
        start_download "$fname" "$furl"
        ;;
    extract)
        extract_7z
        ;;
    delete-download)
        delete_download
        ;;
    delete-extract)
        delete_extract
        ;;
    exit | none)
        ;;
    *)
        _red "$(_text "未知 MACOS_IMAGE_ACTION: $action" "Unknown MACOS_IMAGE_ACTION: $action")"
        return 1
        ;;
    esac
}

if is_noninteractive; then
    run_noninteractive_action
    exit $?
fi

while true; do
    print_menu
    reading "$(_text "选择操作" "Choice"): " choice "0"
    case "$choice" in
    [1-8])
        clear
        pair=${files[$choice]}
        IFS='|' read -r fname fsize furl fexact_size <<<"$pair"
        start_download "$fname" "$furl"
        ;;
    100)
        clear
        show_downloads
        ;;
    101)
        delete_download
        sleep 5
        clear
        ;;
    102)
        clear
        extract_7z
        ;;
    103)
        clear
        show_extracts
        ;;
    104)
        delete_extract
        sleep 5
        clear
        ;;
    0)
        _green "$(_text "退出程序" "Exit")"
        exit 0
        ;;
    *)
        clear
        _red "$(_text "无效选项" "Invalid option")"
        ;;
    esac
    echo
done
