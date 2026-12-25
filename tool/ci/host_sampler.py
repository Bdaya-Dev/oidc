#!/usr/bin/env python3
"""Samples a macOS CI host's load, CPU and memory as JSON Lines.

Every --interval seconds it appends one object to --out:

  schema       "oidc.host_sample/1"
  t            Unix time of the sample
  load         [1, 5, 15] minute load averages
  ncpu         logical CPUs
  nproc        processes
  pcpu_total   sum of every process's %CPU (ps's decaying average; 100 = one
               CPU)
  cpu_busy_pct share of all CPUs' time that was busy (user + system + nice)
               since the previous sample, from host_statistics; 100 = every
               CPU busy throughout
  threads      threads (one `ps -M` row each), and thread_states: how many
               are in each state (R runnable, S sleeping, I idle,
               U uninterruptible wait, ...)
  cpu_delta    CPU seconds each program used since the previous sample,
               keyed "host:<basename>" or "sim:<basename>" (a process
               running from a simulator runtime or device), entries under
               --min-delta seconds left out. Summed over samples it says
               where the machine's CPU went. A process that started and
               exited between two samples isn't seen.
  top          the --top processes by %CPU: pid, pcpu, rss_kb, cpu_s
               (cumulative CPU seconds), sim, comm (basename)
  vm           vm_stat page counts (free, active, inactive, wired,
               compressed, pageouts, swapouts) and page_size
  pressure     kern.memorystatus_vm_pressure_level (1 normal, 2 warn,
               4 critical)
  sample_ms    how long taking the sample took

With --no-processes it records the machine-wide fields only (no cpu_delta, no
top), for a machine whose process list is private.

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

VM_KEYS = {
    'Pages free': 'free',
    'Pages active': 'active',
    'Pages inactive': 'inactive',
    'Pages wired down': 'wired',
    'Pages occupied by compressor': 'compressed',
    'Pageouts': 'pageouts',
    'Swapouts': 'swapouts',
    'Pageins': 'pageins',
    'Swapins': 'swapins',
    'Compressions': 'compressions',
    'Decompressions': 'decompressions',
}


def parse_swapusage(output):
    """MB of swap in use, from `sysctl -n vm.swapusage`."""
    m = re.search(r'used\s*=\s*([0-9.]+)M', output)
    return float(m.group(1)) if m else None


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
    """Rows of `ps -axo pid=,pcpu=,rss=,time=,comm=`. comm may hold spaces."""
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
                'comm': parts[4].strip(),
            })
        except ValueError:
            continue
    return rows


# A `ps -axM` row: ... %CPU STAT PRI ... (macOS prints its own thread format
# with -M, whatever -o asks for). The first row of a process starts with USER,
# its other threads with PID, so the columns are found by shape, not position.
_THREAD_ROW = re.compile(r'\s\d+\.\d+\s+([A-Z][A-Za-z+<>]*)\s+\d+[A-Za-z]?\s')


def parse_thread_states(output, by_program=None):
    """Thread count and count per state letter, from `ps -axM`.

    With a dict for [by_program], also counts running (R) and uninterruptible
    (U) threads per program: the command is on a process's first row only,
    after STIME and UTIME, and its other thread rows follow it.
    """
    states = {}
    total = 0
    program = None
    for line in output.splitlines():
        m = _THREAD_ROW.search(line)
        if not m:
            continue
        total += 1
        state = m.group(1)[0]
        states[state] = states.get(state, 0) + 1
        if by_program is None:
            continue
        rest = line[m.end():].split()
        if len(rest) > 2:
            program = key_of(' '.join(rest[2:]).split(' -')[0])
        if program and state in ('R', 'U'):
            counts = by_program.setdefault(program, {})
            counts[state] = counts.get(state, 0) + 1
    return total, states


def _host_cpu_ticks():
    """[user, system, idle, nice] ticks summed over all CPUs since boot
    (host_statistics HOST_CPU_LOAD_INFO), or None off macOS."""
    try:
        import ctypes
        import ctypes.util
        libc = ctypes.CDLL(ctypes.util.find_library('c'))
        ticks = (ctypes.c_uint * 4)()
        count = ctypes.c_uint(4)
        if libc.host_statistics(libc.mach_host_self(), 3, ticks, ctypes.byref(count)) != 0:
            return None
        return list(ticks)
    except (OSError, AttributeError, TypeError):
        return None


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


def key_of(comm):
    return ('sim:' if is_sim(comm) else 'host:') + os.path.basename(comm)


def cpu_deltas(rows, previous, min_delta):
    """CPU seconds per program since [previous] ({pid: (comm, cpu_s)}).

    A pid that is new, or now runs a different program, counts in full.
    """
    totals = {}
    for r in rows:
        before = previous.get(r['pid'])
        used = r['cpu_s'] - before[1] if before and before[0] == r['comm'] else r['cpu_s']
        if used > 0:
            k = key_of(r['comm'])
            totals[k] = totals.get(k, 0.0) + used
    return {k: round(v, 2) for k, v in sorted(totals.items()) if v >= min_delta}


def top_processes(rows, n):
    ranked = sorted(rows, key=lambda r: r['pcpu'], reverse=True)[:n]
    return [dict(r, comm=os.path.basename(r['comm']), sim=is_sim(r['comm'])) for r in ranked]


def _median(values):
    v = sorted(values)
    if not v:
        return None
    mid = len(v) // 2
    return v[mid] if len(v) % 2 else (v[mid - 1] + v[mid]) / 2


def summarize_samples(samples, top=10):
    """What a run of samples says about the host, as a dict.

    cpu: the programs that used the most CPU over the run, in CPU seconds and
    as a share of one CPU (100 = one CPU busy the whole time).
    """
    samples = [s for s in samples if s.get('schema') == 'oidc.host_sample/1']
    if not samples:
        return None
    span = samples[-1]['t'] - samples[0]['t'] if len(samples) > 1 else 0
    used = {}
    for s in samples:
        for k, v in (s.get('cpu_delta') or {}).items():
            used[k] = used.get(k, 0.0) + v
    ranked = sorted(used.items(), key=lambda kv: kv[1], reverse=True)[:top]

    def med(get):
        return _median([x for x in (get(s) for s in samples) if x is not None])

    return {
        'samples': len(samples),
        'seconds': round(span),
        'ncpu': samples[-1].get('ncpu'),
        'load1_median': med(lambda s: s['load'][0]),
        'load1_max': max(s['load'][0] for s in samples),
        'runnable_threads_median': med(lambda s: s.get('thread_states', {}).get('R')),
        'threads_median': med(lambda s: s.get('threads')),
        'pcpu_total_median': med(lambda s: s.get('pcpu_total')),
        'cpu_busy_pct_median': med(lambda s: s.get('cpu_busy_pct')),
        'free_pages_median': med(lambda s: s.get('vm', {}).get('free')),
        'free_pages_min': min((s.get('vm', {}).get('free') for s in samples
                               if s.get('vm', {}).get('free') is not None), default=None),
        'swapouts_end': samples[-1].get('vm', {}).get('swapouts'),
        'pressure_max': max((s.get('pressure') or 0 for s in samples), default=None),
        'cpu': [{'program': k, 'cpu_s': round(v, 1),
                 'pct_of_one_cpu': round(100 * v / span, 1) if span else None}
                for k, v in ranked],
    }


def run(cmd):
    return subprocess.run(cmd, capture_output=True, text=True, errors='replace').stdout


class Sampler:
    def __init__(self, args, ncpu, runner=run, loadavg=None, cpu_ticks=None):
        self.loadavg = loadavg or os.getloadavg
        self.cpu_ticks = cpu_ticks or _host_cpu_ticks
        self.previous_ticks = None
        self.args = args
        self.ncpu = ncpu
        self.run = runner
        self.previous = None

    def sample(self):
        start = time.monotonic()
        out = {'schema': 'oidc.host_sample/1', 't': round(time.time(), 3)}
        out['load'] = [round(x, 2) for x in self.loadavg()]
        out['ncpu'] = self.ncpu
        rows = parse_ps(self.run(['ps', '-axo', 'pid=,pcpu=,rss=,time=,comm=']))
        out['nproc'] = len(rows)
        out['pcpu_total'] = round(sum(r['pcpu'] for r in rows), 1)
        ticks = self.cpu_ticks()
        if ticks and self.previous_ticks:
            d = [b - a for a, b in zip(self.previous_ticks, ticks)]
            if sum(d) > 0:
                # Share of all CPUs' time since the previous sample.
                out['cpu_busy_pct'] = round(100 * (d[0] + d[1] + d[3]) / sum(d), 1)
        self.previous_ticks = ticks
        by_program = {} if self.args.processes else None
        out['threads'], out['thread_states'] = parse_thread_states(
            self.run(['ps', '-axM']), by_program)
        if by_program:
            out['ru_threads'] = {
                k: v for k, v in sorted(by_program.items())
                if sum(v.values()) >= 2}
        if self.args.processes:
            # The first sample has no baseline; its deltas would be whole
            # lifetimes, so it records none.
            if self.previous is not None:
                out['cpu_delta'] = cpu_deltas(rows, self.previous, self.args.min_delta)
            out['top'] = top_processes(rows, self.args.top)
            self.previous = {r['pid']: (r['comm'], r['cpu_s']) for r in rows}
        out['vm'] = parse_vm_stat(self.run(['vm_stat']))
        out['swap_used_mb'] = parse_swapusage(
            self.run(['sysctl', '-n', 'vm.swapusage']))
        try:
            out['pressure'] = int(self.run(
                ['sysctl', '-n', 'kern.memorystatus_vm_pressure_level']).strip())
        except ValueError:
            out['pressure'] = None
        out['sample_ms'] = round((time.monotonic() - start) * 1000)
        return out


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    p.add_argument('--out', required=True)
    p.add_argument('--interval', type=float, default=3.0)
    p.add_argument('--top', type=int, default=8)
    p.add_argument('--min-delta', type=float, default=0.05)
    p.add_argument('--no-processes', dest='processes', action='store_false')
    p.add_argument('--count', type=int, default=0,
                   help='stop after N samples (0 = until signalled)')
    args = p.parse_args(argv)

    stop = []
    signal.signal(signal.SIGTERM, lambda *_: stop.append(1))
    signal.signal(signal.SIGINT, lambda *_: stop.append(1))
    try:
        ncpu = int(run(['sysctl', '-n', 'hw.ncpu']).strip())
    except ValueError:
        ncpu = os.cpu_count()
    sampler = Sampler(args, ncpu)
    n = 0
    with open(args.out, 'a', encoding='utf-8') as f:
        while not stop:
            f.write(json.dumps(sampler.sample(), separators=(',', ':')) + '\n')
            f.flush()
            n += 1
            if args.count and n >= args.count:
                break
            deadline = time.monotonic() + args.interval
            while not stop and time.monotonic() < deadline:
                time.sleep(max(0.0, min(0.2, deadline - time.monotonic())))
    return 0


if __name__ == '__main__':
    sys.exit(main())
