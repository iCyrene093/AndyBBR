#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
version=1.2.0
kernel=$(uname -r)
source_dir=/usr/src/andybbr-$version
module=tcp_andybbr
loadfile=/etc/modules-load.d/andybbr.conf
die() { printf 'AndyBBR: %s\n' "$*" >&2; exit 1; }
has() { command -v "$1" >/dev/null 2>&1; }
headers() { [[ -f /lib/modules/$kernel/build/Makefile ]]; }
ready() { headers && has dkms && has make && has modprobe && (has gcc || has clang || has gcc-12); }

deps() {
    local -a packages=(dkms make)
    local pkg flavor
    if has apt-get; then
        packages+=(gcc kmod iproute2)
        if ! headers; then
            packages+=("linux-headers-$kernel")
        fi
        apt-get update
        DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${packages[@]}"
    elif has dnf || has yum; then
        pkg=dnf
        has dnf || pkg=yum
        packages+=(gcc kmod elfutils-libelf-devel)
        if ! headers; then packages+=("kernel-devel-$kernel"); fi
        "$pkg" -y install "${packages[@]}"
    elif has pacman; then
        packages+=(gcc kmod)
        if ! headers; then
            [[ -r /usr/lib/modules/$kernel/pkgbase ]] || die "Install the matching headers for $kernel first."
            flavor=$(cat "/usr/lib/modules/$kernel/pkgbase")
            [[ $flavor =~ ^[a-zA-Z0-9_+.-]+$ ]] || die 'Invalid kernel package name.'
            packages+=("$flavor-headers")
        fi
        pacman -S --needed --noconfirm "${packages[@]}"
    elif has zypper; then
        packages+=(gcc kmod kernel-devel)
        if ! headers; then packages+=("kernel-${kernel##*-}-devel"); fi
        zypper --non-interactive install "${packages[@]}"
    elif has apk; then
        packages+=(gcc musl-dev kmod)
        if ! headers; then packages+=("linux-${kernel##*-}-dev"); fi
        apk add "${packages[@]}"
    elif has xbps-install; then
        packages+=(gcc kmod)
        if ! headers; then packages+=("linux$(cut -d. -f1,2 <<<"$kernel")-headers"); fi
        xbps-install -y "${packages[@]}"
    else
        die "Provide DKMS, make, kmod, a matching compiler and the headers for $kernel. Then rerun."
    fi
}

main() {
    local ref="" local_dir="" tmp="" mode=install skip=0 f
    local -a files=(Makefile dkms.conf build.sh tcp_andybbr.c)
    while (($#)); do
        case "$1" in
            --ref) ref=${2:?expected Git commit}; shift ;;
            --no-deps) skip=1 ;;
            --remove) mode=remove ;;
            --help|-h) echo 'sudo bash install.sh [--no-deps] [--ref FULL_COMMIT] [--remove]'; return ;;
            *) die "Unknown argument $1" ;;
        esac
        shift
    done
    [[ $EUID == 0 ]] || die 'Run as root.'
    if [[ $mode == remove ]]; then
        [[ $(sysctl -n net.ipv4.tcp_congestion_control) != andybbr ]] || die 'Restore the previous default first.'
        has ip || die "Install iproute2 to check for active route selections."
        if ip -4 route show table all | grep 'congctl .*andybbr' >/dev/null ||
           ip -6 route show table all | grep 'congctl .*andybbr' >/dev/null; then
            die 'Remove AndyBBR route selections first.'
        fi
        if [[ -d /sys/module/$module && $(cat "/sys/module/$module/version") != "$version" ]]; then
            die "A different module version is loaded."
        fi
        if [[ -d /sys/module/$module ]]; then modprobe -r "$module"; fi
        if [[ -d /var/lib/dkms/andybbr/$version ]]; then dkms remove "andybbr/$version" --all; fi
        if [[ -f $loadfile && $(cat "$loadfile") == "$module" ]]; then rm -- "$loadfile"; fi
        echo "Uninstalled. Retained $source_dir for review."
        return
    fi
    [[ $(uname -s) == Linux && $kernel =~ ^(5\.([4-9]|1[0-9])|6\.[0-9]+|7\.[0-9]+)[.~-] ]] || die "Unsupported kernel $kernel"
    [[ -d /lib/modules/$kernel ]] || die 'Run on the host with a matching modules directory.'
    [[ ! -e $loadfile || $(cat "$loadfile") == "$module" ]] || die "Review existing $loadfile first."
    if [[ -d /sys/module/$module && $(cat "/sys/module/$module/version") != "$version" ]]; then
        die 'A different AndyBBR is loaded. Remove it first.'
    fi
    if [[ -n $ref ]]; then
        [[ $ref =~ ^[0-9a-f]{40}$ ]] || die 'Use a full Git commit.'
        tmp=$(mktemp -d)
        # Capture the quoted temporary path before the local variable expires.
        trap "rm -rf -- $(printf '%q' "$tmp")" EXIT
        local_dir="$tmp"
        for f in "${files[@]}"; do
            curl -q --proto '=https' -fsSL --retry 2 "https://raw.githubusercontent.com/iCyrene093/AndyBBR/$ref/$f" -o "$tmp/$f"
        done
    else
        [[ -n ${BASH_SOURCE[0]:-} ]] || die 'Piped installs require --ref FULL_COMMIT.'
        local_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
    fi
    for f in "${files[@]}"; do [[ -s $local_dir/$f ]] || die "Missing $f"; done
    if ! ready && ((skip == 0)); then deps; fi
    ready || die "Install DKMS, kmod, make, a compiler and matching headers for $kernel."
    if dkms status -m andybbr | grep '^andybbr/' | grep -vF "andybbr/$version," >/dev/null; then
        die 'Remove the previous DKMS version first.'
    fi
    if [[ -e $source_dir ]]; then
        for f in "${files[@]}"; do cmp -s "$local_dir/$f" "$source_dir/$f" || die "Conflicting source in $source_dir"; done
    else
        install -d -m 755 "$source_dir"
        for f in "${files[@]}"; do install -m 644 "$local_dir/$f" "$source_dir/$f"; done
    fi
    if [[ ! -d /var/lib/dkms/andybbr/$version ]]; then dkms add -m andybbr -v "$version"; fi
    dkms install -m andybbr -v "$version" -k "$kernel"
    modprobe "$module" || die 'Module load failed. Check kernel log, version and Secure Boot signing policy.'
    [[ $(cat /sys/module/$module/version) == "$version" ]] || die 'Unexpected module version.'
    grep -qw andybbr /proc/sys/net/ipv4/tcp_available_congestion_control || die 'Algorithm not registered.'
    [[ -d /etc/modules-load.d ]] || install -d /etc/modules-load.d
    printf '%s\n' "$module" >"$loadfile"
    echo "AndyBBR $version available on $kernel. TCP default unchanged. See README for per-route activation."
}
main "$@"
