#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# Stable entry point. With no commit, consume the published main manifest.
set -eu
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
ref=main
case "${1:-}" in
    ""|--*) ;;
    *) ref=$1; shift
       case "$ref" in *[!a-f0-9]*) exit 2 ;; esac
       [ "${#ref}" -eq 40 ] || exit 2 ;;
esac
has() { command -v "$1" >/dev/null 2>&1; }
[ "$(id -u)" = 0 ] || { echo 'Run as root.' >&2; exit 1; }
if ! has bash || ! has curl; then
    for arg in "$@"; do
        case "$arg" in --no-deps|--check|--remove) echo 'Bootstrap requires Bash and curl with this option.' >&2; exit 1 ;; esac
    done
    if has apt-get; then
        apt-get update
        DEBIAN_FRONTEND=noninteractive apt-get install -y --no-remove --no-install-recommends bash curl ca-certificates
    elif has dnf; then dnf -y install bash curl ca-certificates
    elif has yum; then yum -y install bash curl ca-certificates
    elif has pacman; then pacman -S --needed --noconfirm bash curl ca-certificates
    elif has zypper; then zypper --non-interactive install bash curl ca-certificates
    elif has apk; then apk add bash curl ca-certificates
    elif has xbps-install; then xbps-install -y bash curl ca-certificates
    else echo 'Install Bash, curl and CA certificates.' >&2; exit 1
    fi
fi
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
trap 'exit 1' HUP INT TERM
cd "$tmp"
base="https://raw.githubusercontent.com/iCyrene093/AndyBBR/$ref"
fetch() { curl -qfsSL --proto '=https' --retry 2 "$base/$1" -o "$1"; }
fetch SHA256SUMS
for file in install.sh Makefile build.sh dkms.conf tcp_andybbr.c; do
    fetch "$file"
    expected=$(awk -v f="$file" 'NF==2 && $2==f {print $1}' SHA256SUMS)
    case "$expected" in *[!a-f0-9]*) exit 1 ;; esac
    [ "${#expected}" -eq 64 ] || exit 1
    printf '%s  %s\n' "$expected" "$file" | sha256sum -c -
done
bash ./install.sh "$@"
