# AndyBBR 1.5.0

AndyBBR 是 Linux **TCP 发送端**的拥塞控制模块，基于 [BBRv1](https://github.com/gregkh/linux/blob/v6.1.174/net/ipv4/tcp_bbr.c)，以 `andybbr` 独立注册，与系统 `bbr`、`cubic` 共存。适合大包往返时间明显长于小包，或满载时重传多、排队明显的线路。

1.5.0 移除了 20 ms RTT 限制，依据实际交付速率限制额外在途数据，在有重传和排队迹象时更早结束启动。算法按连接判断，不人为增加延迟。

## 一键安装与升级

在 Linux 发送端运行。首次安装和从官方安装器管理的 1.3.0 及以上版本升级，始终使用同一条命令。

```sh
(set -eu; f=$(mktemp); trap 'rm -f "$f"' EXIT; u=https://raw.githubusercontent.com/iCyrene093/AndyBBR/397ac71fab48c27aa33cc8a5a489d210ce7b842e/bootstrap.sh; if command -v curl >/dev/null; then curl -qfsSL --proto '=https' "$u" -o "$f"; else wget -qO "$f" "$u"; fi; echo "120ca404d47cab96c46c8d96a58350f8bb714c6273914bf8c8fe56212c4bea97  $f" | sha256sum -c -; if [ "$(id -u)" = 0 ]; then sh "$f"; else sudo sh "$f"; fi)
```

- **首次安装**自动检查依赖、匹配内核开发包并校验文件。默认让新 TCP 连接使用 `andybbr`，保留缓冲区、队列和 MTU 等设置，暂停能识别的 BBR 回切规则。
- **升级**保留原安装模式和首次保存的默认算法。若提示 `staged`，先确认 DKMS 构建成功，再择机重启以加载新版。安装器不会自动重启。
- **仅试用**可在源码目录运行 `sudo bash install.sh --module-only`，保留系统默认算法。详见[安装与维护](docs/installation.md)。

## 实测表现

三条公网线路向同一接收端交替运行 iperf3。下表均与 **AndyBBR 1.4.0** 比较，包含启动阶段。单流测 10 秒，四流测 6 秒。RTT 为各轮最低 ping 的中位数。

| 线路特点 | 单流吞吐 | 四流吞吐 | 四流每 GB 重传 | 四流 ping P95 |
|---|---:|---:|---:|---:|
| 约 41 ms · 高带宽、满载波动大 | +4.1% | 持平（+0.02%） | −93.5% | −44.6 ms |
| 约 52 ms · 多流重传多 | +22.9% | +7.1% | −96.4% | −16.8 ms |
| 约 155 ms · 长往返、启动慢 | +40.2% | +17.2% | −47.8% | −10.5 ms |

**与系统 BBRv1 的取舍**　独立四流对照中，三条线路的每 GB 重传均减少，P95 均降低。但在约 41 ms 的线路上，吞吐由 2146 降至 1989 Mbps（**−7.3%**）。建议在目标线路交替实测，尤其是短连接和满载场景。

[逐轮数据与测试方法](tests/README.md) · [支持范围与定制内核](docs/installation.md#支持范围)

## 验证与卸载

```sh
dkms status -m andybbr
cat /sys/module/tcp_andybbr/version
sysctl net.ipv4.tcp_congestion_control
```

全局模式下应看到版本 `1.5.0` 和默认算法 `andybbr`。用 `ss -tin` 检查新连接。已有连接、指定算法的应用或路由可能继续使用其他算法。UDP 和 QUIC 不受影响。

卸载前移除自行添加的 AndyBBR 路由，在匹配版本的源码目录执行 `sudo bash install.sh --remove`。若默认算法仍是 `andybbr`，卸载会恢复首次安装前的默认值，并恢复托管的回切规则。

**兼容性**　安装器支持尝试 Linux 5.4–5.19、6.x 和 7.x，需要 DKMS 及匹配的内核开发包。1.5.0 已在 Debian x86_64 的 6.1 和 6.12 内核上实测。其他内核及发行版的验证范围见上方文档。

[GPL-2.0-only](LICENSE)
