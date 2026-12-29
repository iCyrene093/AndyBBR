#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# Run with a full commit ID. Download completely before executing the installer.
set -eu
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
ref=${1:-}
case "$ref" in *[!a-f0-9]*) exit 2 ;; esac
[ "${#ref}" -eq 40 ] || { echo 'Expected full Git commit.' >&2; exit 2; }
shift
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
curl -qfsSL --proto '=https' --retry 2 "https://raw.githubusercontent.com/iCyrene093/AndyBBR/$ref/install.sh" -o "$tmp/install.sh"
bash "$tmp/install.sh" --ref "$ref" "$@"
