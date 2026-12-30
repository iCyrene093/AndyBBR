"""Run install.sh against temporary kernel trees and simulated DKMS/apt state."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

repo = Path(__file__).resolve().parents[1]
current = "6.18.69-x64v3-xanmod2"
backup = "6.12.121+deb13-amd64"
ready = "6.12.125+deb13-amd64"

# Never invoke the host's package manager, module tools, services or TCP controls.
stubs = r"""
uname() { if [[ $1 == -r ]]; then echo "$current"; else echo Linux; fi; }
"""
mocks = r"""
manager=apt-get
debian_image() { return 1; }
common_deps() { :; }
check_config() { :; }
has() { [[ $1 != flock ]]; }
compiler_ok() { [[ $1 != "$badcc" ]]; }
apt-cache() { echo "cache $*" >>"$root/log"; return 1; }
apt-get() { echo "apt $*" >>"$root/log"; [[ $1 == update ]]; }
modprobe() { echo "modprobe $*" >>"$root/log"; }
default_cc() { echo bbr; }
ip() { :; }
modinfo() {
    [[ -f $root/disk/$2 ]] || return 1
    if [[ $4 == version ]]; then cat "$root/disk/$2"; else echo "$2 SMP"; fi
}
dkms() {
    echo "dkms $*" >>"$root/log"
    case $1 in
        status)
            for file in "$root"/disk/*; do
                [[ -f $file ]] || continue
                [[ $# == 5 || $file == "$root/disk/$7" ]] || continue
                [[ $(cat "$file") == "$5" ]] || continue
                echo "andybbr/$5, ${file##*/}, x86_64: installed"
            done ;;
        add) mkdir -p "$root/var/lib/dkms/andybbr/$5" ;;
        build) [[ $7 != "$badbuild" ]] ;;
        install) echo "$5" >"$root/disk/$7" ;;
        remove) rmdir "$root/var/lib/dkms/$2" ;;
        *) exit 91 ;;
    esac
}
main "$@"
"""

def setup(root, old="1.4.0"):
    for rel in ("var/lib/andybbr", "etc/modules-load.d", "disk", "sys/module/tcp_andybbr",
                "var/lib/dkms/andybbr/" + old, "run"):
        (root / rel).mkdir(parents=True)
    for k in (current, ready, backup):
        tree = root / "lib/modules" / k
        tree.mkdir(parents=True)
        (tree / "modules.builtin").touch()
    for k in (current, ready):
        headers(root, k)
    for rel in ("sys/module/tcp_andybbr/version", "disk/" + current):
        (root / rel).write_text(old)
    (root / "var/lib/andybbr/mode").write_text("module")
    (root / "etc/modules-load.d/andybbr.conf").touch()
    for f in ("dkms.conf", "Makefile", "build.sh", "tcp_andybbr.c"):
        shutil.copy(repo / f, root)
    src = (repo / "install.sh").read_text()
    for path in ("/lib/modules/", "/sys/module/", "/var/lib/", "/usr/src/", "/boot/",
                 "/etc/modules-load.d/", "/run/andybbr-install.lock", "/var/cache/apt/archives/"):
        src = src.replace(path, "${root}" + path)
    src = src.replace("$EUID", "0").replace('main "$@"', mocks)
    # Bash before 4.4 treats empty arrays as unbound even after initialization.
    if int(subprocess.check_output(["bash", "-c", 'echo "${BASH_VERSINFO[0]}"'])) < 4:
        src = src.replace("set -euo pipefail", "set -eo pipefail")
    (root / "install.sh").write_text(stubs + src)

def headers(root, k):
    tree = root / "lib/modules" / k / "build"
    inc = tree / "include/generated"
    inc.mkdir(parents=True)
    (tree / "Makefile").touch()
    (inc / "autoconf.h").write_text("#define CONFIG_CC_IS_CLANG 1\n#define CONFIG_CLANG_VERSION 190107\n")
    (inc / "utsrelease.h").write_text(f'#define UTS_RELEASE "{k}"\n')

def run(root, *args, fail=False, badcc="", badbuild=""):
    (root / "log").write_text("")
    result = subprocess.run(["bash", str(root / "install.sh"), *args], cwd=root,
                            env=dict(os.environ, root=str(root), current=current,
                                     badcc=badcc, badbuild=badbuild),
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    assert result.returncode == int(fail), result.stdout
    return result.stdout, (root / "log").read_text()

with tempfile.TemporaryDirectory() as d:
    p = Path(d)
    setup(p)
    for name, value in (("mode", "global"), ("active", ""), ("previous", "bbr")):
        (p / "var/lib/andybbr" / name).write_text(value)
    # A failed prior attempt may have already registered 1.5.0.
    (p / "var/lib/dkms/andybbr/1.5.0").mkdir()
    out, log = run(p)
    assert "Skipping non-running kernel " + backup in out and "1.5.0 staged" in out, out
    assert "cache show linux-headers-" + backup in log and "dkms add" not in log
    assert "apt install" not in log
    assert [s.split()[-1] for s in log.splitlines() if s.startswith("dkms install")] == [ready, current]
    assert "dkms remove andybbr/1.4.0" in log and "modprobe" not in log
    assert (p / "sys/module/tcp_andybbr/version").read_text() == "1.4.0"
    (p / "sys/module/tcp_andybbr/version").write_text("1.5.0")
    out, log = run(p)
    assert (p / "var/lib/andybbr/previous").read_text() == "bbr"
    assert "1.5.0 loaded" in out and "dkms build" not in log and "dkms install" not in log

for action in ("retry", "remove", "unknown"):
    with tempfile.TemporaryDirectory() as d:
        p = Path(d)
        setup(p)
        (p / "disk" / backup).write_text("1.4.0")
        marker = p / "var/lib/andybbr/retained-1.4.0"
        if action == "unknown":
            (p / "disk/unknown").write_text("1.4.0")
            out, log = run(p, fail=True)
            assert "still uses" in out and "dkms remove" not in log and not marker.exists()
            out, log = run(p, "--remove", fail=True)
            assert "matching installer" in out and "dkms remove" not in log
            continue
        out, log = run(p)
        assert marker.exists() and "dkms remove" not in log and "Keeping AndyBBR" in out
        if action == "retry":
            headers(p, backup)
            out, log = run(p)
            assert (p / "disk" / backup).read_text().strip() == "1.5.0"
        else:
            out, log = run(p, "--remove")
            assert "dkms remove andybbr/1.5.0" in log
        assert not marker.exists() and "dkms remove andybbr/1.4.0" in log

for failure, message in (("headers", "Cannot prepare running kernel"),
                         ("compiler", "Cannot prepare compiler"), ("build", "Build failed")):
    with tempfile.TemporaryDirectory() as d:
        p = Path(d)
        setup(p)
        if failure == "headers":
            (p / "lib/modules" / current / "build/include/generated/utsrelease.h").unlink()
        out, log = run(p, fail=True, badcc=ready if failure == "compiler" else "",
                       badbuild=current if failure == "build" else "")
        assert "dkms install" not in log and "dkms remove" not in log and "staged" not in out
        assert message in out, out

print("Multi-kernel upgrade tests passed")
