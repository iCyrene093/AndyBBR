#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
version=1.5.0
kernel=$(uname -r)
source_dir=/usr/src/andybbr-$version
module=tcp_andybbr
loadfile=/etc/modules-load.d/andybbr.conf
die() { printf 'AndyBBR: %s\n' "$*" >&2; exit 1; }
has() { command -v "$1" >/dev/null 2>&1; }
# A matching Makefile alone is insufficient, especially after rolling upgrades.
supported() { [[ $1 =~ ^(5\.([4-9]|1[0-9])|6\.[0-9]+|7\.[0-9]+)[.~-][a-zA-Z0-9.+_~-]+$ ]]; }
headers() {
    local tree=/lib/modules/$1/build
    [[ -f $tree/Makefile && -f $tree/include/generated/autoconf.h ]] &&
        grep -Fqx "#define UTS_RELEASE \"$1\"" "$tree/include/generated/utsrelease.h" 2>/dev/null
}
toolchain() {
    local config=/lib/modules/$1/build/include/generated/autoconf.h major
    if grep -qs '^#define CONFIG_CC_IS_CLANG 1' "$config"; then
        major=$(sed -n 's/^#define CONFIG_CLANG_VERSION \([0-9]*\).*/\1/p' "$config")
        if [[ $major =~ ^[0-9]+$ ]] && ((major >= 10000)); then echo "clang-$((major/10000))"; else echo clang; fi
    else
        major=$(sed -n 's/^#define CONFIG_GCC_VERSION \([0-9]*\).*/\1/p' "$config")
        if [[ $major =~ ^[0-9]+$ ]] && ((major >= 10000)); then echo "gcc-$((major/10000))"; else echo gcc; fi
    fi
}
llvm_tools() {
    local tool
    for tool in clang ld.lld llvm-ar llvm-nm llvm-objcopy llvm-strip llvm-objdump llvm-readelf; do
        has "$tool$1" || return 1
    done
}
compiler_ok() {
    local cc
    cc=$(toolchain "$1")
    if [[ $cc == clang* ]]; then
        llvm_tools "${cc#clang}" && return 0
        llvm_tools "" || return 1
        if [[ $cc == clang-* ]]; then
            local installed
            installed=$(clang -dumpversion)
            [[ ${installed%%.*} =~ ^[0-9]+$ && ${installed%%.*} -ge ${cc#clang-} ]] || return 1
        fi
        return 0
    else has "$cc" || has gcc; fi
}
manager=unknown
for candidate in apt-get dnf yum pacman zypper apk xbps-install; do
    if has "$candidate"; then manager=$candidate; break; fi
done
header_package() {
    local flavor k=$1
    case $manager in
        apt-get)
            case "$k" in
                *-pve)
                    if apt-cache show "pve-headers-$k" >/dev/null 2>&1 &&
                       ! apt-cache show "proxmox-headers-$k" >/dev/null 2>&1; then
                        echo "pve-headers-$k"
                    else
                        echo "proxmox-headers-$k"
                    fi ;;
                *) echo "linux-headers-$k" ;;
            esac ;;
        dnf|yum)
            case "$k" in
                *uek*) echo "kernel-uek-devel-$k" ;;
                *-rt*|*.rt[0-9]*) echo "kernel-rt-devel-$k" ;;
                *) echo "kernel-devel-$k" ;;
            esac ;;
        pacman)
            [[ -f /usr/lib/modules/$k/pkgbase ]] || return 1
            flavor=$(cat "/usr/lib/modules/$k/pkgbase")
            [[ $flavor =~ ^[a-zA-Z0-9_][a-zA-Z0-9_+.-]*$ ]] || return 1
            echo "$flavor-headers" ;;
        zypper) echo "kernel-devel kernel-${k##*-}-devel" ;;
        apk) echo "linux-${k##*-}-dev" ;;
        xbps-install) echo "linux$(cut -d. -f1,2 <<<"$k")-headers" ;;
        *) return 1 ;;
    esac
}
apt_updated=0
packages() {
    (($#)) || return 0
    echo "Dependencies ($manager): $*"
    case $manager in
        apt-get)
            if (( ! apt_updated )); then apt-get update || return 1; apt_updated=1; fi
            DEBIAN_FRONTEND=noninteractive apt-get install -y --no-remove --no-install-recommends "$@" ;;
        dnf|yum) "$manager" -y install "$@" ;;
        pacman) pacman -S --needed --noconfirm "$@" ;;
        zypper) zypper --non-interactive install --no-recommends "$@" ;;
        apk) apk add "$@" ;;
        xbps-install) xbps-install -y "$@" ;;
        *) echo "Install the listed dependencies using your distribution's package manager." >&2; return 1 ;;
    esac
}
common_deps() {
    local cmd ip_pkg=iproute2
    local -a missing=()
    case $manager in dnf|yum) ip_pkg=iproute ;; esac
    for cmd in dkms make; do has "$cmd" || missing+=("$cmd"); done
    if ! has modprobe || ! has modinfo; then missing+=(kmod); fi
    has ip || missing+=("$ip_pkg")
    has cmp || missing+=(diffutils)
    if [[ -n $ref ]] && ! has curl; then missing+=(curl ca-certificates); fi
    if [[ $mode == global && -f $desired ]]; then
        if ! has lsattr || ! has chattr; then missing+=(e2fsprogs); fi
        if ! has flock; then
            case $manager in apt-get) missing+=(util-linux) ;; apk) missing+=(flock) ;; *) missing+=(util-linux) ;; esac
        fi
    fi
    if ((${#missing[@]})); then
        echo "Missing packages: ${missing[*]}"
        ((check)) && return 0
        (( ! skip )) || die 'Install missing dependencies or omit --no-deps.'
        packages "${missing[@]}" || die 'Failed to install required tools.'
        hash -r
        for cmd in dkms make modprobe modinfo ip cmp; do has "$cmd" || die "Still missing $cmd."; done
        if [[ -n $ref ]]; then has curl || die 'Still missing curl.'; fi
    fi
}
# Installed image identity, never a version guessed from uname or the newest kernel.
debian_image() {
    local k=$1 name entry status ver arch source ID='' VERSION_CODENAME=''
    [[ -r /etc/os-release && -r /usr/share/keyrings/debian-archive-keyring.gpg ]] || return 1
    . /etc/os-release
    [[ $ID == debian && $VERSION_CODENAME =~ ^[a-z]+$ ]] || return 1
    for name in "linux-image-$k" "linux-image-$k-unsigned"; do
        entry=$(dpkg-query -W -f='${db:Status-Status} ${Version} ${Architecture} ${source:Package}' "$name" 2>/dev/null) || continue
        read -r status ver arch source <<<"$entry"
        [[ $status == installed && $arch == "$(dpkg --print-architecture)" &&
           ($source == linux || $source == linux-signed-"$arch") &&
           $ver =~ ^[0-9][0-9a-zA-Z.+~-]*$ && $arch =~ ^[a-z0-9]+$ ]] || continue
        printf '%s %s %s\n' "$ver" "$arch" "$VERSION_CODENAME"
        return 0
    done
    return 1
}

# The fixed bootstrap verifies only install.sh and the four build inputs.
# Keep the helper inline. Its only output files are authenticated .debs.
snapshot_fetch() {
    python3 -I - "$@" <<'PY_SNAPSHOT'
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
from urllib.request import urlopen

kernel, version, arch, suite, dest = sys.argv[1:]
header = "linux-headers-" + kernel
base = "https://snapshot.debian.org"
cache = Path("/var/cache/apt/archives")
key = "/usr/share/keyrings/debian-archive-keyring.gpg"
dest = Path(dest)
env = dict(os.environ, LC_ALL="C")

def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as f:
        for block in iter(lambda: f.read(1024 * 1024), b""):
            h.update(block)
    return h.hexdigest()

def candidates():
    # The API supplies timestamps only. APT authenticates the index and files.
    with urlopen(f"{base}/mr/binary/{header}/{version}/binfiles?fileinfo=1", timeout=12) as response:
        data = json.loads(response.read(1024 * 1024))
    dates = {}
    for item in data["result"]:
        if item["architecture"] != arch:
            continue
        for rec in data["fileinfo"][item["hash"]]:
            archive, stamp = rec["archive_name"], rec["first_seen"]
            if archive in ("debian-security", "debian") and re.fullmatch(r"[0-9]{8}T[0-9]{6}Z", stamp):
                dates.setdefault(archive, stamp)
    if "debian-security" in dates:
        yield "debian-security", dates["debian-security"], suite + "-security"
    if "debian" in dates:
        if "~bpo" in version:
            yield "debian", dates["debian"], suite + "-backports"
        else:
            yield "debian", dates["debian"], suite
            yield "debian", dates["debian"], suite + "-proposed-updates"

def fetch(root, archive, stamp, release):
    print(f"{kernel}: checking Debian Snapshot {release} {stamp}", flush=True)
    for sub in ("lists", "empty", "downloads"):
        (root / sub).mkdir(mode=0o755)
    shutil.chown(root / "downloads", user="_apt")
    config = root / "apt.conf"
    # Do not run the host's update hooks or consult its sources in this APT process.
    config.write_text(f'Dir::Etc::Parts "{root}/empty"; Dir::Etc::main "/dev/null";\n')
    sources = root / "snapshot.list"
    sources.write_text(f"deb [arch={arch} signed-by={key} check-valid-until=no] "
                       f"{base}/archive/{archive}/{stamp}/ {release} main\n")
    local = dict(env, APT_CONFIG=str(config))
    opts = ["-o", f"Dir::Etc::sourcelist={sources}", "-o", "Dir::Etc::sourceparts=-",
            "-o", f"Dir::State::lists={root}/lists", "-o", "Dir::State::status=/dev/null",
            "-o", "Dir::Cache::pkgcache=", "-o", "Dir::Cache::srcpkgcache=",
            "-o", "Acquire::Languages=none", "-o", "Acquire::https::Timeout=15",
            "-o", "Acquire::Retries=1", "-o", "APT::Update::Error-Mode=any"]

    def apt(cmd, *args):
        return subprocess.check_output([cmd, *opts, *args], env=local, cwd=root / "downloads",
                                       universal_newlines=True, timeout=100)

    apt("apt-get", "update")
    pending, files = [header], {}
    while pending:
        name = pending.pop()
        if name in files:
            continue
        info = apt("apt-cache", "show", name + "=" + version)
        record = dict(re.findall(r"^([A-Za-z0-9-]+): (.+)$", info.split("\n\n")[0], re.M))
        if (record.get("Package") != name or record.get("Version") != version
                or record.get("Architecture") not in ((arch,) if name == header else (arch, "all"))
                or not re.fullmatch(r"[a-f0-9]{64}", record.get("SHA256", ""))):
            raise ValueError("unexpected package metadata for " + name)
        files[name] = record["SHA256"]
        for dep in record.get("Depends", "").split(","):
            pkg = dep.strip().split()[0] if dep.strip() else ""
            if not re.fullmatch(r"linux-(headers|kbuild)-[0-9][a-z0-9.+~-]*", pkg):
                continue
            if pkg.startswith("linux-kbuild-"):
                installed = subprocess.run(["dpkg-query", "-W", "-f=${db:Status-Status} ${Version}", pkg],
                                           stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                           universal_newlines=True).stdout.split()
                if (len(installed) == 2 and installed[0] == "installed" and
                        subprocess.call(["dpkg", "--compare-versions", installed[1], "ge", version]) == 0):
                    continue
            pending.append(pkg)
    # Never expose historical repositories to the system dependency solver.
    for name, expected in files.items():
        for path in cache.glob(name + "_*.deb"):
            if not path.is_symlink() and path.is_file() and digest(path) == expected:
                shutil.copyfile(path, root / "downloads" / path.name)
                break
        else:
            apt("apt-get", "download", name + "=" + version)
    with tempfile.TemporaryDirectory(dir=dest) as stage:
        copies = []
        for deb in (root / "downloads").glob("*.deb"):
            if deb.is_symlink() or not deb.is_file():
                raise ValueError("unexpected download")
            copies.append(shutil.copyfile(deb, Path(stage) / deb.name))
        if sorted(map(digest, copies)) != sorted(files.values()):
            raise ValueError("snapshot package SHA-256 mismatch")
        for deb in copies:
            Path(deb).replace(dest / Path(deb).name)

try:
    for archive, stamp, release in candidates():
        try:
            with tempfile.TemporaryDirectory(dir="/var/tmp", prefix="andy-index.") as tmp:
                root = Path(tmp)
                root.chmod(0o755)
                fetch(root, archive, stamp, release)
            sys.exit(0)
        except (OSError, ValueError, subprocess.SubprocessError) as exc:
            print("Snapshot unavailable:", exc, file=sys.stderr)
except (OSError, ValueError, KeyError, TypeError) as exc:
    print("Snapshot lookup failed:", exc, file=sys.stderr)
sys.exit(1)
PY_SNAPSHOT
}

snapshot_headers() {
    local k=$1 ver=$2 arch=$3 suite=$4 dir plan
    if ! python3 -I -c 'import ssl, urllib.request' 2>/dev/null; then
        packages python3 ca-certificates || return 1
    fi
    dir=$(mktemp -d "$tmp/headers.XXXXXXXX") || return 1
    snapshot_fetch "$k" "$ver" "$arch" "$suite" "$dir" || return 1
    local -a args=(--no-remove --no-install-recommends --reinstall install "$dir"/*.deb)
    plan=$(LC_ALL=C apt-get -s "${args[@]}") || return 1
    if grep -Eq '^(Remv |Inst (linux-image-|linux-signed-))' <<<"$plan"; then
        echo "Refusing kernel image changes while restoring $k headers." >&2
        return 1
    fi
    DEBIAN_FRONTEND=noninteractive apt-get -y "${args[@]}" || return 1
    headers "$k" && [[ -s /lib/modules/$k/build/Module.symvers ]]
}

cached_header() {
    local spec=$1 file hashes sha
    compgen -G "/var/cache/apt/archives/${spec%%=*}_*.deb" >/dev/null || return 1
    hashes=$(apt-cache show "$spec" 2>/dev/null | awk '/^SHA256: / {print $2}') || return 1
    [[ -n $hashes ]] || return 1
    for file in /var/cache/apt/archives/"${spec%%=*}"_*.deb; do
        [[ -f $file && ! -L $file ]] || continue
        sha=$(sha256sum "$file") || continue
        grep -Fxq "${sha%% *}" <<<"$hashes" && return 0
    done
    return 1
}

apt_headers() {
    local k=$1 name=$2 identity='' ver='' arch='' suite='' spec
    local -a names=("$name")
    if [[ $k == *-pve ]]; then
        names=("proxmox-headers-$k" "pve-headers-$k")
    elif identity=$(debian_image "$k"); then
        read -r ver arch suite <<<"$identity"
    fi
    # APT checks cached packages against its own index. Never trust a bare .deb.
    for name in "${names[@]}"; do
        spec=$name${ver:+=$ver}
        if cached_header "$spec" &&
           DEBIAN_FRONTEND=noninteractive apt-get --no-download --no-remove --no-install-recommends \
               --reinstall -y install "$spec" && headers "$k"; then
            return 0
        fi
    done
    if ((apt_updated)) || apt-get update; then
        apt_updated=1
        for name in "${names[@]}"; do
            spec=$name${ver:+=$ver}
            apt-cache show "$spec" 2>/dev/null | grep -Fx "Package: $name" >/dev/null || continue
            if DEBIAN_FRONTEND=noninteractive apt-get --no-remove --no-install-recommends \
                --reinstall -y install "$spec" && headers "$k"; then
                return 0
            fi
        done
    fi
    echo "No usable exact APT headers for $k." >&2
    [[ -n $ver ]] || return 1
    snapshot_headers "$k" "$ver" "$arch" "$suite"
}

prepare_kernel() {
    local k=$1 names cc
    local -a pkgs=()
    if ! headers "$k"; then
        names=$(header_package "$k") || names=''
        echo "$k: missing or mismatched headers (${names:-manual setup required})"
        if ((skip)) || [[ -z $names ]]; then return 1; fi
        if [[ $manager == apt-get ]]; then
            apt_headers "$k" "$names" || return 1
        else
            read -r -a pkgs <<<"$names"
            packages "${pkgs[@]}" || return 1
        fi
        headers "$k" || { echo "No exact UTS_RELEASE match for $k." >&2; return 1; }
    fi
    if ! compiler_ok "$k"; then
        (( ! skip )) || return 1
        cc=$(toolchain "$k")
        if [[ $cc == clang* ]]; then
            if [[ $manager == apt-get && $cc == clang-* ]]; then
                packages "$cc" "llvm-${cc#clang-}" "lld-${cc#clang-}" || packages clang llvm lld || return 1
            else
                packages clang llvm lld || return 1
            fi
        else
            pkgs=(gcc)
            case $manager in
                dnf|yum) pkgs+=(elfutils-libelf-devel) ;;
                apk) pkgs+=(musl-dev) ;;
                apt-get) if [[ $cc != gcc ]] && apt-cache show "$cc" >/dev/null 2>&1; then pkgs=("$cc"); fi ;;
            esac
            packages "${pkgs[@]}" || return 1
        fi
        compiler_ok "$k" || return 1
    fi
    echo "$k: verified headers, compiler target $(toolchain "$k")"
}
other_kernels=()
discover_kernels() {
    local path k
    for path in /lib/modules/*; do
        k=${path##*/}
        [[ -d $path && $k != "$kernel" ]] && supported "$k" || continue
        [[ -f /boot/vmlinuz-$k || -f /boot/vmlinux-$k || -f $path/vmlinuz || -f $path/modules.builtin ]] || continue
        other_kernels+=("$k")
    done
}
check_kernel() {
    local k=$1
    if headers "$k"; then
        if compiler_ok "$k"; then echo "$k: headers and compiler present"
        else echo "$k: missing compiler for $(toolchain "$k")"; fi
    else
        echo "$k: missing or mismatched headers ($(header_package "$k" || echo manual))"
    fi
}
install_kernel() {
    local k=$1
    verify_kernel "$k" && return 0
    dkms install -m andybbr -v "$version" -k "$k" || return 1
    verify_kernel "$k"
}
verify_kernel() {
    local k=$1
    LC_ALL=C dkms status -m andybbr -v "$version" -k "$k" | grep -Eq ":[[:space:]]*installed([[:space:]]|$)" || return 1
    [[ $(modinfo -k "$k" -F version "$module" 2>/dev/null) == "$version" &&
       $(modinfo -k "$k" -F vermagic "$module") == "$k "* ]]
}

state=/var/lib/andybbr
key=net.ipv4.tcp_congestion_control
unit=/etc/systemd/system/andybbr.service
link=/etc/systemd/system/sysinit.target.wants/andybbr.service
fallback=/etc/sysctl.d/99-zz-andybbr.conf
tmp=''
activating=0
reload=0

# tcp-edge reads desired.conf on every run and repairs its managed copy.
# Suppress only the bbr assignment. Keep its other checks, timer and path active.
edge=/var/lib/tcp-edge/sysctl-guard
desired=$edge/desired.conf
edge_state=$state/tcp-edge
edge_pattern='^[[:space:]]*net[./]ipv4[./]tcp_congestion_control[[:space:]]*=[[:space:]]*bbr[[:space:]]*$'
edge_locked=0

edge_lock() {
    local script=/usr/local/bin/tcp-edge-sysctl-guard.sh
    if ((edge_locked)); then return 0; fi
    has flock && has lsattr && has chattr || die 'tcp-edge integration needs flock, lsattr and chattr.'
    [[ -f $script ]] && grep -qF '/run/tcp-edge-sysctl-guard.lockfile' "$script" ||
        die 'Unknown tcp-edge lock protocol. Review the guard before proceeding.'
    exec 9>/run/tcp-edge-sysctl-guard.lockfile
    flock -w 15 9 || die 'tcp-edge guard is busy.'
    edge_locked=1
    managed=$(cat "$edge/managed.path")
    case "$managed" in
        /etc/sysctl.d/99-tcp-edge.conf|/etc/sysctl.d/99-tcp-edge-managed.conf|/etc/sysctl.d/99-zz-tcp-edge.conf) ;;
        *) die 'Unrecognized tcp-edge managed path.' ;;
    esac
    local file
    for file in "$managed" "$desired"; do
        [[ -f $file && ! -L $file && $(stat -c '%u:%h' "$file") == 0:1 ]] ||
            die "Unexpected file ownership or link: $file"
    done
}

immutable() {
    local attrs
    attrs=$(lsattr -d "$1") || return 1
    case "${attrs%% *}" in *i*) echo yes ;; *) echo no ;; esac
}

replace_config() {
    local target=$1 source=$2 protected=$3 temp
    if ! cmp -s "$source" "$target"; then
        temp=$(mktemp "$target.andybbr.XXXXXX") || return 1
        if ! cp --preserve=all "$target" "$temp" || ! cat "$source" >"$temp"; then
            rm -f "$temp"
            return 1
        fi
        if [[ $protected == yes ]]; then chattr -i "$target" || { rm -f "$temp"; return 1; }; fi
        if ! mv -fT "$temp" "$target"; then
            if [[ $protected == yes ]]; then chattr +i "$target" || :; fi
            rm -f "$temp"
            return 1
        fi
    fi
    if [[ $protected == yes ]]; then chattr +i "$target" || return 1; fi
    cmp -s "$source" "$target" && [[ $(immutable "$target") == "$protected" ]]
}

edge_check() {
    [[ $(cat "$edge_state/path") == "$managed" ]] || return 1
    local file
    for file in "$desired" "$managed"; do
        cmp -s "$file" "$edge_state/original" || cmp -s "$file" "$edge_state/paused" ||
            { echo "External change in $file. Review $edge_state before retrying." >&2; return 1; }
    done
}

edge_prepare() {
    if [[ ! -d $edge_state ]]; then
        [[ -f $desired && -f $edge/managed.path ]] || return 0
        grep -Eq "$edge_pattern" "$desired" || return 0
    fi
    edge_lock
    if [[ ! -d $edge_state ]]; then
        cmp -s "$desired" "$managed" && grep -qxF '# tcp-edge managed sysctl config' "$desired" ||
            die 'tcp-edge files differ or have an unknown format.'
        [[ $(grep -Ec "$edge_pattern" "$desired") == 1 ]] || die 'Ambiguous tcp-edge policy.'
        local staging
        staging=$(mktemp -d "$state/.edge.XXXXXX")
        printf '%s\n' "$managed" >"$staging/path"
        cp "$desired" "$staging/original"
        immutable "$desired" >"$staging/desired.flag"
        immutable "$managed" >"$staging/managed.flag"
        sed -E "s|($edge_pattern)|# AndyBBR paused: \1|" "$desired" >"$staging/paused"
        if grep -Eq '^[[:space:]]*net[./]ipv4[./]tcp_congestion_control[[:space:]]*=' "$staging/paused"; then
            die 'Another tcp-edge algorithm setting is present.'
        fi
        mv "$staging" "$edge_state"
    fi
    edge_check || die 'Refusing to overwrite modified tcp-edge files.'
}

edge_apply() {
    local action=$1
    [[ -d $edge_state ]] || return 0
    edge_check || return 1
    replace_config "$desired" "$edge_state/$action" "$(cat "$edge_state/desired.flag")" || return 1
    replace_config "$managed" "$edge_state/$action" "$(cat "$edge_state/managed.flag")" || return 1
    echo "tcp-edge bbr rule: $action. Other guard rules retained."
}

# Match only a standalone sysctl command. Never run or source inspected files.
writers=$state/writers
direct='(/(usr/)?s?bin/)?sysctl[[:blank:]]+(-[qw]+[[:blank:]]+)*net[./]ipv4[./]tcp_congestion_control=bbr[[:blank:]]*$'
schedule='(@(reboot|hourly|daily|weekly|monthly|yearly|annually|midnight)|([0-9*/,~-]+[[:blank:]]+){4}[0-9*/,~-]+)'
cron_rule="^[[:blank:]]*$schedule[[:blank:]]+root[[:blank:]]+$direct"
condition=/etc/systemd/system
skip_rule='ConditionPathExists=!/var/lib/andybbr/active'

dedicated_unit() {
    local config
    [[ $1 =~ ^[A-Za-z0-9_.-]+\.service$ && -d /run/systemd/system ]] || return 1
    config=$(systemctl cat "$1" 2>/dev/null) || return 1
    grep -Eq '^[[:blank:]]*Type=oneshot[[:blank:]]*$' <<<"$config" &&
        [[ $(grep -Ec '^[[:blank:]]*Exec[A-Za-z]+[[:blank:]]*=' <<<"$config") == 1 ]] &&
        grep -Eq "^[[:blank:]]*ExecStart=$direct" <<<"$config" &&
        ! grep -Eq '^[[:blank:]]*(User|RootDirectory|RootImage|PrivateNetwork|NetworkNamespacePath|RemainAfterExit)[[:blank:]]*=' <<<"$config"
}

unit_condition() { printf '[Unit]\n%s\n' "$skip_rule"; }

pause_writers() {
    local file name path entry stage
    for file in /etc/crontab /etc/cron.d/* /var/spool/cron/* /var/spool/cron/crontabs/* \
                /etc/rc.local /etc/systemd/system/*.service /usr/lib/systemd/system/*.service \
                /etc/cron.{hourly,daily,weekly,monthly}/*; do
        [[ -f $file ]] || continue
        grep -Eq '^[[:space:]]*[^#[:space:]].*(tcp_congestion_control[[:space:]]*=[[:space:]]*bbr([^[:alnum:]_]|$)|echo[[:space:]]+bbr.*tcp_congestion_control)' "$file" || continue
        name=${file##*/}
        if [[ $file == */systemd/system/*.service ]] && dedicated_unit "$name"; then
            path=$condition/$name.d/90-andybbr.conf
            [[ ! -f $writers/units/$name ]] || continue
            [[ ! -e $path && ! -L $path ]] || die "Review existing $path first."
            mkdir -p "$writers/units" "$(dirname "$path")"
            unit_condition >"$writers/units/$name"
            install -m 644 "$writers/units/$name" "$path"
            echo "Suspended dedicated bbr unit: $name"
        elif [[ $file == /etc/crontab || $file == /etc/cron.d/* ]] &&
             [[ $name =~ ^[A-Za-z0-9_-]+$ && ! -L $file && $(stat -c '%u:%h' "$file") == 0:1 ]] &&
             grep -Eq "$cron_rule" "$file" && [[ $(immutable "$file") == no ]]; then
            entry=$writers/cron/${file#/etc/}
            [[ ! -e $entry ]] || die "Review changes to $file first."
            mkdir -p "$(dirname "$entry")"
            stage=$(mktemp -d "$state/.cron.XXXXXX")
            cp "$file" "$stage/original"
            sed -E "s%($cron_rule)%# AndyBBR paused: \\1%" "$file" >"$stage/paused"
            cmp -s "$file" "$stage/original" || die "$file changed during installation."
            mv "$stage" "$entry"
            replace_config "$file" "$entry/paused" no || die "Cannot update $file."
            echo "Suspended standalone bbr cron command in $file"
        else
            echo "Warning: possible independent bbr writer in $file. Review it manually." >&2
        fi
    done
}

restore_writers() {
    local entry path
    for entry in "$writers"/units/*.service; do
        [[ -f $entry ]] || continue
        path=$condition/${entry##*/}.d/90-andybbr.conf
        if [[ -e $path || -L $path ]]; then
            [[ ! -L $path ]] && cmp -s "$entry" "$path" || { echo "Review changed $path" >&2; return 1; }
            rm "$path" || return 1
            reload=1
        fi
    done
    for entry in "$writers"/cron/crontab "$writers"/cron/cron.d/*; do
        [[ -f $entry/original ]] || continue
        path=/etc/${entry#"$writers/cron/"}
        [[ -f $path && ! -L $path ]] || return 1
        cmp -s "$path" "$entry/original" && continue
        cmp -s "$path" "$entry/paused" || { echo "Review changed $path" >&2; return 1; }
        replace_config "$path" "$entry/original" no || return 1
    done
    rm -rf -- "$writers" || return 1
}

default_cc() { cat /proc/sys/net/ipv4/tcp_congestion_control; }
choose() {
    printf '%s\n' "$1" >/proc/sys/net/ipv4/tcp_congestion_control || return 1
    [[ $(default_cc) == "$1" ]]
}

# Generate deterministic files. Never overwrite a pre-existing foreign file.
contents() {
    case "$1" in
        "$loadfile") echo "$module" ;;
        "$fallback") echo "$key = andybbr" ;;
        "$unit") cat <<'UNIT'
[Unit]
Description=Select AndyBBR for new TCP connections
DefaultDependencies=no
After=local-fs.target systemd-modules-load.service systemd-sysctl.service
Before=network-pre.target sysinit.target
ConditionPathExists=/var/lib/andybbr/active

[Service]
Type=oneshot
ExecStart=/bin/sh -ec 'modprobe tcp_andybbr && echo andybbr > /proc/sys/net/ipv4/tcp_congestion_control'
RemainAfterExit=yes

[Install]
WantedBy=sysinit.target
UNIT
            ;;
        *) return 1 ;;
    esac
}

check_file() {
    local path=$1
    if [[ -e $path || -L $path ]]; then
        [[ -f $path && ! -L $path && -f $state/mode ]] &&
            contents "$path" | cmp -s - "$path" || die "Review existing $path first."
    fi
}

put_file() {
    local path=$1
    [[ ! -e $path ]] || return 0
    mkdir -p "$(dirname "$path")"
    contents "$path" >"$tmp/config"
    install -m 644 "$tmp/config" "$path"
}

check_config() {
    check_file "$loadfile"
    [[ $1 == global ]] || return 0
    check_file "$fallback"
    check_file "$unit"
    if [[ -e $link || -L $link ]]; then
        [[ -L $link && $(readlink "$link") == "$unit" && -f $state/mode ]] ||
            die "Review existing $link first."
    fi
}

# Only remove files whose contents still match the installer.
deactivate() {
    local old path
    old=$(cat "$state/previous") || return 1
    [[ $old =~ ^[a-zA-Z0-9_.+-]{1,15}$ && $old != andybbr ]] || return 1
    if [[ -d $edge_state ]]; then
        edge_lock
        edge_apply original || return 1
        rm -rf -- "$edge_state" || return 1
    fi
    restore_writers || return 1
    rm -f "$state/active" || return 1
    if [[ -d /run/systemd/system && -f $unit ]]; then
        systemctl stop andybbr.service || return 1
    fi
    if [[ -L $link && $(readlink "$link") == "$unit" ]]; then rm "$link" || return 1; fi
    for path in "$unit" "$fallback"; do
        [[ -f $path && ! -L $path ]] || continue
        if contents "$path" | cmp -s - "$path"; then
            rm "$path" || return 1
            reload=1
        fi
    done
    if ((reload)) && [[ -d /run/systemd/system ]]; then systemctl daemon-reload || return 1; fi
    if [[ $(default_cc) == andybbr ]]; then
        choose "$old" || { echo "Cannot restore $old. Load its kernel module and retry." >&2; return 1; }
    fi
    echo "TCP default: $(default_cc) (original: $old)."
}

cleanup() {
    if ((activating)); then
        echo 'Activation interrupted. Reverting the global selection.' >&2
        deactivate || echo "Rollback incomplete. Check $state and retry --remove." >&2
    fi
    if [[ -n $tmp ]]; then rm -rf -- "$tmp"; fi
}

activate() {
    edge_prepare
    activating=1
    pause_writers
    edge_apply paused || die "Failed to pause tcp-edge bbr rule."
    if [[ -d /run/systemd/system ]]; then
        put_file "$unit"
        mkdir -p "$(dirname "$link")"
        if [[ ! -L $link ]]; then ln -s "$unit" "$link"; fi
        systemctl daemon-reload
        touch "$state/active"
        systemctl restart andybbr.service
    else
        put_file "$fallback"
        touch "$state/active"
        choose andybbr
    fi
    [[ $(default_cc) == andybbr ]] || die 'Could not select AndyBBR.'
    activating=0
    echo "TCP default: andybbr (original: $(cat "$state/previous"))."
}

remove_module() {
    local mode routes old
    [[ -f $state/mode ]] || die 'No managed installation. Use the installer matching the installed version.'
    mode=$(cat "$state/mode")
    [[ $mode == global || $mode == module ]] || die 'Invalid installation state.'
    check_config "$mode"
    if [[ $mode == global ]]; then deactivate || die "Cannot restore default. State retained in $state."; fi
    [[ $(default_cc) != andybbr ]] || die 'Restore your manually selected TCP default first.'
    has ip || die 'Install iproute2 to check route selections.'
    routes=$(ip -4 route show table all && ip -6 route show table all)
    if grep -Eq 'congctl (lock )?andybbr([[:space:]]|$)' <<<"$routes"; then
        die 'Remove custom AndyBBR routes and repeat --remove.'
    fi
    rm -f "$loadfile"
    if [[ -d /sys/module/$module ]] && ! modprobe -r "$module"; then
        echo 'Module still loaded. Existing sockets can finish. Unload with modprobe -r tcp_andybbr when idle or reboot.' >&2
    fi
    for old in "${retire[@]}"; do
        dkms remove "andybbr/$old" --all
        rm -f "$state/retained-$old"
    done
    if [[ -d /var/lib/dkms/andybbr/$version ]]; then dkms remove "andybbr/$version" --all; fi
    rm -f "$state/mode" "$state/previous"
    rmdir "$state" 2>/dev/null || :
    echo "Uninstalled. Retained $source_dir and build dependencies."
}

# Only retire an uninstalled, failed stock 1.3.0 registration. Never
# delete a source directory or touch modules used by another kernel.
recover_failed_130() {
    local old=/var/lib/dkms/andybbr/1.3.0 log status saved
    [[ -d $old && ! -L $old && ! -d /sys/module/tcp_andybbr &&
       ! -e $state/mode && ! -e $loadfile ]] || return 0
    status=$(LC_ALL=C dkms status -m andybbr -v 1.3.0) || return 0
    [[ $status == 'andybbr/1.3.0: added' || $status == 'andybbr, 1.3.0: added' ]] || return 0
    [[ $(readlink -f "$old/source") == /usr/src/andybbr-1.3.0 ]] || return 0
    log=$old/build/make.log
    [[ -s $log && ! -L $log ]] || return 0
    (cd "$old/source" && sha256sum --check --status <<'SUMS'
4abf53dbfa4e9f9d33df67417e4ae7dbd5b6fd00d7731067bd428f5f890ce75b  Makefile
67d7b338ed9bc6841a1f2395847db56c639557de14931f7958804f2601a82086  build.sh
68288c5940354b42bccfebe1cf27f6df39db3104c1c917b701607d9b7b166673  dkms.conf
0a28c4dbca34aa0e4ea3d344413371b2cdaf9f5f6bc335e8d6d4f139461ce50f  tcp_andybbr.c
SUMS
    ) || return 0
    saved=$(mktemp -d /var/lib/andybbr-failed-1.3.0-XXXXXXXX)
    cp -p "$log" "$saved/make.log"
    cp -a /usr/src/andybbr-1.3.0 "$saved/source"
    echo "Saved the failed 1.3.0 build log and sources in $saved."
    dkms remove andybbr/1.3.0 --all
}

# Only allow an older installation to remain on a deferred kernel.
only_deferred() {
    local line k found
    while IFS= read -r line; do
        [[ $line =~ :[[:space:]]*installed ]] || continue
        found=0
        for k in "$@"; do
            if [[ $line == *", $k,"* ]]; then found=1; break; fi
        done
        ((found)) || return 1
    done
}

# A loaded congestion-control module can be pinned by listeners. Keep it
# running while DKMS stages the replacement for the next normal reboot.
stage_upgrade() {
    local k status old
    local -a targets=() deferred=()
    for k in "${other_kernels[@]}"; do
        if ! verify_kernel "$k" && ! prepare_kernel "$k"; then
            headers "$k" && die "Cannot prepare compiler for $k. No switch requested."
            echo "WARNING: Skipping non-running kernel $k without matching headers. Install its headers and rerun before booting it." >&2
            deferred+=("$k")
            continue
        fi
        targets+=("$k")
    done
    # main has already required exact headers and a compiler for this kernel.
    targets+=("$kernel")
    for k in "${targets[@]}"; do
        verify_kernel "$k" && continue
        dkms build -m andybbr -v "$version" -k "$k" ||
            die "Build failed for $k. Keep running the previous version."
    done
    # Replace the current boot kernel last. Do not unload in-use sockets.
    for k in "${targets[@]}"; do
        install_kernel "$k" || die "Cannot verify $k. Check DKMS and rerun the installer before rebooting."
    done
    for k in "${targets[@]}"; do
        [[ $(modinfo -k "$k" -F version "$module") == "$version" ]] ||
            die "Module missing for $k. Repair before rebooting."
    done
    for old in "${retire[@]}"; do
        status=$(LC_ALL=C dkms status -m andybbr -v "$old")
        if grep -Eq ':[[:space:]]*installed' <<<"$status"; then
            only_deferred "${deferred[@]}" <<<"$status" ||
                die "A kernel still uses $old on disk. Inspect dkms status before rebooting."
            touch "$state/retained-$old"
            echo "WARNING: Keeping AndyBBR $old on the skipped kernel(s). Recheck DKMS before booting another kernel." >&2
            continue
        fi
        dkms remove "andybbr/$old" --all
        rm -f "$state/retained-$old"
    done
    for k in "${targets[@]}"; do
        verify_kernel "$k" || die "Verification failed for $k after cleanup. Do not reboot."
    done
    if [[ ! -d /sys/module/$module ]]; then
        modprobe "$module" || die "Cannot load $module."
    fi
    if [[ $(cat /sys/module/$module/version) == "$version" ]]; then
        echo "AndyBBR $version loaded. Saved settings preserved."
        return
    fi
    echo "AndyBBR $version staged. Current module and saved settings preserved."
    echo "To finish, boot a verified kernel (e.g. $kernel), then check /sys/module/tcp_andybbr/version and the TCP default."
}

older_managed() {
    [[ $1 =~ ^(0|[1-9][0-9]{0,5})[.](0|[1-9][0-9]{0,5})[.](0|[1-9][0-9]{0,5})$ ]] || return 1
    local a b c x y z
    IFS=. read -r a b c <<<"$1"
    IFS=. read -r x y z <<<"$version"
    (( (a > 1 || (a == 1 && b >= 3)) &&
       (a < x || (a == x && (b < y || (b == y && c < z)))) ))
}

main() {
    local previous ref="" local_dir="" mode=global skip=0 check=0 running=0 upgrade=0 f v k
    local -a files=(Makefile dkms.conf build.sh tcp_andybbr.c)
    while (($#)); do
        case "$1" in
            --ref) ref=${2:?expected Git commit}; shift ;;
            --upgrade) upgrade=1 ;;
            --check) check=1 ;;
            --running-only) running=1 ;;
            --no-deps) skip=1 ;;
            --module-only) mode=module ;;
            --remove) mode=remove ;;
            --help|-h) echo 'sudo bash install.sh [--check] [--running-only] [--no-deps] [--ref FULL_COMMIT] [--module-only | --upgrade | --remove]'; return ;;
            *) die "Unknown argument $1" ;;
        esac
        shift
    done
    [[ $(uname -s) == Linux ]] || die 'Linux required.'
    if (( ! running )); then discover_kernels; fi
    if ((check)); then
        echo "Package manager: $manager. Running kernel: $kernel."
        common_deps
        check_kernel "$kernel"
        for k in "${other_kernels[@]}"; do check_kernel "$k"; done
        return 0
    fi
    [[ $EUID == 0 ]] || die 'Run as root.'
    umask 022
    if has flock; then
        exec 8>/run/andybbr-install.lock
        flock -n 8 || die 'Another installation is in progress.'
    fi
    local loaded="" old saved
    local -a retire=()
    if [[ -d /sys/module/$module ]]; then loaded=$(cat "/sys/module/$module/version"); fi
    if [[ $mode == remove ]]; then
        for v in /var/lib/dkms/andybbr/[0-9]*; do
            [[ -d $v && ${v##*/} != "$version" ]] || continue
            old=${v##*/}
            older_managed "$old" && [[ -f $state/retained-$old ]] ||
                die 'Use the matching installer to remove this version.'
            retire+=("$old")
        done
        remove_module
        return
    fi
    if [[ -f $state/mode ]]; then
        saved=$(cat "$state/mode")
        [[ $saved == global || $saved == module ]] || die 'Invalid saved mode.'
        [[ $mode != module || $saved == module ]] || die 'Cannot change mode during upgrade.'
        mode=$saved
        for v in /var/lib/dkms/andybbr/[0-9]*; do
            [[ -d $v && ${v##*/} != "$version" ]] || continue
            old=${v##*/}
            older_managed "$old" || die "Unsupported or newer DKMS version: $old."
            retire+=("$old")
            upgrade=1
        done
        if [[ -n $loaded && $loaded != "$version" ]]; then
            older_managed "$loaded" || die "Refusing downgrade from $loaded."
            upgrade=1
        fi
        if ((upgrade && running)); then die 'Upgrade requires all installed kernels.'; fi
    elif ((upgrade)) || [[ -n $loaded && $loaded != "$version" ]]; then
        die 'Unmanaged installation. Check the original installer and routes first.'
    fi
    supported "$kernel" || die "Unsupported kernel $kernel"
    [[ -d /lib/modules/$kernel ]] || die 'Run on the host with a matching modules directory.'
    if [[ -f $state/mode ]]; then
        [[ $(cat "$state/mode") == "$mode" ]] || die 'Use --remove before changing installation mode.'
        if [[ $mode == global ]]; then
            [[ -s $state/previous ]] || die "Missing original setting in $state."
        fi
    elif [[ $mode == global ]]; then
        [[ $(default_cc) != andybbr ]] || die 'Restore your original default first.'
    fi
    check_config "$mode"
    tmp=$(mktemp -d)
    trap cleanup EXIT
    trap 'exit 1' HUP INT TERM
    if [[ -n $ref ]]; then
        [[ $ref =~ ^[0-9a-f]{40}$ ]] || die 'Use a full Git commit.'
        common_deps
        local_dir="$tmp"
        for f in "${files[@]}"; do
            curl -q --proto '=https' -fsSL --retry 2 "https://raw.githubusercontent.com/iCyrene093/AndyBBR/$ref/$f" -o "$tmp/$f"
        done
    else
        [[ -n ${BASH_SOURCE[0]:-} ]] || die 'Piped installs require --ref FULL_COMMIT.'
        local_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
    fi
    for f in "${files[@]}"; do [[ -s $local_dir/$f ]] || die "Missing $f"; done
    grep -Fqx "PACKAGE_VERSION=\"$version\"" "$local_dir/dkms.conf" || die 'Source version mismatch.'
    if [[ -z $ref ]]; then common_deps; fi
    prepare_kernel "$kernel" || die "Cannot prepare running kernel $kernel. Check enabled repositories and kernel headers."
    if (( ! upgrade )); then recover_failed_130; fi
    for v in /var/lib/dkms/andybbr/[0-9]*; do
        if ((upgrade)) && older_managed "${v##*/}"; then continue; fi
        [[ ! -d $v || ${v##*/} == "$version" ]] || die 'Remove the previous DKMS version first.'
    done
    if [[ -e $source_dir ]]; then
        for f in "${files[@]}"; do cmp -s "$local_dir/$f" "$source_dir/$f" || die "Conflicting source in $source_dir"; done
    else
        install -d -m 755 "$source_dir"
        for f in "${files[@]}"; do install -m 644 "$local_dir/$f" "$source_dir/$f"; done
    fi
    if [[ ! -d /var/lib/dkms/andybbr/$version ]]; then dkms add -m andybbr -v "$version"; fi
    if ((upgrade)); then stage_upgrade; return; fi
    if [[ $loaded == "$version" && -f $state/mode && -f $loadfile &&
          ($mode == module || -f $state/active) ]]; then
        stage_upgrade
        return
    fi
    install_kernel "$kernel" || die "Build or module verification failed for $kernel."
    for k in "${other_kernels[@]}"; do
        if ! prepare_kernel "$k" || ! install_kernel "$k"; then
            echo "WARNING: AndyBBR unverified on $k. Fix headers and DKMS before booting it." >&2
        fi
    done
    modprobe "$module" || die 'Module load failed. Check kernel log, version and Secure Boot signing policy.'
    [[ $(cat /sys/module/$module/version) == "$version" ]] || die 'Unexpected module version.'
    grep -qw andybbr /proc/sys/net/ipv4/tcp_available_congestion_control || die 'Algorithm not registered.'
    install -d -m 700 "$state"
    if [[ $mode == global && ! -f $state/previous ]]; then
        previous=$(default_cc)
        [[ $previous =~ ^[a-zA-Z0-9_.+-]{1,15}$ && $previous != andybbr ]] || die "Invalid original algorithm."
        printf '%s\n' "$previous" >"$state/previous"
    fi
    printf '%s\n' "$mode" >"$state/mode"
    put_file "$loadfile"
    if [[ $mode == global ]]; then activate; else echo "Module only. TCP default unchanged."; fi
    echo "AndyBBR $version installed on $kernel."
}
main "$@"
