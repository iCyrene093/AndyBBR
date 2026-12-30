# 安装与维护

[返回首页](../README.md) · [测试记录](../tests/README.md)

## 源码安装与检查

使用 [首页的一键命令](../README.md#一键安装与升级) 即可安装或升级。如需传入参数，在 Linux 发送端使用下列命令下载并检查源码。

```bash
git clone https://github.com/iCyrene093/AndyBBR.git
cd AndyBBR
sha256sum -c SHA256SUMS
bash install.sh --check
```

检查通过后用 `sudo bash install.sh` 安装。只希望加载模块时，首次安装运行 `sudo bash install.sh --module-only`，后续升级保留这种模式。切换模式前先卸载。

需要 sh、mktemp、sha256sum、awk、可用的 CA 证书、curl 或 wget，非 root 用户需 sudo。首次下载的[引导脚本](https://github.com/iCyrene093/AndyBBR/blob/397ac71fab48c27aa33cc8a5a489d210ce7b842e/bootstrap.sh)固定到提交并核对 SHA-256。它可补装 Bash 和 curl，再按 main 的 SHA256SUMS 校验安装器及四个构建文件，全部通过后才运行。校验能发现损坏或发布期间的混版，仍需信任仓库及 HTTPS。若刚发布出现校验错误，请等待缓存同步后重试，不要跳过校验。

### 自动检查依赖和多内核构建

1. 默认检查运行内核和 `/lib/modules` 中可识别、在支持范围内的已安装内核。先准备运行内核，缺失的开发包优先从本机缓存和已配置的软件源获取。检查 DKMS、make、kmod、iproute2、编译工具以及适用的守护管理工具。
2. 用开发包生成的 `UTS_RELEASE` 检查版本，构建后再用 `modinfo` 核对模块版本和 `vermagic`。运行内核验证失败会中止，首次安装时备用内核失败会逐项告警。请在切换到该内核前修复。不会强行安装不同版本的头文件来通过检查。
3. Debian/Ubuntu 使用 `linux-headers-<内核版本>`，DNF/YUM 使用 `kernel-devel-<内核版本>`。其他包管理器按内核变体或系列寻找候选开发包。旧版本已下架、定制内核无包、仓库未提供 DKMS、签名或编译器不兼容时仍可能失败。安装器不会启用第三方软件源。构建环境可参考 [Linux 外部模块文档](https://docs.kernel.org/kbuild/modules.html) 和 [RHEL 内核模块构建说明](https://docs.redhat.com/en/documentation/red_hat_enterprise_linux/8/epub/managing_monitoring_and_updating_the_kernel/installing-the-kernel_assembly_the-linux-kernel)。

**APT 找不到旧内核头文件时**，安装器按以下顺序处理。

- 优先复用本机已验证的构建目录。APT 缓存中的包须能与软件包索引的 SHA-256 对应。缺包时刷新索引并按完整内核名查找，包括已配置的 XanMod、Liquorix、Proxmox 软件源。PVE 同时识别 `proxmox-headers-` 和 `pve-headers-` 两种命名。不会自动导入厂商密钥或添加第三方仓库。
- Debian 官方内核会根据本机已安装的镜像包版本、架构和发行版代号查询 [Debian Snapshot](https://snapshot.debian.org/)。仅此步骤需要 Python 3，缺失时尝试补装。查询会向 Debian 发送头文件包名和版本号。Ubuntu 和厂商内核不套用 Debian 快照。
- 快照仅用于取回同版本的头文件、公共头文件和所需的 Kbuild 工具。临时 APT 索引只对目标历史快照放宽有效期检查，仍验证 Debian 签名和 SHA-256。其他依赖由系统现有软件源解析。安装前先模拟，若计划删除包或安装内核镜像则停止补装。不会持久修改 APT 源。
- 快照不保证覆盖全部旧版本。若仍无法匹配，当前运行内核停止安装，缺头文件的备用内核会告警并保留已有模块。补齐后再次使用同一条命令。不要将其他版本的头文件链接到目标内核。

源码目录下可运行 `bash install.sh --check` 只读检查依赖。`--running-only` 仅处理正在运行的内核，`--no-deps` 跳过安装依赖，`--module-only` 保留现有 TCP 默认值。带参数运行时请使用源码方式。只读检查不会验证远端软件源是否仍供应目标软件包。

### 全局默认与原有优化

- 首次全局安装把原算法名保存在 `/var/lib/andybbr/previous`。重复安装保留第一次的值。唯一主动写入的运行时网络参数为 `net.ipv4.tcp_congestion_control`。内核会相应更新可用、允许使用的算法列表。
- 缓冲区、窗口缩放、ECN、快速打开、队列、MTU 等继续使用系统现值，之后的常规调优也照常生效。AndyBBR 自己计算拥塞窗口和发送节奏，无法继承其他拥塞算法的内部状态。安装器不会批量执行 `sysctl --system`。
- 全局指当前网络命名空间中使用系统默认值的新 TCP 连接。已建立连接、单独的网络命名空间、路由 `congctl`、应用显式选择算法及部分已有监听套接字可能继续使用别的算法。UDP 和 QUIC 不受影响。
- systemd 主机通过 `andybbr.service` 在启动加载模块和应用系统 sysctl 后选择算法。可执行 `systemctl is-enabled andybbr.service` 和 `systemctl status andybbr.service` 核对。非 systemd 系统写入 `/etc/sysctl.d/99-zz-andybbr.conf`，启动时需支持 modules-load.d 和 sysctl.d 并按顺序加载，未实机验证。

### 自动检查 BBR 回切规则

默认模式在安装时检查以下常见来源。只暂停能够明确识别的回切行为，卸载时恢复。`--module-only` 跳过这些操作，也不会创建 `previous` 文件。

| 来源 | 自动处理范围 |
|---|---|
| tcp-edge sysctl guard | 在守护锁内备份并注释 `desired.conf` 与对应托管 sysctl 文件中唯一的 `net.ipv4.tcp_congestion_control = bbr`。临时解除并恢复这两个文件原有的不可修改属性，保留其他参数、定时器和路径监听。需要 flock、lsattr、chattr 和修改文件属性的权限。 |
| systemd | 检查 `/etc/systemd/system` 和 `/usr/lib/systemd/system` 顶层的服务文件。对仅执行单条直接 `sysctl … tcp_congestion_control=bbr` 命令的独立 oneshot 服务添加可撤销的启动条件，保留原服务和定时器。 |
| 系统 cron | 在 `/etc/crontab` 和 `/etc/cron.d` 的常规 root 配置中，只注释能匹配的独立定时命令，例如 `*/5 * * * * root /sbin/sysctl -w net.ipv4.tcp_congestion_control=bbr`。 |

检测基于配置文件。复杂脚本、用户 crontab、动态生成的命令、第三方常驻进程和安装后新增的任务可能仅提示或无法识别。安装后建议跨过一次原定时周期再检查。发现冲突时先确认来源，避免同时让多个管理器设定默认算法。

备份放在 `/var/lib/andybbr/`，卸载完成前请保留。若相关文件在安装后又被改写，安装器会对不匹配的内容停止恢复并提示核对，防止覆盖新的配置。遇到这种情况请先备份现状，核对差异后再执行卸载。

### 可选的单条 IPv4 路由试用

使用 `sudo bash install.sh --module-only` 安装后可按下面的步骤选择单个目标。切换安装模式前先卸载当前模式。

适用于单网关、普通主路由表。将下面的文档示例地址和网卡替换为实际值。目标地址是发送端看到的客户端公网 IP。若客户端使用 NAT，同一出口下的其他用户也可能受到影响。

```bash
peer=198.51.100.23
gateway=192.0.2.1
dev=eth0
ip -4 route get "$peer"
ip -4 route show exact "$peer/32"
```

确认出口与原路径一致，且没有已有的目标主机路由，再执行以下命令。已有专用路由、隧道或策略路由时，请在原有网络配置中单独处理。

```bash
ip -4 route add "$peer/32" via "$gateway" dev "$dev" metric 43154 congctl andybbr
ip -4 route get "$peer"
ss -tin dst "$peer"
```

重新建立连接，检查 `ss` 是否显示 `andybbr`。应用显式指定算法时可能覆盖路由选择。删除刚才的测试路由即可恢复原路径。

```bash
ip -4 route del "$peer/32" via "$gateway" dev "$dev" metric 43154
```

手动路由重启后会消失。确认效果后，在系统实际使用的网络管理器中持久化同一条路由，并确保先加载模块。动态公网 IP 变更时请重新核对。DKMS 负责编译，不负责跟踪出口 IP。

### 如何对照测速

服务端运行 `iperf3 -s -1`，客户端运行 `iperf3 -c SERVER_IP -R -P 1 -t 12 -i 1`。每轮重新启动一次单次服务端。使用同一时段、方向、端口和线程数，分别测试 BBR、CUBIC 和 AndyBBR。只在发送端切换算法，客户端无需安装 AndyBBR。建议交替重复至少三轮，比较逐秒吞吐量、重传及空闲和满载 RTT。避免只看峰值。

## 支持范围

1.5.0 在下列 Debian x86_64 内核上完成验证。公网测试使用同源、独立命名的计数版模块。正式源码移除了实验计数器。

| 内核 | 本次验证 |
|---|---|
| `6.1.0-59-cloud-amd64` | 加载测速，隔离环境 DKMS 升级及重复安装 |
| `6.1.0-47-cloud-amd64`、`6.1.0-49-cloud-amd64` | 隔离环境 DKMS 升级及重复安装 |
| `6.1.0-44-amd64`、`6.12.12+bpo-amd64` | 编译、vermagic 核对及加载测速 |

另在 Debian 12 上隔离下载并解包了 `6.1.0-44-amd64` 与 Debian 13 的 `6.12.121+deb13-amd64` 对应的快照包，核对了内核版本和符号表。前者使用快照头文件编译出 1.5.0 并核验 vermagic，后者未在 Debian 13 实机安装。以下旧版本记录用于说明接口适配历史，不能视作 1.5.0 的验证结果。

### 历史编译与运行记录

| 验证级别 | 架构 | 版本 |
|---|---|---|
| Debian 12 实机完成 1.3.0 → 1.4.0 升级、重启和 iperf3 验证 | x86_64 | 6.1.0-59-cloud-amd64 |
| Debian 12 完成 1.4.0 的 DKMS 构建与安装，先前版本已在该内核运行 | x86_64 | 6.1.0-49-cloud-amd64 |
| Debian 12，1.4.0 DKMS 构建并通过 vermagic 验证，未启动该内核 | x86_64 | 6.1.0-47-cloud-amd64 |
| 上游发布版内核源码，完成目标文件编译 | x86_64 | 5.4、5.10、5.15、6.6、6.8、6.9、6.10、6.12、6.14、6.16、6.18、7.0、7.2、7.3 |
| 上游发布版内核源码，完成目标文件交叉编译 | ARM64 | 5.15、6.12、6.18 |

上游编译结果来自 1.2.0。1.5.0 尚未逐一复测这些上游版本。源码编译检查使用 GCC 12、准备好的内核构建树和 `make -C "$tree" M="$PWD" tcp_andybbr.o`。这一步检查 C 接口和结构体大小，未验证对应内核的符号导出、模块签名、加载或网络性能。构建脚本允许尝试 Linux 5.4–5.19、6.x 和 7.x。未列出的版本、其他架构和厂商修改内核仍需自行验证。

### 定制内核与失败重试

安装器根据目标内核头文件检测 TCP 接口。传统 `min_tso_segs` 回调提供分段下限，部分定制内核使用 `tso_segs(sk, mss_now)`，要求根据当前 MSS、发送节奏和设备限制计算目标分段数。两个回调分别实现。LLVM 内核优先选用对应主版本的工具，支持 [Kbuild 的 LLVM 版本后缀](https://docs.kernel.org/kbuild/llvm.html)。APT 会尝试获取匹配版本的 Clang、LLVM 和 LLD。PVE 按仓库选择 proxmox-headers 或旧版 pve-headers 包。

| 发行内核 | 实际使用的开发包版本 | 验证范围 |
|---|---|---|
| [XanMod](https://xanmod.org/) LTS | `6.18.69-x64v3-xanmod2` | Clang 19.1.7，在隔离 DKMS 目录重现 1.3.0 失败，1.4.0 生成模块并核验 vermagic |
| XanMod LTS | `6.18.69-x64v2-xanmod2`、`6.18.71-x64v1-xanmod1` | 完整模块编译、vermagic |
| XanMod RT / 主线 | `6.18.69-rt-x64v3-xanmod2`、`7.3.11-x64v3-xanmod1` | 使用 Debian 13 的头文件和隔离的 glibc 2.41 运行构建辅助程序，以 Clang 19 编译和核验 vermagic，未验证原厂 Clang 21 环境 |
| [Liquorix](https://liquorix.net/) | `7.3.11-1-liquorix-amd64` | 完整模块编译、vermagic |
| [Proxmox VE](https://pve.proxmox.com/wiki/Package_Repositories) | `6.8.12-43-pve` | 完整模块编译、vermagic |

以上定制内核均未启动或加载模块。请使用与发行版和内核一致的开发包。若 objtool 或 modpost 报 glibc 版本不匹配，请检查软件源对应的发行版，不要直接替换系统 libc。兼容接口检测不能保证所有厂商分支均能使用。

**1.3.0 编译失败后如何重试**　直接运行首页的一键安装命令。安装器仅在旧版未加载、没有托管配置、DKMS 只有 `added` 记录、官方源码校验一致且有 `build/make.log` 时自动恢复。先将日志和源码备份到 `/var/lib/andybbr-failed-1.3.0-随机后缀/`，再通过 DKMS 移除这条失败记录。无需手动删除目录。

若仍提示版本冲突，用 `dkms status -m andybbr` 确认各内核状态。已运行 1.3.0 的主机使用下方原地升级。只有旧版未被任何内核使用且确定要丢弃其注册记录时，才可在保留日志后执行 `sudo dkms remove andybbr/1.3.0 --all`。自定义源码、其他状态和曾安装于部分内核的记录均不会按上述失败逻辑自动清除。

### 发行版和依赖

| 系统 | 安装适配 | 验证情况 |
|---|---|---|
| Debian 12 | APT、DKMS、linux-headers | 云内核实机验证 |
| 其他 Debian、Ubuntu、Linux Mint、Pop!_OS、Kali | APT | 依赖安装逻辑已提供 |
| Fedora、RHEL、Rocky Linux、AlmaLinux、CentOS Stream 等 | DNF / YUM、kernel-devel | 依赖安装逻辑已提供，部分系统需自行配置包含 DKMS 的仓库 |
| Arch Linux、EndeavourOS、Manjaro | pacman、内核 pkgbase 对应的 headers | 依赖安装逻辑已提供 |
| openSUSE Leap / Tumbleweed | Zypper、kernel-devel 和内核变体开发包 | 依赖安装逻辑已提供 |
| Alpine、Void Linux | apk / XBPS | 实验性，需 Bash、DKMS 和对应内核开发包 |
| 其他 Linux | 预装匹配头文件、编译器、make、kmod、DKMS 后使用 `--no-deps` | 未实机验证 |

使用宿主机内核的普通 Docker、LXC、OpenVZ 容器通常无法自行安装内核模块。云服务商定制内核可能缺少开发包。启用了 Secure Boot 或强制签名时，须按发行版要求使内核信任 DKMS 签名密钥。安装器不会关闭签名验证。外部模块可能使内核标记为 tainted。

## 升级与卸载

### 原地升级

再次执行[一键安装](../README.md#一键安装与升级)。安装器读取保存的模式、内存模块和 DKMS 注册版本，拒绝降级。先准备各内核并编译，再逐个安装，当前内核排在最后。核对磁盘版本与 vermagic 后清理不再被任何内核使用的旧 DKMS 注册。保留首次安装前的 TCP 默认值、系统参数和回切规则备份。已安装版本相同且配置完整时复核各内核，不重复切换。

**备用内核缺少匹配头文件时**，安装器会尝试从已配置的软件源获取。若仍然缺失，升级和重复安装会显示 `Skipping non-running kernel`，保留该内核上已安装的旧模块，继续处理其他内核。运行内核仍须通过头文件、编译器和模块检查。升级中的编译或校验失败仍会中止。

若上次停在 `Cannot prepare … No switch requested`，直接重跑首页命令即可复用同版源码和 DKMS 注册，无需手动清目录。请勿启动被跳过的内核。补齐对应头文件后重新执行同一命令，确认该内核的模块版本和 vermagic。显式卸载也会清理由本安装器标记保留的旧版注册。

**旧模块在内存中时，需要择机重启完成切换。** 安装器不会强制卸载或断开连接。先检查 `dkms status -m andybbr` 和 `modinfo -F version tcp_andybbr`，重启后检查 `cat /sys/module/tcp_andybbr/version`。中断可能造成各内核版本不一致，修复后再次执行同一命令，报错期间不要重启。升级不接受 `--running-only`。

### 从 1.2.0 升级

先撤销自己添加的 `congctl andybbr` 路由、启动钩子或手动全局选择，等待占用旧模块的连接结束。用 1.2.0 对应的脚本卸载，再执行首页的一键安装命令。安装器不会自动删除用户路由。

```bash
ref=927fae94d75657d5d68e5775911b7cab2f4d4ccd; (set -o pipefail; curl -qfsSL --proto '=https' "https://raw.githubusercontent.com/iCyrene093/AndyBBR/$ref/install.sh" | sudo bash -s -- --remove)
```

### 更新 Linux 内核

`AUTOINSTALL=yes` 允许 DKMS 随内核更新重建模块。要让它工作，内核镜像和匹配的头文件必须同步安装，发行版也需要运行 DKMS 更新钩子。Debian 云内核建议同时跟踪 `linux-image-cloud-amd64` 和 `linux-headers-cloud-amd64`。Ubuntu 请按 generic、HWE 或云内核变体选择匹配的元包。

重启前先检查目标内核。请把示例版本换成实际新版本。

```bash
new_kernel=6.1.0-59-cloud-amd64
dkms autoinstall -k "$new_kernel"
dkms status -m andybbr -k "$new_kernel"
modinfo -k "$new_kernel" -F vermagic tcp_andybbr
```

如果编译失败，保留可启动的旧内核并检查 `/var/lib/dkms/andybbr/` 内的 `make.log`。更新后检查 `uname -r`、`modprobe tcp_andybbr`、路由和新连接。DKMS 无法保证未来内核接口、第三方补丁或安全启动策略始终兼容。

## 卸载与恢复

先移除自行设置的 AndyBBR 路由，在与磁盘上 DKMS 版本匹配的源码目录运行 `sudo bash install.sh --remove`。若一键安装后没有保留仓库，可从[提交历史](https://github.com/iCyrene093/AndyBBR/commits/main/)下载对应版本。

全局模式自动撤销启动配置和暂停规则。若当前默认仍是 `andybbr`，恢复到首次安装前的算法。若已手动切换其他算法，则保留当前选择，原有守护规则恢复后仍可能再次应用其策略。原算法在当前内核不可用时，请先恢复其模块再重试。

有自定义 AndyBBR 路由时需自行清理并重试卸载。若旧连接仍占用模块，不强制断开，待空闲后可运行 `modprobe -r tcp_andybbr` 或随下次重启释放。卸载保留 `/usr/src/andybbr-1.5.0` 和构建依赖。执行 `sysctl net.ipv4.tcp_congestion_control`、`dkms status -m andybbr` 检查结果。
