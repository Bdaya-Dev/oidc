#!/usr/bin/env python3
"""Summarise how loaded the iOS CI simulator host was, and how that showed up
in the browser flows (#469).

Inputs, all optional (a missing file just drops its section):
  --runner-log    `log show` output for the Runner process (the harness's
                  "flutter: " print lines).
  --launch-log    `log show` output for runningboardd launch lines.
  --host-load     host-load.jsonl from tool/ci/host_sampler.py.

Everything is read AFTER the tests, from the simulator's persisted log store,
so measuring adds no load while the tests run.

Metrics:
  logins            per-module login duration, harness "Starting login" ->
                    "[e2e] <module> -> authResult". A healthy iOS login takes
                    ~3-5s; >10s is counted as delayed, >30s as a stall.
  WebContent launch runningboardd "Executing launch request" for a
                    com.apple.WebKit.WebContent job -> the first line naming
                    that job's uuid with a pid ("Now tracking process").
                    Healthy launches take ~1.5s.
  host              load average (1m), runnable threads, total %CPU, free
                    pages, swapouts, and the programs that used the most CPU.
"""

import argparse
import json
import os
import re
import statistics
import sys
from datetime import datetime

sys.path.insert(0, os.path.join(os.path.dirname(__file__), '..', '..', 'tool', 'ci'))
from host_sampler import summarize_samples  # noqa: E402


def _ts(line):
    try:
        return datetime.strptime(line[:23], '%Y-%m-%d %H:%M:%S.%f')
    except ValueError:
        return None


def logins(path):
    start, name, rows = None, None, []
    for line in open(path, encoding='utf-8', errors='replace'):
        if 'flutter: ' not in line:
            continue
        ts = _ts(line)
        if ts is None:
            continue
        m = re.search(r'oidc\.conformance\.([\w-]+)\.\w+\] Starting login', line)
        if m:
            start, name = ts, m.group(1)
            continue
        # A discarded first attempt (the harness's gated rerun) never prints
        # authResult; its RERUN line closes it instead, so the stall it was
        # discarded for still counts here.
        m = re.search(r'\[e2e\] ([\w-]+) -> (?:authResult|RERUN:)', line)
        if m and start is not None and m.group(1) == name:
            rows.append(((ts - start).total_seconds(), name, start))
            start = None
    return rows


def launches(path):
    pending, rows = {}, []
    for line in open(path, encoding='utf-8', errors='replace'):
        ts = _ts(line)
        if ts is None:
            continue
        m = re.search(r'\[uuid:([0-9A-F-]{36})\]', line)
        if not m:
            continue
        uuid = m.group(1)
        if ('Executing launch request' in line
                and 'com.apple.WebKit.WebContent' in line):
            pending[uuid] = ts
        # The launched job's own lines carry "...{definition:…}:<pid>]".
        elif uuid in pending and re.search(r'[\]}]:\d+\]', line):
            rows.append(((ts - pending.pop(uuid)).total_seconds(), ts))
    return rows


def host(path):
    samples = []
    for line in open(path, encoding='utf-8', errors='replace'):
        line = line.strip()
        if not line:
            continue
        try:
            samples.append(json.loads(line))
        except ValueError:
            # The sampler was killed mid-line.
            continue
    return summarize_samples(samples)


def host_lines(summary):
    if summary is None:
        return ['host: no samples']
    s = summary
    lines = [
        f"host: load1 median={s['load1_median']:.0f} max={s['load1_max']:.0f} "
        f"on {s['ncpu']} CPUs; runnable threads median="
        f"{s['runnable_threads_median']} of {s['threads_median']}; "
        f"CPU busy median={s['cpu_busy_pct_median']}%; "
        f"total %CPU median={s['pcpu_total_median']}; pages free median="
        f"{s['free_pages_median']} min={s['free_pages_min']}; swapouts end="
        f"{s['swapouts_end']}; pressure max={s['pressure_max']}",
        f"host CPU over {s['seconds']}s (100% = one CPU busy throughout):",
    ]
    for c in s['cpu']:
        lines.append(f"  {c['pct_of_one_cpu']:6.1f}% {c['cpu_s']:8.1f}s {c['program']}")
    return lines


def _dist(values):
    if not values:
        return 'n=0'
    v = sorted(values)
    return (f'n={len(v)} median={statistics.median(v):.1f}s '
            f'p90={v[int(len(v) * 0.9)]:.1f}s max={v[-1]:.1f}s')


def main():
    p = argparse.ArgumentParser()
    p.add_argument('--runner-log')
    p.add_argument('--launch-log')
    p.add_argument('--host-load')
    a = p.parse_args()
    out = []
    if a.runner_log:
        try:
            rows = logins(a.runner_log)
            d = [r[0] for r in rows]
            out.append(f'logins: {_dist(d)}; >10s: {sum(x > 10 for x in d)}; '
                       f'>30s (stall): {sum(x > 30 for x in d)}')
            for secs, name, start in sorted(rows, reverse=True)[:8]:
                if secs > 10:
                    out.append(f'  {secs:6.1f}s {name} @{start:%H:%M:%S}')
        except OSError as e:
            out.append(f'logins: unreadable ({e})')
    if a.launch_log:
        try:
            rows = launches(a.launch_log)
            d = [r[0] for r in rows]
            out.append(f'WebContent launch: {_dist(d)}; >10s: '
                       f'{sum(x > 10 for x in d)}')
        except OSError as e:
            out.append(f'WebContent launch: unreadable ({e})')
    if a.host_load:
        try:
            out.extend(host_lines(host(a.host_load)))
        except OSError as e:
            out.append(f'host: unreadable ({e})')
    print('\n'.join('[ios-metrics] ' + line for line in out))


if __name__ == '__main__':
    sys.exit(main())
