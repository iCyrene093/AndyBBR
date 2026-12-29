#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
version=1.3.0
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
    local mode routes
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
    if [[ -d /var/lib/dkms/andybbr/$version ]]; then dkms remove "andybbr/$version" --all; fi
    rm -f "$state/mode" "$state/previous"
    rmdir "$state" 2>/dev/null || :
    echo "Uninstalled. Retained $source_dir and build dependencies."
}

main() {
    local previous ref="" local_dir="" mode=global skip=0 f v
    local -a files=(Makefile dkms.conf build.sh tcp_andybbr.c)
    while (($#)); do
        case "$1" in
            --ref) ref=${2:?expected Git commit}; shift ;;
            --no-deps) skip=1 ;;
            --module-only) mode=module ;;
            --remove) mode=remove ;;
            --help|-h) echo 'sudo bash install.sh [--no-deps] [--ref FULL_COMMIT] [--module-only | --remove]'; return ;;
            *) die "Unknown argument $1" ;;
        esac
        shift
    done
    [[ $EUID == 0 ]] || die 'Run as root.'
    [[ $(uname -s) == Linux ]] || die 'Linux required.'
    umask 022
    if has flock; then
        exec 8>/run/andybbr-install.lock
        flock -n 8 || die 'Another installation is in progress.'
    fi
    if [[ -d /sys/module/$module && $(cat "/sys/module/$module/version") != "$version" ]]; then
        die 'A different AndyBBR is loaded. Remove it first.'
    fi
    if [[ $mode == remove ]]; then remove_module; return; fi
    [[ $kernel =~ ^(5\.([4-9]|1[0-9])|6\.[0-9]+|7\.[0-9]+)[.~-] ]] || die "Unsupported kernel $kernel"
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
    if ! ready && ((skip == 0)); then deps; fi
    ready || die "Install DKMS, kmod, make, a compiler and matching headers for $kernel."
    for v in /var/lib/dkms/andybbr/[0-9]*; do
        [[ ! -d $v || ${v##*/} == "$version" ]] || die 'Remove the previous DKMS version first.'
    done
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
