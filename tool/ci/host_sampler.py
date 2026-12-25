#!/usr/bin/env python3
"""Samples a macOS CI host's load, CPU and memory as JSON Lines.

Every --interval seconds it appends one object (schema oidc.host_sample/1) to
--out:

  t            Unix time of the sample
  load         [1, 5, 15] minute load averages
  ncpu         logical CPUs
  nproc        processes
  pcpu_total   sum of every process's %CPU (ps's decaying average; 100 = one
               CPU)
  threads      threads (ps -M rows), and thread_states: count per state letter
               (R runnable, S sleeping < 20 s, I idle, U uninterruptible, ...)
  top          the --top processes by %CPU: pid, pcpu, rss_kb, cpu_s
               (cumulative CPU seconds), sim (runs from a simulator runtime or
               device), comm (full path, or a basename with --no-paths)
  watched      cumulative CPU seconds summed per --watch basename, split by
               host and simulator, e.g. {"diagnosticd": {"host": 812.4,
               "sim": 1630.1}}; differences between samples give CPU used
  vm           vm_stat page counts (free, active, inactive, wired,
               compressed, pageouts, swapouts) and page_size
  pressure     kern.memorystatus_vm_pressure_level (1 normal, 2 warn,
               4 critical)
  sample_ms    how long taking the sample took

With --no-processes it records the machine-wide fields only (no top, no
watched), for machines whose process list is private.

Stops on SIGTERM or SIGINT after finishing the current line.
"""

import argparse
import json
import os
import re
import signal
import subprocess
import sys
import time

SIM_MARKERS = ('/CoreSimulator/Volumes/', '/CoreSimulator/Devices/', '.simruntime/')


def parse_cputime(text):
    """ps `time` ("[[dd-]hh:]mm:ss.cc") as seconds."""
    days = 0
    if '-' in text:
        d, text = text.split('-', 1)
        days = int(d)
    seconds = 0.0
    for part in text.split(':'):
        seconds = seconds * 60 + float(part)
    return days * 86400 + seconds


def parse_ps(output):
    """Rows of `ps -axo pid=,pcpu=,rss=,time=,comm=`."""
    rows = []
    for line in output.splitlines():
        parts = line.split(None, 4)
        if len(parts) < 5:
            continue
        try:
            rows.append({
                'pid': int(parts[0]),
                'pcpu': float(parts[1]),
                'rss_kb': int(parts[2]),
                'cpu_s': round(parse_cputime(parts[3]), 2),
                'comm': parts[4],
            })
        except ValueError:
            continue
    return rows


def parse_thread_states(output):
    """Count per state letter of `ps -axM -o state=` (one row per thread)."""
    states = {}
    total = 0
    for line in output.splitlines():
        line = line.strip()
        if not line:
            continue
        total += 1
        states[line[0]] = states.get(line[0], 0) + 1
    return total, states


VM_KEYS = {
    'Pages free': 'free',
    'Pages active': 'active',
    'Pages inactive': 'inactive',
    'Pages wired down': 'wired',
    'Pages occupied by compressor': 'compressed',
    'Pageouts': 'pageouts',
    'Swapouts': 'swapouts',
}


def parse_vm_stat(output):
    vm = {}
    m = re.search(r'page size of (\d+) bytes', output)
    if m:
        vm['page_size'] = int(m.group(1))
    for line in output.splitlines():
        key, _, value = line.partition(':')
        name = VM_KEYS.get(key.strip())
        if name:
            try:
                vm[name] = int(value.strip().rstrip('.'))
            except ValueError:
                pass
    return vm


def is_sim(comm):
    return any(m in comm for m in SIM_MARKERS)


def summarize(rows, top, watch, paths):
    def shown(comm):
        return comm if paths else os.path.basename(comm)

    ranked = sorted(rows, key=lambda r: r['pcpu'], reverse=True)[:top]
    watched = {}
    for r in rows:
        base = os.path.basename(r['comm'])
        if base in watch:
            side = 'sim' if is_sim(r['comm']) else 'host'
            entry = watched.setdefault(base, {'host': 0.0, 'sim': 0.0})
            entry[side] = round(entry[side] + r['cpu_s'], 2)
    return [
        dict(r, comm=shown(r['comm']), sim=is_sim(r['comm'])) for r in ranked
    ], watched


def run(cmd):
    return subprocess.run(cmd, capture_output=True, text=True, errors='replace').stdout


def sample(args, ncpu):
    start = time.monotonic()
    out = {'schema': 'oidc.host_sample/1', 't': round(time.time(), 3)}
    out['load'] = [round(x, 2) for x in os.getloadavg()]
    out['ncpu'] = ncpu
    rows = parse_ps(run(['ps', '-axo', 'pid=,pcpu=,rss=,time=,comm=']))
    out['nproc'] = len(rows)
    out['pcpu_total'] = round(sum(r['pcpu'] for r in rows), 1)
    out['threads'], out['thread_states'] = parse_thread_states(
        run(['ps', '-axM', '-o', 'state=']))
    if args.processes:
        out['top'], out['watched'] = summarize(rows, args.top, set(args.watch), args.paths)
    out['vm'] = parse_vm_stat(run(['vm_stat']))
    try:
        out['pressure'] = int(run(['sysctl', '-n', 'kern.memorystatus_vm_pressure_level']).strip())
    except ValueError:
        out['pressure'] = None
    out['sample_ms'] = round((time.monotonic() - start) * 1000)
    return out


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    p.add_argument('--out', required=True)
    p.add_argument('--interval', type=float, default=3.0)
    p.add_argument('--top', type=int, default=8)
    p.add_argument('--watch', action='append', default=[],
                   help='process basename whose CPU seconds to record (repeatable)')
    p.add_argument('--no-processes', dest='processes', action='store_false')
    p.add_argument('--no-paths', dest='paths', action='store_false')
    p.add_argument('--count', type=int, default=0, help='stop after N samples (0 = run until signalled)')
    args = p.parse_args(argv)

    stop = []
    signal.signal(signal.SIGTERM, lambda *_: stop.append(1))
    signal.signal(signal.SIGINT, lambda *_: stop.append(1))
    try:
        ncpu = int(run(['sysctl', '-n', 'hw.ncpu']).strip())
    except ValueError:
        ncpu = os.cpu_count()
    n = 0
    with open(args.out, 'a', encoding='utf-8') as f:
        while not stop:
            f.write(json.dumps(sample(args, ncpu), separators=(',', ':')) + '\n')
            f.flush()
            n += 1
            if args.count and n >= args.count:
                break
            deadline = time.monotonic() + args.interval
            while not stop and time.monotonic() < deadline:
                time.sleep(min(0.2, deadline - time.monotonic()) if deadline > time.monotonic() else 0)
    return 0


if __name__ == '__main__':
    sys.exit(main())
