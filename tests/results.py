"""Recompute the public comparison tables. Uses only Python's standard library."""
import csv
from collections import defaultdict
from pathlib import Path
from statistics import mean, median

root = Path(__file__).resolve().parent


def read(name):
    with (root / name).open(encoding="utf-8", newline="") as f:
        return list(csv.DictReader(f))


def average(group, field):
    return mean(float(row[field]) for row in group)


def retrans_per_gb(group):
    return mean(int(r["retrans"]) * 8000 / int(r["seconds"]) / float(r["rx_mbps"])
                for r in group)


def public():
    pairs = defaultdict(lambda: defaultdict(list))
    minima = defaultdict(list)
    for r in read("v150.csv"):
        ref, rtt, flows = r["reference"], int(r["rtt_ms"]), int(r["flows"])
        minima[rtt].append(float(r["ping_min_ms"]))
        assert len(r["per_second_mbps"].split()) == int(r["seconds"]) == {1: 10, 4: 6}[flows]
        pairs[ref, rtt, flows][r["pair"]].append(r)

    assert all(round(median(samples)) == rtt for rtt, samples in minima.items())
    print("| 对照 | RTT ms | 流数 | 对数 | 接收 Mbps | 吞吐变化 | 每 GB 重传变化 | P95 ms |")
    print("|---|---:|---:|---:|---:|---:|---:|---:|")
    for (ref, rtt, flows), tests in sorted(pairs.items()):
        old, new = [], []
        for pair in tests.values():
            assert [r["order"] for r in pair] == ["1", "2"]
            a, b = sorted(pair, key=lambda r: r["algorithm"] == "1.5.0")
            assert (a["algorithm"], b["algorithm"]) == (ref, "1.5.0")
            old.append(a)
            new.append(b)
        assert sum(r["order"] == "1" for r in old) * 2 == len(tests)
        x, y = (average(v, "rx_mbps") for v in (old, new))
        loss = retrans_per_gb(new) / retrans_per_gb(old) - 1
        p, q = (average(v, "ping_p95_ms") for v in (old, new))
        print(f"| {ref} | {rtt} | {flows} | {len(tests)} | {x:.2f} / {y:.2f} | "
              f"{y/x-1:+.2%} | {loss:+.2%} | {p:.2f} / {q:.2f} |")


def isolated():
    groups = defaultdict(lambda: defaultdict(list))
    for r in read("v150-lab.csv"):
        groups[r["small_rtt_ms"], r["data_rtt_ms"], r["flows"]][r["algorithm"]].append(r)

    print("| 小包 / 大包 RTT ms | 流数 | 对数 | 接收 Mbps | 最后四秒 Mbps | P95 ms |")
    print("|---|---:|---:|---:|---:|---:|")
    for (small, data, flows), group in sorted(groups.items()):
        a, b = group["1.4.0"], group["1.5.0"]
        assert len(a) == len(b) and all(int(r["retrans"]) == 0 for r in a+b)
        assert [(r["batch"], r["trial"]) for r in a] == [(r["batch"], r["trial"]) for r in b]
        values = [" / ".join(f"{average(rows, key):.2f}" for rows in (a, b)) if a[0][key] else "—"
                  for key in ("rx_mbps", "last4_mbps", "ping_p95_ms")]
        print(f"| {small} / {data} | {flows} | {len(a)} | " + " | ".join(values) + " |")


if __name__ == "__main__":
    public()
    print()
    isolated()
