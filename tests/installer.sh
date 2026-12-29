#!/bin/bash
# No root access, network, package manager or DKMS writes.
set -euo pipefail
cd "$(dirname "$0")/.."
bash -n install.sh
sh -n bootstrap.sh
sha256sum -c SHA256SUMS
tmpdir=$(mktemp -d)
trap 'rm -rf -- "$tmpdir"' EXIT
(
  sed '/^main "\$@"/d' install.sh >"$tmpdir/functions"
  source "$tmpdir/functions"
  version=1.5.0
  older_managed 1.3.0
  older_managed 1.4.19
  for v in 1.5.0 1.5.1 1.10.0 2.0.0 1.2.0 1.03.0 1.4.beta; do
    if older_managed "$v";then echo "Unexpected upgrade: $v";exit 1;fi
  done
)
export source_test=$tmpdir
cp install.sh dkms.conf build.sh Makefile tcp_andybbr.c SHA256SUMS "$tmpdir/"
# Stub only transport, root check and the final installer entry.
{
  echo 'id() { echo 0; }'
  echo 'curl() { cp "$source_test/$1" "$1"; }'
  echo 'bash() { echo invoked >"$source_test/result"; }'
  sed 's/^fetch().*/fetch() { curl "$1"; }/' bootstrap.sh
} >"$tmpdir/mock"
sh "$tmpdir/mock"
test -s "$tmpdir/result"
for file in install.sh dkms.conf Makefile build.sh tcp_andybbr.c SHA256SUMS; do
  rm -f "$tmpdir/result"
  echo invalid >"$tmpdir/$file"
  if sh "$tmpdir/mock" >/dev/null 2>&1 || test -e "$tmpdir/result";then exit 1;fi
  cp "$file" "$tmpdir/"
done
echo 'Installer tests passed'
