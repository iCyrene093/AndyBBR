# AndyBBR 1.4.0

**给小包和大包往返延迟明显不同的 TCP 线路做单独调优。** AndyBBR 是基于 Linux BBRv1 的实验性拥塞控制模块，注册为 `andybbr`，与内核自带的 `bbr` 和 `cubic` 共存。**1.4.0 安装后立即将新 TCP 连接的默认算法设为 `andybbr`，卸载时恢复原默认值。** 继续使用系统已有的 TCP 缓冲区、队列、MTU 和网卡参数，不替换内核自带的 `tcp_bbr`。

[一键安装](#一键安装) · [启用与验证](#启用与验证) · [支持范围](#支持范围) · [升级与卸载](#升级与卸载) · [测试记录](#测试记录)

**English** · Experimental Linux TCP sender module for paths where bulk data has a substantially higher RTT than small packets. Installs through DKMS. Version 1.4.0 selects andybbr globally and restores the previous default on uninstall. [English quick start](#english-quick-start).

## 什么时候值得试

- 握手、小包往返约 10–20 ms，持续传输时 TCP RTT 长期达到前者的两倍或更多。
- 原版 BBR 在单流下载的前几秒冲高后持续变慢，约十秒后有时能恢复。对照 CUBIC 的速度相对平稳。
- 能控制 TCP **发送端**。客户端运行 `iperf3 -R` 时，发送端是服务器。代理场景中，应在实际向客户端发送 TCP 数据的节点上测试。

先把应用限速、CPU 饱和、接收窗口不足和持续丢包排除在外。单看 ping 无法确认是否适用。AndyBBR 可能增加重传和排队，尤其在拥塞链路上。[1.4.0 已针对 1.3.0 的多流排队问题增加限制](#隔离测试)。共享线路建议先用 `--module-only` 选一个目标地址做对照。UDP、QUIC 和用户态拥塞控制不受此模块控制。

## 一键安装

> **已安装 1.3.0** 请用[原地升级](#原地升级)命令，重启一次完成切换。
>
> **从 1.2.0 升级**请先按[升级与卸载](#升级与卸载)移除旧版及自行创建的专用路由。全新安装可直接运行下方命令。只想加载模块、保留当前默认算法和守护策略时，在安装命令末尾右括号之前加 `--module-only`。

在**发送端 Linux 宿主机**运行。首个 HTTPS 下载需要可用的 CA 证书、curl 或 wget，以及 sh、mktemp 和管理员权限。安装引导脚本可补装 Bash 和 curl。建议先[审阅固定版本的安装脚本](https://github.com/iCyrene093/AndyBBR/blob/74ce209edf481261156a38bec9238ac1d0a1d419/install.sh)。下方两条命令任选一条。

**已是 root**

```bash
ref=74ce209edf481261156a38bec9238ac1d0a1d419; (set -eu; f=$(mktemp); trap 'rm -f "$f"' EXIT; u="https://raw.githubusercontent.com/iCyrene093/AndyBBR/$ref/bootstrap.sh"; if command -v curl >/dev/null; then curl -qfsSL --proto '=https' "$u" -o "$f"; else wget -qO "$f" "$u"; fi; sh "$f" "$ref")
```

**使用 sudo**

```bash
ref=74ce209edf481261156a38bec9238ac1d0a1d419; (set -eu; f=$(mktemp); trap 'rm -f "$f"' EXIT; u="https://raw.githubusercontent.com/iCyrene093/AndyBBR/$ref/bootstrap.sh"; if command -v curl >/dev/null; then curl -qfsSL --proto '=https' "$u" -o "$f"; else wget -qO "$f" "$u"; fi; sudo sh "$f" "$ref")
```

命令使用固定提交的 [bootstrap.sh](https://github.com/iCyrene093/AndyBBR/blob/74ce209edf481261156a38bec9238ac1d0a1d419/bootstrap.sh) 和安装器，拥塞控制模块为 1.4.0。安装器按需调用系统包管理器安装构建依赖，使用 DKMS 编译并加载 `tcp_andybbr`，写入 `/etc/modules-load.d/andybbr.conf`。安装器不重启系统或业务。已配置开发环境时可在命令末尾的右括号前加 `--no-deps`。不要把第三方镜像返回的未知脚本直接交给 root 执行。

也可以先下载源码检查，再本地安装。

```bash
git clone https://github.com/iCyrene093/AndyBBR.git
cd AndyBBR
git checkout 74ce209edf481261156a38bec9238ac1d0a1d419
sudo bash install.sh
```

### 自动检查依赖和多内核构建

1. 默认检查运行内核和 `/lib/modules` 中可识别、在支持范围内的已安装内核。先准备运行内核，缺失的开发包通过本机已配置的软件源获取。检查 DKMS、make、kmod、iproute2、编译工具以及适用的守护管理工具。
2. 用开发包生成的 `UTS_RELEASE` 检查版本，构建后再用 `modinfo` 核对模块版本和 `vermagic`。运行内核验证失败会中止，备用内核失败会逐项告警。请在切换到该内核前修复。不会强行安装不同版本的头文件来通过检查。
3. Debian/Ubuntu 使用 `linux-headers-<内核版本>`，DNF/YUM 使用 `kernel-devel-<内核版本>`。其他包管理器按内核变体或系列寻找候选开发包。旧版本已下架、定制内核无包、仓库未提供 DKMS、签名或编译器不兼容时仍可能失败。安装器不会启用第三方软件源。构建环境可参考 [Linux 外部模块文档](https://docs.kernel.org/kbuild/modules.html) 和 [RHEL 内核模块构建说明](https://docs.redhat.com/en/documentation/red_hat_enterprise_linux/8/epub/managing_monitoring_and_updating_the_kernel/installing-the-kernel_assembly_the-linux-kernel)。

源码目录下可运行 `bash install.sh --check` 只读检查依赖。`--running-only` 仅处理正在运行的内核，`--no-deps` 跳过安装依赖，`--module-only` 保留现有 TCP 默认值。通过 GitHub 安装时把参数加在命令最后的 `"$ref"` 和 `)` 之间。只读检查不会验证远端软件源是否仍供应目标软件包。

## 启用与验证

以下管理命令以 root 身份执行。默认模式下，`tcp_congestion_control` 应为 `andybbr`。在有流量时用 `ss -tin` 检查发送端的新连接。

```bash
dkms status -m andybbr
modinfo -F version tcp_andybbr
sysctl net.ipv4.tcp_available_congestion_control net.ipv4.tcp_congestion_control
cat /sys/module/tcp_andybbr/version
cat /var/lib/andybbr/previous
ss -tin
```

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

### 内核与架构

| 验证级别 | 架构 | 版本 |
|---|---|---|
| Debian 12 实机完成 1.3.0 → 1.4.0 升级、重启和 iperf3 验证 | x86_64 | 6.1.0-59-cloud-amd64 |
| Debian 12 完成 1.4.0 的 DKMS 构建与安装，先前版本已在该内核运行 | x86_64 | 6.1.0-49-cloud-amd64 |
| Debian 12，1.4.0 DKMS 构建并通过 vermagic 验证，未启动该内核 | x86_64 | 6.1.0-47-cloud-amd64 |
| 上游发布版内核源码，完成目标文件编译 | x86_64 | 5.4、5.10、5.15、6.6、6.8、6.9、6.10、6.12、6.14、6.16、6.18、7.0、7.2、7.3 |
| 上游发布版内核源码，完成目标文件交叉编译 | ARM64 | 5.15、6.12、6.18 |

上游编译结果来自 1.2.0。1.4.0 沿用相同的内核接口适配，增加了每条连接的判断逻辑，尚未逐一复测这些上游版本。源码编译检查使用 GCC 12、准备好的内核构建树和 `make -C "$tree" M="$PWD" tcp_andybbr.o`。这一步检查 C 接口和结构体大小，未验证对应内核的符号导出、模块签名、加载或网络性能。构建脚本允许尝试 Linux 5.4–5.19、6.x 和 7.x。未列出的版本、其他架构和厂商修改内核仍需自行验证。

### 定制内核与失败重试

1.4.0 根据目标内核头文件检测 TCP 接口。传统 `min_tso_segs` 回调提供分段下限，部分定制内核使用 `tso_segs(sk, mss_now)`，要求根据当前 MSS、发送节奏和设备限制计算目标分段数。两个回调分别实现。LLVM 内核优先选用对应主版本的工具，支持 [Kbuild 的 LLVM 版本后缀](https://docs.kernel.org/kbuild/llvm.html)。APT 会尝试获取匹配版本的 Clang、LLVM 和 LLD。PVE 按仓库选择 proxmox-headers 或旧版 pve-headers 包。

| 发行内核 | 实际使用的开发包版本 | 验证范围 |
|---|---|---|
| [XanMod](https://xanmod.org/) LTS | `6.18.69-x64v3-xanmod2` | Clang 19.1.7，在隔离 DKMS 目录重现 1.3.0 失败，1.4.0 生成模块并核验 vermagic |
| XanMod LTS | `6.18.69-x64v2-xanmod2`、`6.18.71-x64v1-xanmod1` | 完整模块编译、vermagic |
| XanMod RT / 主线 | `6.18.69-rt-x64v3-xanmod2`、`7.3.11-x64v3-xanmod1` | 使用 Debian 13 的头文件和隔离的 glibc 2.41 运行构建辅助程序，以 Clang 19 编译和核验 vermagic，未验证原厂 Clang 21 环境 |
| [Liquorix](https://liquorix.net/) | `7.3.11-1-liquorix-amd64` | 完整模块编译、vermagic |
| [Proxmox VE](https://pve.proxmox.com/wiki/Package_Repositories) | `6.8.12-43-pve` | 完整模块编译、vermagic |

以上定制内核均未启动或加载模块。请使用与发行版和内核一致的开发包。若 objtool 或 modpost 报 glibc 版本不匹配，请检查软件源对应的发行版，不要直接替换系统 libc。兼容接口检测不能保证所有厂商分支均能使用。

**1.3.0 编译失败后如何重试**　直接运行上方 1.4.0 全新安装命令。安装器仅在旧版未加载、没有托管配置、DKMS 只有 `added` 记录、官方源码校验一致且有 `build/make.log` 时自动恢复。先将日志和源码备份到 `/var/lib/andybbr-failed-1.3.0-随机后缀/`，再通过 DKMS 移除这条失败记录。无需手动删除目录。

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

使用官方 1.3.0 安装器且模块仍在运行的主机，执行下方命令。已是 root 可去掉 `sudo`。

```bash
ref=74ce209edf481261156a38bec9238ac1d0a1d419; (set -eu; f=$(mktemp); trap 'rm -f "$f"' EXIT; u="https://raw.githubusercontent.com/iCyrene093/AndyBBR/$ref/bootstrap.sh"; if command -v curl >/dev/null; then curl -qfsSL --proto '=https' "$u" -o "$f"; else wget -qO "$f" "$u"; fi; sudo sh "$f" "$ref" --upgrade)
```

安装器先为识别到的所有内核编译 1.4.0，成功后再按内核安装，运行中的内核排在最后。保留原模式、守护规则备份和首次安装前的默认算法。已建立连接和监听套接字继续使用内存中的 1.3.0。**脚本本身不重启**。核对 `dkms status -m andybbr` 和 `modinfo -F version tcp_andybbr`，确认目标内核的磁盘版本为 1.4.0 后择时重启。重启会短暂中断连接。启动后以 `cat /sys/module/tcp_andybbr/version` 为准。

安装阶段中断可能造成不同内核的磁盘版本不同。请先查看 DKMS 状态并修复，再重试 `--upgrade`，切勿在有错误时直接重启。此选项不能和 `--running-only` 一起使用。

### 从 1.2.0 升级

先撤销自己添加的 `congctl andybbr` 路由、启动钩子或手动全局选择，等待占用旧模块的连接结束。用 1.2.0 对应的脚本卸载，再执行上方 1.4.0 安装命令。1.4.0 不会自动删除用户路由。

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

### 卸载 1.4.0 并恢复

从源码目录执行 `sudo bash install.sh --remove`，或使用以下固定版本命令。

```bash
ref=74ce209edf481261156a38bec9238ac1d0a1d419; (set -o pipefail; curl -qfsSL --proto '=https' "https://raw.githubusercontent.com/iCyrene093/AndyBBR/$ref/install.sh" | sudo bash -s -- --remove)
```

全局模式自动撤销启动配置和暂停规则。若当前默认仍是 `andybbr`，恢复到首次安装前的算法。若已手动切换其他算法，则保留当前选择，原有守护规则恢复后仍可能再次应用其策略。原算法在当前内核不可用时，请先恢复其模块再重试。

有自定义 AndyBBR 路由时需自行清理并重试卸载。若旧连接仍占用模块，不强制断开，待空闲后可运行 `modprobe -r tcp_andybbr` 或随下次重启释放。卸载保留 `/usr/src/andybbr-1.4.0` 和构建依赖。执行 `sysctl net.ipv4.tcp_congestion_control`、`dkms status -m andybbr` 检查结果。

## 测试记录

### 1.4.0 真实线路

Debian 12，6.1.0-59-cloud-amd64。在存在大小包 RTT 差异的同一条线路上，使用 iperf3 反向单流测试 10 秒，保留启动期。两版各测 5 次，轮换先后顺序，只为测速端口选择发送算法，并通过 `ss -tin` 核对。1.4.0 的拥塞控制代码使用独立的临时注册名与 1.3.0 共存。下表对每项指标取各轮算术平均。原版 BBRv1 单次作为参考。

| 算法 | 10 秒平均 Mbps | 第 10 秒 Mbps | TCP 重传次数 | 满载 ping P95 毫秒 |
|---|---:|---:|---:|---:|
| 原版 BBRv1（1 次） | 570 | 160 | 3199 | 13.3 |
| 1.3.0（5 次） | 2002 | 2150 | 27707 | 17.84 |
| **1.4.0（5 次）** | **2046** | **2341** | **23623** | **15.84** |

1.3.0 和 1.4.0 的单轮平均速度中位数分别为 2055 和 2058 Mbps。新版在五组中三组均速更高，两组较低。结果支持本次保留前十秒加速的目标，不能保证每次更快。每轮末次发送端采样的 `bytes_retrans / bytes_sent` 平均值从 1.42% 降到 1.21%。重传不等同于网络实际丢包。

随后使用公开源码原地升级并重启一次。确认系统自动选择 `andybbr` 后，不带临时选路规则的单次复测为平均 2054 Mbps、第 10 秒 2134 Mbps。重传 21493 次，ping P95 为 15.6 ms。该轮未计入上表。

**真实四流与短连接**　同一线路四流下载 6 秒，各测 1 次。按原版 / 1.3.0 / 1.4.0 排列，吞吐为 1429 / 2090 / 2088 Mbps，重传为 3190 / 19058 / 17090 次，ping P95 为 16.7 / 28.5 / 20.4 ms。**在这条能触发补偿的真实线路上，1.4.0 的重传和满载延迟仍高于原版。** 对延迟优先的业务，建议先按路由测试。另做了 135 次从连接建立到接收完整响应的 TCP 测试，全部完成。每种算法每种大小各 15 次，不包含 DNS、TLS 和业务逻辑。

| 响应大小 | 原版 BBRv1 中位数 ms | 1.3.0 | 1.4.0 |
|---|---:|---:|---:|
| 1 KiB | 51.53 | 52.40 | 51.52 |
| 32 KiB | 93.04 | 90.85 | 94.60 |
| 1 MiB | 452.12 | 431.90 | 444.83 |

### 隔离测试

同一台主机使用三个 Linux 网络命名空间模拟发送、转发、接收，转发端用 netem 设置延迟、带宽、队列与丢包。每格按 **原版 BBRv1 / 1.3.0 / 1.4.0** 排列。延迟列为带负载时收到 ping 回复的第 95 百分位。不同场景分组并行执行，1.4.0 在最后一次调整后单独重跑，受主机调度和随机丢包影响。

**持续满载**　每组各 25 秒，取单轮结果。

| 模拟场景 | 吞吐 Mbps | 重传次数 | ping P95 毫秒 | 回复数（发出 495） |
|---|---:|---:|---:|---:|
| 4 流，80 Mbps，基础 RTT 10 ms，队列 220 包 | 75.47 / 75.38 / 75.47 | 14 / 10565 / 17 | 29.4 / 38.2 / 30.0 | 495 / 471 / 495 |
| 8 流，30 Mbps，基础 RTT 6 ms，队列 300 包 | 28.67 / 28.67 / 28.67 | 0 / 0 / 0 | 65.1 / 84.7 / 65.4 | 495 / 495 / 495 |

整机重启后，使用正式模块和仓库中的 `benchmark.sh --long` 额外复核。四流下原版和 1.4.0 各重传 14 次，ping P95 分别为 29.5 和 29.4 ms。八流下两者均无重传，ping P95 分别为 65.1 和 65.7 ms。四组 ping 均收到全部 495 个回复。

**其他场景**　每个算法每种场景各测 3 轮，每轮 5 秒，按各项中位数统计。

| 模拟场景 | 吞吐 Mbps | 重传次数 | ping P95 毫秒 |
|---|---:|---:|---:|
| 4 流共享 80 Mbps | 76.28 / 75.60 / 76.28 | 14 / 2465 / 12 | 32.7 / 38.2 / 32.3 |
| 与 CUBIC 共享 30 Mbps | 4.29 / 6.93 / 4.52 | 2 / 2 / 2 | 74.7 / 72.1 / 74.9 |
| 城域 16 ms / 50 Mbps | 47.34 / 47.34 / 47.34 | 187 / 187 / 187 | 23 / 22.9 / 22.9 |
| 深队列 4 ms / 20 Mbps | 19.10 / 19.10 / 19.10 | 0 / 0 / 0 | 9.03 / 9.03 / 9.03 |
| 浅队列 12 ms / 40 Mbps | 37.63 / 37.63 / 37.66 | 525 / 531 / 521 | 15.2 / 15.2 / 15.1 |
| 0.5% 单向随机丢包 / 50 Mbps | 47.43 / 47.50 / 47.44 | 108 / 93 / 104 | 18.5 / 18.4 / 18.2 |
| 低延迟 2 ms / 150 Mbps | 143.30 / 143.28 / 143.27 | 2427 / 2348 / 2383 | 5.66 / 5.67 / 5.57 |
| 长 RTT 90 ms / 50 Mbps | 42.94 / 42.94 / 42.94 | 850 / 851 / 852 | 165 / 165 / 165 |
| 应用限速 5 Mbps | 5.02 / 5.02 / 5.02 | 0 / 0 / 0 | 16.4 / 16.3 / 18.1 |

与 CUBIC 并发的场景中，另一条 CUBIC 流的中位吞吐为 24.35 / 21.72 / 24.12 Mbps。结果适用于这些特定队列和链路，未覆盖所有共享瓶颈、真实移动网络、AQM 或长期生产负载。

**复测**　安装 `iperf3`、`iproute2`、`ethtool`、`jq`、`ping` 及常用命令行工具后，在测试主机运行 `sudo bash benchmark.sh` 或 `sudo bash benchmark.sh --long`。脚本对比当前安装的 `andybbr` 与原版 `bbr`，不改业务网卡和默认算法。需要内核支持网络命名空间、veth、fq 和 netem。结果路径在脚本启动时输出，终止时清理测试命名空间。

[逐轮数据和说明](tests/README.md) · [历史 1.3.0 测试](https://github.com/iCyrene093/AndyBBR/blob/5f8e4609f93f74aa228fbbe5c0db978f715a4aa3/README.md#测试记录)

## 工作原理

基于 [Linux stable v6.1.174 的 tcp_bbr.c](https://github.com/gregkh/linux/blob/v6.1.174/net/ipv4/tcp_bbr.c)。保留原版 BBR 的带宽估计、发包节奏和最低 RTT 探测。额外记录当前和上一组各 8 个传输轮次的有效数据 RTT 最小值，过滤小规模在途数据、重传、延迟确认和应用受限的样本。

1.4.0 将判断限制在单个 TCP 套接字内。算法不统计全机连接数，不按地址或端口特判。

1. 在 STARTUP 的前 6 个交付轮次内，记录 4–48 个在途包时的有效 RTT。要求至少两个样本，排除重传、延迟 ACK 和应用受限样本。早期和持续数据 RTT 的最小值都至少为基准的两倍，才能继续判断。
2. 仅在 PROBE_BW 阶段、基准 RTT 不超过 20 ms、估算的基础带宽时延积至少 128 包时允许补偿。持续数据 RTT 超出早期值约三分之一，或 BBR 识别到长期限速时，使用原版窗口增益。估算补偿时最多计入早期 RTT 以上 3 ms，保留 41 ms 和 3.875 倍基础窗口增益上限。
3. 每轮累计 TCP 报告的丢失段，与换轮时的在途包数比较。约 1% 以上时逐级降低补偿余量，约 10% 以上或计数饱和时退回原版窗口增益，压力消退后才再次允许补偿。平滑 RTT 高于早期 RTT 加上 10% 或 1 ms（取较大者）时，还会按超出部分的两倍收回额外窗口预算，最低退到原版增益。它是拥塞信号的近似值，不能解释为网络真实丢包率。

正常路径保留 BBRv1 的发送节奏、STARTUP 和 PROBE_RTT。未添加延迟。早期样本不足、链路基准发生变化、队列在启动时已经拥塞等情况仍可能导致判断偏差。详见 [tcp_andybbr.c](tcp_andybbr.c)。

## English quick start

Existing managed 1.3.0 installs can use `--upgrade` and reboot once after verifying DKMS. Use the pinned root or sudo command above on the **TCP sender**. The installer selects `andybbr` as the default for new TCP connections, keeps existing TCP tuning, and pauses recognized BBR reset rules in tcp-edge, dedicated systemd services and system cron. Use `--module-only` to skip activation and rule changes. Check `ss -tin` on a new connection. Keep matching headers installed for DKMS. Only Debian 12 x86_64 was tested live. Higher throughput may involve more retransmissions.

Remove any custom AndyBBR routes, then run `sudo bash install.sh --remove` with the same version. This restores managed rules and the original default if AndyBBR is still selected. Changes made independently since installation may require manual review.

## 许可

[GPL-2.0-only](LICENSE)。保留上游作者署名。欢迎提交问题时附上内核版本、架构、DKMS 构建日志与去标识化测速结果。请先移除公网 IP、凭据和其他敏感信息。
