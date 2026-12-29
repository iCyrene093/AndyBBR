# AndyBBR

**给小包和大包往返延迟明显不同的 TCP 线路做单独调优。** AndyBBR 是基于 Linux BBRv1 的实验性拥塞控制模块，注册为 `andybbr`，与内核自带的 `bbr` 和 `cubic` 共存。安装过程保留原有 TCP 默认算法，不改网卡、队列、防火墙和系统路由。

[一键安装](#一键安装) · [启用与验证](#启用与验证) · [支持范围](#支持范围) · [升级与卸载](#升级与卸载) · [测试记录](#测试记录)

**English** · Experimental Linux TCP sender module for paths where bulk data has a substantially higher RTT than small packets. Installs through DKMS. Default congestion control stays unchanged. [English quick start](#english-quick-start).

## 什么时候值得试

- 握手、小包往返约 10–20 ms，持续传输时 TCP RTT 长期达到前者的两倍或更多。
- 原版 BBR 在单流下载的前几秒冲高后持续变慢，约十秒后有时能恢复。对照 CUBIC 的速度相对平稳。
- 能控制 TCP **发送端**。客户端运行 `iperf3 -R` 时，发送端是服务器。代理场景中，应在实际向客户端发送 TCP 数据的节点上测试。

先把应用限速、CPU 饱和、接收窗口不足和持续丢包排除在外。单看 ping 无法确认是否适用。AndyBBR 可能增加重传和排队，尤其在拥塞链路上。请先选一个目标地址做对照。UDP、QUIC 和用户态拥塞控制不受此模块控制。

## 一键安装

在**发送端 Linux 宿主机**运行。需要 Bash、curl、CA 证书、管理员权限，以及和运行内核匹配的开发包。建议先[审阅固定版本的安装脚本](https://github.com/iCyrene093/AndyBBR/blob/927fae94d75657d5d68e5775911b7cab2f4d4ccd/install.sh)。下方两条命令任选一条。

**已是 root**

```bash
ref=927fae94d75657d5d68e5775911b7cab2f4d4ccd; (set -o pipefail; curl -qfsSL --proto '=https' "https://raw.githubusercontent.com/iCyrene093/AndyBBR/$ref/install.sh" | bash -s -- --ref "$ref")
```

**使用 sudo**

```bash
ref=927fae94d75657d5d68e5775911b7cab2f4d4ccd; (set -o pipefail; curl -qfsSL --proto '=https' "https://raw.githubusercontent.com/iCyrene093/AndyBBR/$ref/install.sh" | sudo bash -s -- --ref "$ref")
```

命令固定到 1.2.0 的源码提交。安装器按需调用系统包管理器安装构建依赖，使用 DKMS 编译并加载 `tcp_andybbr`，写入 `/etc/modules-load.d/andybbr.conf`。不自动重启。已配置开发环境时可在命令末尾的右括号前加 `--no-deps`。不要把第三方镜像返回的未知脚本直接交给 root 执行。

也可以先下载源码检查，再本地安装。

```bash
git clone https://github.com/iCyrene093/AndyBBR.git
cd AndyBBR
git checkout 927fae94d75657d5d68e5775911b7cab2f4d4ccd
sudo bash install.sh
```

## 启用与验证

以下管理命令以 root 身份执行。先确认内核已经注册模块。

```bash
dkms status -m andybbr
modinfo -F version tcp_andybbr
sysctl net.ipv4.tcp_available_congestion_control net.ipv4.tcp_congestion_control
```

### 先在单条 IPv4 路由上试用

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

### 可选的全局试用

这会影响当前网络命名空间里未指定其他算法的新建 TCP 连接。先记下原值，测试后在同一个 shell 恢复。

```bash
previous=$(sysctl -n net.ipv4.tcp_congestion_control)
sysctl -w net.ipv4.tcp_congestion_control=andybbr
# 在另一终端发起测试并观察 ss -tin
sysctl -w net.ipv4.tcp_congestion_control="$previous"
```

### 如何对照测速

服务端运行 `iperf3 -s -1`，客户端运行 `iperf3 -c SERVER_IP -R -P 1 -t 12 -i 1`。每轮重新启动一次单次服务端。使用同一时段、方向、端口和线程数，分别测试 BBR、CUBIC 和 AndyBBR。只在发送端切换算法，客户端无需安装 AndyBBR。建议交替重复至少三轮，比较逐秒吞吐量、重传及空闲和满载 RTT。避免只看峰值。

## 支持范围

### 内核与架构

| 验证级别 | 架构 | 版本 |
|---|---|---|
| Debian 12 实机 DKMS 编译、加载并用 iperf3 验证算法选择 | x86_64 | 6.1.0-49-cloud-amd64 |
| 安装头文件后通过 DKMS 自动构建、签名并安装，未启动该内核 | x86_64 | 6.1.0-59-cloud-amd64 |
| 上游发布版内核源码，完成目标文件编译 | x86_64 | 5.4、5.10、5.15、6.6、6.8、6.9、6.10、6.12、6.14、6.16、6.18、7.0、7.2、7.3 |
| 上游发布版内核源码，完成目标文件交叉编译 | ARM64 | 5.15、6.12、6.18 |

源码编译检查使用 GCC 12、准备好的内核构建树和 `make -C "$tree" M="$PWD" tcp_andybbr.o`。这一步检查 C 接口和结构体大小，未验证对应内核的符号导出、模块签名、加载或网络性能。构建脚本允许尝试 Linux 5.4–5.19、6.x 和 7.x。未列出的版本、其他架构和厂商修改内核仍需自行验证。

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

`AUTOINSTALL=yes` 允许 DKMS 随内核更新重建模块。要让它工作，内核镜像和匹配的头文件必须同步安装，发行版也需要运行 DKMS 更新钩子。Debian 云内核建议同时跟踪 `linux-image-cloud-amd64` 和 `linux-headers-cloud-amd64`。Ubuntu 请按 generic、HWE 或云内核变体选择匹配的元包。

重启前先检查目标内核。请把示例版本换成实际新版本。

```bash
new_kernel=6.1.0-59-cloud-amd64
dkms autoinstall -k "$new_kernel"
dkms status -m andybbr -k "$new_kernel"
modinfo -k "$new_kernel" -F vermagic tcp_andybbr
```

如果编译失败，保留可启动的旧内核并检查 `/var/lib/dkms/andybbr/` 内的 `make.log`。更新后检查 `uname -r`、`modprobe tcp_andybbr`、路由和新连接。DKMS 无法保证未来内核接口、第三方补丁或安全启动策略始终兼容。

卸载前先移除自定义路由、启动脚本或 sysctl 选择，恢复原 TCP 默认算法，等使用中的套接字关闭。然后从源码目录执行 `sudo bash install.sh --remove`，或使用以下固定版本命令。

```bash
ref=927fae94d75657d5d68e5775911b7cab2f4d4ccd; (set -o pipefail; curl -qfsSL --proto '=https' "https://raw.githubusercontent.com/iCyrene093/AndyBBR/$ref/install.sh" | sudo bash -s -- --remove)
```

卸载会保留 `/usr/src/andybbr-1.2.0` 和构建依赖。升级 AndyBBR 自身时先卸载旧版，再安装新版，以免多个 DKMS 版本冲突。

## 测试记录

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

Use the pinned root or sudo command near the top on the **TCP sender**. DKMS builds `tcp_andybbr` and the installer loads it without changing the system default. Try a single IPv4 host route with `congctl andybbr`, reconnect and check `ss -tin`. Keep matching kernel headers installed. Only Debian 12 x86_64 has been tested live. The other kernel and distribution entries describe build checks or dependency detection only. More throughput can come with more retransmissions. Remove your route and restore any previous defaults before running `sudo bash install.sh --remove`.

## 许可

[GPL-2.0-only](LICENSE)。保留上游作者署名。欢迎提交问题时附上内核版本、架构、DKMS 构建日志与去标识化测速结果。请先移除公网 IP、凭据和其他敏感信息。
