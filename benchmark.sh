#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# Synthetic sender, router and receiver. No traffic leaves the veth pairs.
set -euo pipefail
[[ $EUID == 0 ]] || { echo 'Run as root on a test host.' >&2; exit 1; }
for cmd in ip tc iperf3 ping ethtool jq timeout awk sort; do
    command -v "$cmd" >/dev/null || { echo "Missing $cmd." >&2; exit 1; }
done
duration=5; trials=3; count=98
cases="lan metro deep shallow loss wan limited multi compete"
if [[ ${1:-} == --long ]]; then
    duration=25; trials=1; count=495; cases="multi busy"
elif (( $# )); then
    echo "Usage: bash benchmark.sh [--long]" >&2; exit 1
fi
for ca in bbr andybbr; do
    grep -qw "$ca" /proc/sys/net/ipv4/tcp_available_congestion_control || modprobe "tcp_$ca"
done
umask 077
out=$(mktemp -d /var/tmp/andybbr-test-XXXXXXXX)
echo "Results in $out/metrics.csv"
cd "$out"
export LC_ALL=C
a=as$$; b=ar$$; c=ac$$; created=()
finish() {
 for ns in "${created[@]}";do
    ip netns pids "$ns" |xargs -r kill 2>/dev/null || :
    ip netns del "$ns" || :
 done
}
trap finish EXIT
trap 'exit 1' HUP TERM INT
for ns in "$a" "$b" "$c"; do ip netns add "$ns";created+=("$ns"); ip -n "$ns" link set lo up;done
ns(){ ip netns exec "$@"; }
ip -n "$a" link add name send0 type veth peer r1 netns "$b"
ip -n "$c" link add name dest0 type veth peer r2 netns "$b"
for item in "$a send0 1.1" "$b r1 1.2" "$b r2 2.1" "$c dest0 2.2"; do
 read -r n dev addr <<<"$item"
 ip -n "$n" addr add "198.18.$addr/24" dev "$dev"
 ip -n "$n" link set "$dev" up
 ns "$n" ethtool -K "$dev" tso off gso off gro off >/dev/null
done
ip -n "$a" route add default via 198.18.1.2
ip -n "$c" route add default via 198.18.2.1
ns "$b" sysctl -q -w net.ipv4.ip_forward=1
ns "$a" tc qdisc replace dev send0 root fq
ns "$c" timeout 490 iperf3 -s -p 5123 >peer.log 2>&1 & 
ns "$c" timeout 490 iperf3 -s -p 5124 >peer2.log 2>&1 &
sleep .25
dst=198.18.2.2
ns "$a" ping -n -c1 "$dst" >/dev/null
printf 'trial,scenario,algo,mbps,retrans,sent_bytes,ping_p50_ms,ping_p95_ms,ping_received,other_cubic_mbps\n' >metrics.csv
for ((trial=1;trial<=trials;trial++)); do
 for scenario in $cases; do
   delay=5; rate=50; q=400; loss=0; p=1; opt=()
   case "$scenario" in
    lan) delay=1; rate=150; q=60;;
    metro) delay=8; q=100;;
    deep) delay=2;rate=20;q=500;;
    shallow) delay=6; q=32;rate=40;;
    loss) delay=6; loss=0.5;;
    wan) delay=45; q=500;;
    limited) opt=(-b 5M);;
    busy) p=8; rate=30; delay=3; q=300;;
    multi) p=4;rate=80; q=220;;
    compete) delay=4; rate=30; q=180;;
   esac
   ns "$b" tc qdisc replace dev r1 root netem delay "${delay}ms" limit 2000
   ns "$b" tc qdisc replace dev r2 root netem limit "$q" delay "${delay}ms" loss "$loss%" rate "${rate}mbit"
   algos="bbr andybbr"; if ((trial==2));then algos="andybbr bbr";fi
   for algo in $algos;do
     key=$trial-$scenario-$algo
     ns "$a" ping -n -i .05 -c "$count" -w "$((duration+1))" "$dst" >"$key.ping" & pp=$!
     other=0
     if [[ $scenario == compete ]]; then
       ns "$a" timeout "$((duration+7))" iperf3 -c "$dst" -p 5124 -C cubic -t "$duration" -J >"$key.other" & op=$!
     fi
     ns "$a" timeout "$((duration+7))" iperf3 -c "$dst" -p 5123 -C "$algo" -t "$duration" -P "$p" "${opt[@]}" -J >"$key.json" || { tail "$key.json";exit 1; }
     wait "$pp" || :
     if [[ $scenario == compete ]];then wait "$op"; other=$(jq '.end.sum_received.bits_per_second/1e6' "$key.other");fi
     jq -e --arg a "$algo" '.end.sender_tcp_congestion==$a' "$key.json" >/dev/null || { jq '.end.sender_tcp_congestion' "$key.json";exit 1; }
     perf=$(jq -r '[.end.sum_received.bits_per_second/1e6,.end.sum_sent.retransmits,.end.sum_sent.bytes]|@csv' "$key.json")
     ping=$(awk -F'time=' '/time=/{print $2+0}' "$key.ping"|sort -n|awk '{v[NR]=$1} END{print v[int(NR*.50+.99)]","v[int(NR*.95+.99)]","NR}')
     echo "$trial,$scenario,$algo,$perf,$ping,$other" >>metrics.csv
   done
 done
done
cat metrics.csv
