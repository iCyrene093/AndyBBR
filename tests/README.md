# 1.4.0 测试数据

本组测试使用 Debian 12 x86_64，6.1.0-59-cloud-amd64。各表的 bbr 指该系统的内核 BBRv1。1.3.0 与 1.4.0 是 AndyBBR 模块版本。升级前的 1.4.0 使用独立注册名与 1.3.0 同时运行，按测试端口选择发送算法，复核后删除测试规则。最终增加的定制内核 TSO 接口分支在此 Debian 内核上不启用。完整环境与限制见[项目说明](../README.md#测试记录)。

| 文件 | 说明 |
|---|---|
| [live.csv](live.csv) | TCP 反向单流 10 秒，stock 为原版单次参考，comparison 为两版各 5 次的交替测试，postboot 为升级重启后无临时规则的单次复核。s1 至 s10 为逐秒接收速度，单位 Mbps。最后两项字节计数取自结束前最后一次 ss 采样。 |
| [parallel.csv](parallel.csv) | 真实线路反向下载 4 流 6 秒，三种算法各 1 次。s1 至 s6 单位 Mbps。 |
| [short.csv](short.csv) | 从 TCP 建连开始至接收完整响应的耗时，每种响应长度和算法各 15 次。 |
| [lab5s.csv](lab5s.csv) | 隔离场景 5 秒测试，每场景每算法 3 次。 |
| [lab25s.csv](lab25s.csv) | 隔离持续满载测试，每场景每算法 1 次。 |
| [postboot25s.csv](postboot25s.csv) | 正式升级并重启后用仓库中的 benchmark.sh --long 独立复核。 |

场景名与 [benchmark.sh](../benchmark.sh) 对应。multi 为四流，busy 为八流，compete 为与 CUBIC 竞争，other_cubic_mbps 只在 compete 中有意义。ping 的 P50/P95 使用收到的响应计算。ping_received 是回复数，5 秒每次发 98 包，25 秒每次发 495 包。重传次数是 iperf3 的 TCP 发送端统计，不代表丢包百分比。

同轮次使用相同的网络参数，但带宽、排队和 CPU 调度会变化。公开表格只汇总用于比较的最终版本数据，未纳入开发过程中的其他候选版本。
