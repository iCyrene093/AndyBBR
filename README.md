# AndyBBR 1.3.0

**给小包和大包往返延迟明显不同的 TCP 线路做单独调优。** AndyBBR 是基于 Linux BBRv1 的实验性拥塞控制模块，注册为 `andybbr`，与内核自带的 `bbr` 和 `cubic` 共存。**1.3.0 安装后立即将新 TCP 连接的默认算法设为 `andybbr`，卸载时恢复原默认值。** 继续使用系统已有的 TCP 缓冲区、队列、MTU 和网卡参数，不替换内核自带的 `tcp_bbr`。

[一键安装](#一键安装) · [启用与验证](#启用与验证) · [支持范围](#支持范围) · [升级与卸载](#升级与卸载) · [测试记录](#测试记录)

**English** · Experimental Linux TCP sender module for paths where bulk data has a substantially higher RTT than small packets. Installs through DKMS. Version 1.3.0 selects andybbr globally and restores the previous default on uninstall. [English quick start](#english-quick-start).

## 什么时候值得试

- 握手、小包往返约 10–20 ms，持续传输时 TCP RTT 长期达到前者的两倍或更多。
- 原版 BBR 在单流下载的前几秒冲高后持续变慢，约十秒后有时能恢复。对照 CUBIC 的速度相对平稳。
- 能控制 TCP **发送端**。客户端运行 `iperf3 -R` 时，发送端是服务器。代理场景中，应在实际向客户端发送 TCP 数据的节点上测试。

先把应用限速、CPU 饱和、接收窗口不足和持续丢包排除在外。单看 ping 无法确认是否适用。AndyBBR 可能增加重传和排队，尤其在拥塞链路上。请先选一个目标地址做对照。UDP、QUIC 和用户态拥塞控制不受此模块控制。

## 一键安装

> **从 1.2.0 升级**请先按[升级与卸载](#升级与卸载)移除旧版及自行创建的专用路由。全新安装可直接运行下方命令。只想加载模块、保留当前默认算法和守护策略时，在安装命令末尾右括号之前加 `--module-only`。

在**发送端 Linux 宿主机**运行。需要 Bash、curl、CA 证书、iproute2、管理员权限，以及和运行内核匹配的开发包。建议先[审阅固定版本的安装脚本](https://github.com/iCyrene093/AndyBBR/blob/02ed417d00690db2f7e18fdb414827e6e69a88cb/install.sh)。下方两条命令任选一条。

**已是 root**

```bash
ref=02ed417d00690db2f7e18fdb414827e6e69a88cb; (set -o pipefail; curl -qfsSL --proto '=https' "https://raw.githubusercontent.com/iCyrene093/AndyBBR/$ref/install.sh" | bash -s -- --ref "$ref")
```

**使用 sudo**

```bash
ref=02ed417d00690db2f7e18fdb414827e6e69a88cb; (set -o pipefail; curl -qfsSL --proto '=https' "https://raw.githubusercontent.com/iCyrene093/AndyBBR/$ref/install.sh" | sudo bash -s -- --ref "$ref")
```

命令固定到 1.3.0 的源码提交。安装器按需调用系统包管理器安装构建依赖，使用 DKMS 编译并加载 `tcp_andybbr`，写入 `/etc/modules-load.d/andybbr.conf`。安装器不重启系统或业务。已配置开发环境时可在命令末尾的右括号前加 `--no-deps`。不要把第三方镜像返回的未知脚本直接交给 root 执行。

也可以先下载源码检查，再本地安装。

```bash
git clone https://github.com/iCyrene093/AndyBBR.git
cd AndyBBR
git checkout 02ed417d00690db2f7e18fdb414827e6e69a88cb
sudo bash install.sh
```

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
| Debian 12 实机加载 1.3.0，完成全局启用、卸载恢复、重装和 iperf3 验证 | x86_64 | 6.1.0-59-cloud-amd64 |
| Debian 12 完成 1.3.0 的 DKMS 构建与安装，先前版本已在该内核运行 | x86_64 | 6.1.0-49-cloud-amd64 |
| 上游发布版内核源码，完成目标文件编译 | x86_64 | 5.4、5.10、5.15、6.6、6.8、6.9、6.10、6.12、6.14、6.16、6.18、7.0、7.2、7.3 |
| 上游发布版内核源码，完成目标文件交叉编译 | ARM64 | 5.15、6.12、6.18 |

上游编译结果来自 1.2.0，1.3.0 的 C 代码仅更新版本标识。源码编译检查使用 GCC 12、准备好的内核构建树和 `make -C "$tree" M="$PWD" tcp_andybbr.o`。这一步检查 C 接口和结构体大小，未验证对应内核的符号导出、模块签名、加载或网络性能。构建脚本允许尝试 Linux 5.4–5.19、6.x 和 7.x。未列出的版本、其他架构和厂商修改内核仍需自行验证。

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

### 从 1.2.0 升级

先撤销自己添加的 `congctl andybbr` 路由、启动钩子或手动全局选择，等待占用旧模块的连接结束。用 1.2.0 对应的脚本卸载，再执行上方 1.3.0 安装命令。1.3.0 不会自动删除用户路由。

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

### 卸载 1.3.0 并恢复

从源码目录执行 `sudo bash install.sh --remove`，或使用以下固定版本命令。

```bash
ref=02ed417d00690db2f7e18fdb414827e6e69a88cb; (set -o pipefail; curl -qfsSL --proto '=https' "https://raw.githubusercontent.com/iCyrene093/AndyBBR/$ref/install.sh" | sudo bash -s -- --remove)
```

全局模式自动撤销启动配置和暂停规则。若当前默认仍是 `andybbr`，恢复到首次安装前的算法。若已手动切换其他算法，则保留当前选择，原有守护规则恢复后仍可能再次应用其策略。原算法在当前内核不可用时，请先恢复其模块再重试。

有自定义 AndyBBR 路由时需自行清理并重试卸载。若旧连接仍占用模块，不强制断开，待空闲后可运行 `modprobe -r tcp_andybbr` 或随下次重启释放。卸载保留 `/usr/src/andybbr-1.3.0` 和构建依赖。执行 `sysctl net.ipv4.tcp_congestion_control`、`dkms status -m andybbr` 检查结果。

## 测试记录

### 1.3.0 全局模式

Debian 12，6.1.0-59-cloud-amd64。相同端点与端口，单 TCP 流反向下载 10 秒，未设置目标专用路由。每种算法各测一轮，平均值按接收端统计。发送端用 `ss -tin` 核实算法。

| 发送算法 | 平均 Mbps | 第 2 秒 | 第 10 秒 | 重传次数 |
|---|---:|---:|---:|---:|
| 内核 BBRv1 | 262 | 752 | 56 | 0 |
| AndyBBR 1.3.0 | 2097 | 2219 | 2053 | 26548 |

这次测试中 AndyBBR 持续吞吐更高，重传明显增多。单线路、各一次的结果无法推断其他线路的收益。

安装前后核对 118 项 `net.core.*` 和 `net.ipv4.tcp_*` 值，只有默认算法、可用算法和允许算法列表变化。触发 tcp-edge 检查时未观察到切回。卸载后 118 项与基线一致，原配置文件哈希和文件保护恢复。验证包含重装、systemd 服务重启和 DKMS 双内核安装，未重启主机。独立 systemd 和 cron 命令的识别与恢复使用隔离样例测试。

### 早期原型

一条存在大小包 RTT 差异的线路，早期 1.1 算法实现，TCP 单流反向下载 10 秒。以下每组为一次测量，未剔除启动期。公开版 1.2.0 延续该窗口调整逻辑并增加跨版本适配。另在 1.2.0 上做了限速连通性复核，未将该轮计入下表。

| 发送算法 | 平均 Mbps | 第 2 秒 | 第 10 秒 | 重传次数 |
|---|---:|---:|---:|---:|
| BBRv1 | 643 | 1959 | 135 | 77 |
| CUBIC | 1519 | 1400 | 1629 | 271 |
| AndyBBR 原型 1.1 | 2121 | 2228 | 2247 | 13262 |

这条线路吞吐量上升的同时重传也更多。链路条件不同，结果可能相反。请根据自己的吞吐、延迟和重传数据决定是否使用。

## 工作原理

基于 [Linux stable v6.1.174 的 tcp_bbr.c](https://github.com/gregkh/linux/blob/v6.1.174/net/ipv4/tcp_bbr.c)。保留原版 BBR 的带宽估计、发包节奏和最低 RTT 探测。额外记录当前和上一组各 8 个传输轮次的有效数据 RTT 最小值，过滤小规模在途数据、重传、延迟确认和应用受限的样本。

当基准 RTT 不超过 20 ms、数据 RTT 至少为其两倍且满足其他限制时，只在 PROBE_BW 阶段调整拥塞窗口增益。补偿目标约为 1.1 倍数据路径带宽时延积，增益上限 3.875，补偿计算同时受 41 ms 带宽时延积约束。未使用 netem、人工等待或握手延迟。具体实现见 [tcp_andybbr.c](tcp_andybbr.c)。

## English quick start

Use the pinned root or sudo command above on the **TCP sender**. The installer selects `andybbr` as the default for new TCP connections, keeps existing TCP tuning, and pauses recognized BBR reset rules in tcp-edge, dedicated systemd services and system cron. Use `--module-only` to skip activation and rule changes. Check `ss -tin` on a new connection. Keep matching headers installed for DKMS. Only Debian 12 x86_64 was tested live. Higher throughput may involve more retransmissions.

Remove any custom AndyBBR routes, then run `sudo bash install.sh --remove` with the same version. This restores managed rules and the original default if AndyBBR is still selected. Changes made independently since installation may require manual review.

## 许可

[GPL-2.0-only](LICENSE)。保留上游作者署名。欢迎提交问题时附上内核版本、架构、DKMS 构建日志与去标识化测速结果。请先移除公网 IP、凭据和其他敏感信息。
