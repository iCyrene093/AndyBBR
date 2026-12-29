#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
sha256sum install.sh Makefile build.sh dkms.conf tcp_andybbr.c > SHA256SUMS
