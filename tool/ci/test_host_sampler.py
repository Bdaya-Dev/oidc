import json
import os
import subprocess
import sys
import tempfile
import unittest
from types import SimpleNamespace

sys.path.insert(0, os.path.dirname(__file__))
import host_sampler as hs  # noqa: E402

SIM_DIAG = ('/Library/Developer/CoreSimulator/Volumes/iOS_23E254a/Library/Developer/'
            'CoreSimulator/Profiles/Runtimes/iOS 26.4.simruntime/Contents/Resources/'
            'RuntimeRoot/usr/libexec/diagnosticd')
APP = ('/Users/runner/Library/Developer/CoreSimulator/Devices/74815C59/data/'
       'Containers/Bundle/Application/1A2B/Runner.app/Runner')

# ps -axo pid=,pcpu=,rss=,time=,comm= as macOS prints it; comm keeps spaces.
PS_1 = f'''\
  101  20.0   6656   1:02.50 /usr/libexec/diagnosticd
  202  27.5  21792   2:00.00 {SIM_DIAG}
  303  10.0  95000   0:30.25 {APP}
  404   0.0   1000   0:00.01 /usr/bin/log
'''
PS_2 = f'''\
  101  21.0   6656   1:05.50 /usr/libexec/diagnosticd
  202  28.0  21792   2:04.00 {SIM_DIAG}
  303  12.0  95000   0:31.25 {APP}
  505   5.0   2000   0:00.40 /usr/bin/log
'''
# ps -axM: the first row of a process starts with USER; its other threads
# start with PID. TT is "??" for daemons.
THREADS = '''\
USER               PID   TT   %CPU STAT PRI     STIME     UTIME COMMAND
root                 1   ??    0.0 S    31T   0:01.10   0:02.20 /sbin/launchd
                     1         0.0 S    37T   0:00.00   0:00.00
runner            1557   ??   39.7 R    31T   2:01.00   0:51.79 /Library/Developer/CoreSimulator/Volumes/iOS_23E254a/x/diagnosticd
                  1557        12.0 R    31T   0:10.00   0:05.00
                  1557         3.1 R+   20    0:00.10   0:00.20
_spotlight         453   ??    0.0 I    4     0:00.01   0:00.01 /System/Library/mds_stores
                   453         0.0 U    4     0:00.00   0:00.00

'''
VM_STAT = '''\
Mach Virtual Memory Statistics: (page size of 16384 bytes)
Pages free:                                     4177.
Pages active:                                 123808.
Pages inactive:                               120000.
Pages wired down:                             105878.
Pages occupied by compressor:                  50000.
Pageouts:                                       7106.
Swapouts:                                      31592.
'''


class FakeHost:
    def __init__(self, ps_outputs):
        self.ps_outputs = list(ps_outputs)

    def __call__(self, cmd):
        if cmd[:2] == ['ps', '-axo']:
            return self.ps_outputs.pop(0)
        if cmd == ['ps', '-axM']:
            return THREADS
        if cmd == ['vm_stat']:
            return VM_STAT
        if cmd[:2] == ['sysctl', '-n']:
            return '2\n'
        raise AssertionError(cmd)


def args(processes=True):
    return SimpleNamespace(processes=processes, top=2, min_delta=0.05)


class ParseTest(unittest.TestCase):
    def test_cputime(self):
        self.assertEqual(hs.parse_cputime('0:00.01'), 0.01)
        self.assertEqual(hs.parse_cputime('123:45.50'), 123 * 60 + 45.5)
        self.assertEqual(hs.parse_cputime('1:02:03.00'), 3723)
        self.assertEqual(hs.parse_cputime('2-01:00:00'), 2 * 86400 + 3600)

    def test_ps_keeps_paths_with_spaces(self):
        rows = hs.parse_ps(PS_1 + 'garbage\n  x y z w v\n')
        self.assertEqual(len(rows), 4)
        self.assertEqual(rows[1]['comm'], SIM_DIAG)
        self.assertEqual(rows[1]['cpu_s'], 120.0)

    def test_sim_or_host(self):
        self.assertEqual(hs.key_of(SIM_DIAG), 'sim:diagnosticd')
        self.assertEqual(hs.key_of(APP), 'sim:Runner')
        self.assertEqual(hs.key_of('/usr/libexec/diagnosticd'), 'host:diagnosticd')

    def test_thread_states_and_vm(self):
        self.assertEqual(hs.parse_thread_states(THREADS), (7, {'S': 2, 'R': 3, 'I': 1, 'U': 1}))
        vm = hs.parse_vm_stat(VM_STAT)
        self.assertEqual(vm['page_size'], 16384)
        self.assertEqual(vm['free'], 4177)
        self.assertEqual(vm['compressed'], 50000)
        self.assertEqual(vm['swapouts'], 31592)


class SamplerTest(unittest.TestCase):
    def test_deltas_between_samples(self):
        ticks = iter([[100, 50, 850, 0], [130, 70, 900, 0]])
        s = hs.Sampler(args(), 3, FakeHost([PS_1, PS_2]), lambda: (213.0, 150.0, 90.0),
                       lambda: next(ticks))
        first = s.sample()
        self.assertEqual(first['schema'], 'oidc.host_sample/1')
        self.assertNotIn('cpu_delta', first)
        self.assertEqual(first['load'], [213.0, 150.0, 90.0])
        self.assertEqual(first['nproc'], 4)
        self.assertEqual(first['pcpu_total'], 57.5)
        self.assertEqual(first['threads'], 7)
        self.assertEqual(first['thread_states']['R'], 3)
        self.assertEqual(first['pressure'], 2)
        self.assertEqual([t['comm'] for t in first['top']], ['diagnosticd', 'diagnosticd'])
        self.assertTrue(first['top'][0]['sim'])

        second = s.sample()
        self.assertNotIn('cpu_busy_pct', first)
        self.assertEqual(second['cpu_busy_pct'], 50.0)
        # pid 404 exited; pid 505 is new and counts in full.
        self.assertEqual(second['cpu_delta'], {
            'host:diagnosticd': 3.0,
            'host:log': 0.4,
            'sim:Runner': 1.0,
            'sim:diagnosticd': 4.0,
        })
        json.dumps(second)

    def test_no_processes_keeps_them_out(self):
        s = hs.Sampler(args(processes=False), 3, FakeHost([PS_1, PS_2]), lambda: (1.0, 1.0, 1.0),
                       lambda: None)
        s.sample()
        second = s.sample()
        self.assertNotIn('cpu_delta', second)
        self.assertNotIn('top', second)
        self.assertNotIn(SIM_DIAG, json.dumps(second))
        self.assertEqual(second['nproc'], 4)

    def test_summary(self):
        samples = [
            {'schema': 'oidc.host_sample/1', 't': 0, 'load': [300, 1, 1], 'ncpu': 3,
             'threads': 3000, 'thread_states': {'R': 300}, 'pcpu_total': 290,
             'vm': {'free': 4000, 'swapouts': 10}, 'pressure': 1},
            {'schema': 'oidc.host_sample/1', 't': 100, 'load': [500, 1, 1], 'ncpu': 3,
             'threads': 3100, 'thread_states': {'R': 400}, 'pcpu_total': 300,
             'vm': {'free': 3000, 'swapouts': 20}, 'pressure': 4,
             'cpu_delta': {'sim:diagnosticd': 30.0, 'host:log': 8.0}},
            {'schema': 'other'},
        ]
        s = hs.summarize_samples(samples, top=1)
        self.assertEqual(s['samples'], 2)
        self.assertEqual(s['load1_median'], 400)
        self.assertEqual(s['load1_max'], 500)
        self.assertEqual(s['runnable_threads_median'], 350)
        self.assertEqual(s['free_pages_min'], 3000)
        self.assertEqual(s['swapouts_end'], 20)
        self.assertEqual(s['pressure_max'], 4)
        self.assertEqual(s['cpu'], [{'program': 'sim:diagnosticd', 'cpu_s': 30.0, 'pct_of_one_cpu': 30.0}])
        self.assertIsNone(hs.summarize_samples([]))


class MetricsTest(unittest.TestCase):
    def test_ios_ci_metrics_reads_jsonl(self):
        here = os.path.dirname(os.path.abspath(__file__))
        script = os.path.join(here, '..', '..', '.github', 'scripts', 'ios_ci_metrics.py')
        with tempfile.TemporaryDirectory() as tmp:
            path = os.path.join(tmp, 'host-load.jsonl')
            with open(path, 'w', encoding='utf-8') as f:
                for t, load in ((0, 300), (60, 400)):
                    f.write(json.dumps({
                        'schema': 'oidc.host_sample/1', 't': t, 'load': [load, 1, 1], 'ncpu': 3,
                        'threads': 3000, 'thread_states': {'R': 5}, 'pcpu_total': 280,
                        'vm': {'free': 4000, 'swapouts': 9}, 'pressure': 1,
                        'cpu_delta': {'sim:diagnosticd': 15.0}}) + '\n')
                f.write('{"schema": "oidc.host_sa')  # killed mid-line
            out = subprocess.run([sys.executable, script, '--host-load', path],
                                 capture_output=True, text=True, check=True).stdout
        self.assertIn('[ios-metrics] host: load1 median=350 max=400 on 3 CPUs', out)
        self.assertIn('runnable threads median=5.0 of 3000', out)
        self.assertIn('50.0%     30.0s sim:diagnosticd', out)


if __name__ == '__main__':
    unittest.main()
