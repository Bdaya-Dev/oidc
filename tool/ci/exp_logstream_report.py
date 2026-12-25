#!/usr/bin/env python3
"""Per-phase summary of host_sampler.py samples for the log-stream experiment."""
import json, sys

samples = [json.loads(l) for l in open(sys.argv[1]) if l.strip()]
phases = [json.loads(l) for l in open(sys.argv[2]) if l.strip()]
WATCH = ['host:diagnosticd', 'sim:diagnosticd', 'host:log', 'sim:log', 'host:simctl', 'sim:apsd', 'host:logd', 'sim:logd']

def cpu_at(s, name, side):
    return (s.get('watched', {}).get(name) or {}).get(side)

out = []
for ph in phases:
    inside = [s for s in samples if ph['start'] <= s['t'] <= ph['end']]
    # The 1-minute load average lags; read it over the last 60 s only.
    late = [s for s in inside if s['t'] >= ph['end'] - 60]
    if len(inside) < 2:
        continue
    a, b = inside[0], inside[-1]
    secs = b['t'] - a['t']
    row = {
        'phase': ph['phase'],
        'seconds': round(secs),
        'stream_lines': ph.get('lines'),
        'stream_lines_per_s': round(ph['lines'] / secs, 1) if ph.get('lines') is not None else None,
        'load1_last60s_mean': round(sum(s['load'][0] for s in late) / len(late), 1),
        'pcpu_total_mean': round(sum(s['pcpu_total'] for s in inside) / len(inside), 1),
        'runnable_threads_mean': round(sum(s['thread_states'].get('R', 0) for s in inside) / len(inside), 1),
        'threads_mean': round(sum(s['threads'] for s in inside) / len(inside)),
    }
    used = {}
    for s in inside[1:]:
        for k, v in (s.get('cpu_delta') or {}).items():
            used[k] = used.get(k, 0.0) + v
    busy = [s['cpu_busy_pct'] for s in inside if 'cpu_busy_pct' in s]
    row['cpu_busy_pct_mean'] = round(sum(busy) / len(busy), 1) if busy else None
    for name in WATCH:
        row[name + '_pct'] = round(100 * used.get(name, 0.0) / secs, 1)
    row['top3'] = ', '.join(f'{k} {100 * v / secs:.0f}%' for k, v in sorted(used.items(), key=lambda kv: -kv[1])[:3])
    out.append(row)

json.dump(out, open(sys.argv[3], 'w'), indent=2)
keys = list(dict.fromkeys(k for r in out for k in r))
print('| ' + ' | '.join(keys) + ' |')
print('|' + ' --- |' * len(keys))
for r in out:
    print('| ' + ' | '.join(str(r.get(k, '')) for k in keys) + ' |')
