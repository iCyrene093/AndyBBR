"""Offline tests of APT routing, signed snapshot selection and file verification."""
import hashlib
import io
import json
import os
from pathlib import Path
import subprocess
import tempfile
from unittest.mock import patch

src = (Path(__file__).resolve().parents[1] / "install.sh").read_text()
header = "linux-headers-6.12.121+deb13-amd64"
version = "6.12.121-1"
stamp = "20261207T121001Z"
common = "linux-headers-6.12.121+deb13-common"
kbuild = "linux-kbuild-6.12.121+deb13"
parts = (header, common, kbuild)
block = src.split("<<'PY_SNAPSHOT'\n", 1)[1].split("\nPY_SNAPSHOT", 1)[0]
api = {"result": [{"architecture": "amd64", "hash": "file"}],
       "fileinfo": {"file": [{"archive_name": "debian-security", "first_seen": stamp}]}}


def run_snapshot(case):
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        cache = root / "cache"
        dest = root / "files"
        dest.mkdir()
        cache.mkdir()
        (cache / (common + "_test.deb")).write_text(common)
        (cache / (header + "_test.deb")).write_text("corrupt")
        downloads = []

        def fake_apt(args, cwd, env, **kwargs):
            assert cwd.parent.parent == root and env["APT_CONFIG"].startswith(tmp)
            sources = (cwd.parent / "snapshot.list").read_text()
            assert "signed-by=/usr/share/keyrings/debian-archive-keyring.gpg" in sources
            assert f"debian-security/{stamp}/ trixie-security main" in sources
            assert "trusted=yes" not in sources and "check-valid-until=no" in sources
            assert "Dir::State::status=/dev/null" in args and "Dir::Etc::sourceparts=-" in args
            if args[-1] == "update":
                if case == "signature":
                    raise subprocess.CalledProcessError(100, "update")
                return ""
            pkg, ver = args[-1].split("=")
            assert pkg in parts and ver == version
            if args[-2] == "download":
                downloads.append(pkg)
                (cwd / (pkg + "_test.deb")).write_text("bad" if case == "tamper" else pkg)
                return ""
            assert args[-2] == "show"
            arch = "all" if pkg == common else "amd64"
            if case == "wrong-arch":
                arch = "arm64"
            if case == "wrong-version":
                ver = "6.12.122-1"
            deps = f"{common} (= {ver}), {kbuild}, gcc-14, linux-image-foo" if pkg == header else ""
            return (f"Package: {pkg}\nVersion: {ver}\nArchitecture: {arch}\nDepends: {deps}\n"
                    f"SHA256: {hashlib.sha256(pkg.encode()).hexdigest()}\n")

        argv = ["-", header[14:], version, "amd64", "trixie", str(dest)]
        code = block.replace('"/var/tmp"', repr(tmp)).replace('"/var/cache/apt/archives"', repr(str(cache)))
        body = json.dumps(api).replace(stamp, "../invalid" if case == "date" else stamp)
        with patch("sys.argv", argv), patch("urllib.request.urlopen", return_value=io.BytesIO(body.encode())), \
                patch("subprocess.check_output", side_effect=fake_apt), patch("shutil.chown"), \
                patch("subprocess.run", return_value=subprocess.CompletedProcess([], 1, stdout="")):
            try:
                exec(code, {})
            except SystemExit as e:
                assert e.code == (0 if case == "ok" else 1)
            else:
                raise AssertionError("missing exit status")
        if case == "ok":
            assert set(downloads) == {header, kbuild}
            assert {f.read_text() for f in dest.iterdir()} == set(parts)
        else:
            assert not list(dest.iterdir())
        assert not list(root.glob("andy-index.*"))


for case in ("ok", "date", "signature", "wrong-arch", "wrong-version", "tamper"):
    run_snapshot(case)

shell = r"""
manager=apt-get
kernel=6.12.121+deb13-amd64
skip=0
tmp=$sandbox
headers() { [[ -e "$tmp/ok-$1" ]]; }
compiler_ok() { return 0; }
toolchain() { echo gcc; }
debian_image() { [[ $1 == "$kernel" ]] && echo '6.12.121-1 amd64 trixie'; }
apt-cache() {
    [[ $2 == "$available" ]] || return 1
    echo "Package: ${2%%=*}"
    echo "SHA256: $hash"
}
apt-get() {
    echo "$*" >>"$tmp/log"
    case $1 in
        update) return 0 ;;
        -s) echo "$simulated_plan"; return 0 ;;
        -y|--no-download|--no-remove) touch "$tmp/ok-$testk" ;;
        *) exit 99 ;;
    esac
}
snapshot_fetch() {
    [[ "$1 $2 $3 $4" == "$kernel 6.12.121-1 amd64 trixie" ]] || exit 90
    echo snapshot >>"$tmp/log"
    touch "$5/mock.deb"
}
testk=$kernel
simulated_plan=''
available=linux-headers-$kernel=6.12.121-1
hash=$(printf abc | sha256sum | cut -d' ' -f1)
printf abc >"$tmp/linux-headers-${kernel}_file.deb"
prepare_kernel "$kernel"
grep -q '^--no-download' "$tmp/log"
! grep -q '^update' "$tmp/log" || exit 91
mv "$tmp/ok-$kernel" "$tmp/used"
printf bad >"$tmp/linux-headers-${kernel}_file.deb"
: >"$tmp/log"
prepare_kernel "$kernel"
grep -q '^update' "$tmp/log"
grep -q '^--no-remove' "$tmp/log"
mv "$tmp/ok-$kernel" "$tmp/used"
available=''
: >"$tmp/log"
skip=1
if prepare_kernel "$kernel"; then exit 92; fi
test ! -s "$tmp/log"
skip=0
simulated_plan='Inst linux-image-another'
if prepare_kernel "$kernel"; then exit 93; fi
grep -q '^snapshot' "$tmp/log"
test ! -e "$tmp/ok-$kernel"
simulated_plan=''
prepare_kernel "$kernel"
grep -q '^-y .*mock.deb' "$tmp/log"
: >"$tmp/log"
for testk in 6.18.69-x64v3-xanmod2 7.3.11-1-liquorix-amd64 6.8.12-43-pve 6.2.16-1-pve; do
    case $testk in
        6.8*) available=proxmox-headers-$testk ;;
        6.2*) available=pve-headers-$testk ;;
        *) available=linux-headers-$testk ;;
    esac
    prepare_kernel "$testk"
    grep -Fq "$available" "$tmp/log"
done
"""
with tempfile.TemporaryDirectory() as tmp:
    functions = src.split("other_kernels=()")[0]
    functions = functions.replace("/var/cache/apt/archives/", "$sandbox/")
    functions = functions.replace("/lib/modules/$k/build/Module.symvers", "$sandbox/mock-symbols")
    (Path(tmp) / "mock-symbols").write_text("symbols")
    subprocess.run(["bash", "-s"], input=functions + shell, universal_newlines=True, check=True, env=dict(os.environ, sandbox=tmp))
print("Header recovery tests passed")
