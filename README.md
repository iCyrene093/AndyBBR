# AndyBBR 1.5.0

AndyBBR 是 Linux **TCP 发送端**的拥塞控制模块，基于 [BBRv1](https://github.com/gregkh/linux/blob/v6.1.174/net/ipv4/tcp_bbr.c)，以 `andybbr` 独立注册，与系统 `bbr`、`cubic` 共存。适合大包往返时间明显长于小包，或满载时重传多、排队明显的线路。

1.5.0 移除了 20 ms RTT 限制，依据实际交付速率限制额外在途数据，在有重传和排队迹象时更早结束启动。算法按连接判断，不人为增加延迟。

## 一键安装与升级

在 Linux 发送端运行。首次安装和升级都用下面的命令。支持从官方安装器管理的 1.3.0 及以上版本原地升级。

```sh
(set -eu; f=$(mktemp); trap 'rm -f "$f"' EXIT; u=https://raw.githubusercontent.com/iCyrene093/AndyBBR/397ac71fab48c27aa33cc8a5a489d210ce7b842e/bootstrap.sh; if command -v curl >/dev/null; then curl -qfsSL --proto '=https' "$u" -o "$f"; else wget -qO "$f" "$u"; fi; echo "120ca404d47cab96c46c8d96a58350f8bb714c6273914bf8c8fe56212c4bea97  $f" | sha256sum -c -; if [ "$(id -u)" = 0 ]; then sh "$f"; else sudo sh "$f"; fi)
```

**日常升级无需更换命令。** 提交 ID 指向固定的[引导脚本](https://github.com/iCyrene093/AndyBBR/blob/397ac71fab48c27aa33cc8a5a489d210ce7b842e/bootstrap.sh)，SHA-256 校验该脚本。它每次都读取 [main 的校验清单](https://github.com/iCyrene093/AndyBBR/blob/main/SHA256SUMS)，下载并校验当前稳定版。更换引导脚本时才需更新这两个值。若旧命令以 `ref=` 开头，请改用上面的命令。

- **首次安装**自动检查依赖、匹配内核开发包并校验文件。默认让新 TCP 连接使用 `andybbr`，保留缓冲区、队列和 MTU 等设置，暂停能识别的 BBR 回切规则。
- **升级**保留原安装模式和首次保存的默认算法。Debian 官方内核缺少头文件时会尝试从[历史快照](docs/installation.md#自动检查依赖和多内核构建)补齐，仍缺包的备用内核会告警并跳过。若提示 `staged`，先确认下次启动的内核已通过 DKMS 验证，再择机重启。安装器不会自动重启。
- **仅试用**可在源码目录运行 `sudo bash install.sh --module-only`，保留系统默认算法。详见[安装与维护](docs/installation.md)。

## 与系统原版 BBRv1 的实测对比

下表三条线路的四流测试中，AndyBBR 1.5.0 **平均吞吐提高 3.7% 至 25.7%**，每 GB 重传次数减少约 57% 至 97%，负载期间的 ping P95 均降低。

| 线路特点 | 对照次数 | 吞吐 Mbps | 吞吐变化 | 每 GB 重传变化 | ping P95 ms |
|---|---:|---:|---:|---:|---:|
| 约 155 ms · 长往返、启动慢 | 8 对 | 957 → 1203 | **+25.7%** | −57.0% | 192.9 → 190.8 |
| 约 52 ms · 多流重传多 | 2 对 | 1952 → 2024 | **+3.7%** | −96.9% | 87.2 → 68.6 |
| 约 35 ms · 高带宽、大小包延迟接近 | 4 对 | 1912 → 2125 | **+11.1%** | −96.7% | 73.85 → 45.25 |

箭头表示 **BBRv1 → AndyBBR 1.5.0**。发送端向同一接收端交替运行 iperf3，每次四流 6 秒，包含启动阶段。线路 RTT 取各轮最低 ping 的中位数。另有一条波动较大的线路暂未纳入首页汇总，历史结果见[测试记录](tests/README.md#公网线路)。

约 35 ms 线路另测了 4 对单流。首秒吞吐平均提高 13.2%，但 10 秒均速下降 1.0%，每 GB 重传次数增加 0.9%。

在约 52 ms 和 155 ms 两条线路上，与 **AndyBBR 1.4.0** 相比，单流前 10 秒均速分别提高 22.9% 和 40.2%，四流每 GB 重传次数分别减少 96.4% 和 47.8%。

[逐轮数据与测试方法](tests/README.md) · [支持范围与定制内核](docs/installation.md#支持范围)

## 验证与卸载

```sh
dkms status -m andybbr
cat /sys/module/tcp_andybbr/version
sysctl net.ipv4.tcp_congestion_control
```

全局模式下应看到版本 `1.5.0` 和默认算法 `andybbr`。用 `ss -tin` 检查新连接。已有连接、指定算法的应用或路由可能继续使用其他算法。UDP 和 QUIC 不受影响。

卸载前移除自行添加的 AndyBBR 路由，在匹配版本的源码目录执行 `sudo bash install.sh --remove`。若默认算法仍是 `andybbr`，卸载会恢复首次安装前的默认值，并恢复托管的回切规则。

**兼容性**　安装器支持尝试 Linux 5.4–5.19、6.x 和 7.x，需要 DKMS 及匹配的内核开发包。1.5.0 已在 Debian x86_64 的 6.1 和 6.12 内核上实测。其他内核及发行版的验证范围见[支持范围](docs/installation.md#支持范围)。

[GPL-2.0-only](LICENSE)
