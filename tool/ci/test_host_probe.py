"""tool/ci/host_probe.sh against a local server and a closed port."""

import http.server
import json
import os
import pathlib
import shutil
import socket
import subprocess
import threading
import unittest

SCRIPT = pathlib.Path(__file__).with_name("host_probe.sh")


class _Unauthorized(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(401)
        self.end_headers()

    def log_message(self, *args):
        pass


def _probe(url, count):
    env = dict(os.environ, HOST_PROBE_URL=url, HOST_PROBE_INTERVAL="0",
               HOST_PROBE_TIMEOUT="5", HOST_PROBE_COUNT=str(count))
    run = subprocess.run([shutil.which("bash"), SCRIPT.as_posix()], env=env,
                         capture_output=True, text=True, timeout=60)
    return run.returncode, [json.loads(x) for x in run.stdout.splitlines()]


class HostProbeTest(unittest.TestCase):
    def test_an_answered_request_is_one_line_each(self):
        server = http.server.HTTPServer(("127.0.0.1", 0), _Unauthorized)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        code, lines = _probe(f"http://127.0.0.1:{server.server_port}/", 2)
        self.assertEqual(code, 0)
        self.assertEqual([(x["exit"], x["http"]) for x in lines],
                         [(0, "401"), (0, "401")])
        self.assertEqual(lines[0]["schema"], "oidc.host_probe/1")
        self.assertGreater(lines[0]["total"], 0)

    def test_a_failed_request_is_a_line_too(self):
        with socket.socket() as free:
            free.bind(("127.0.0.1", 0))
            port = free.getsockname()[1]
        code, lines = _probe(f"http://127.0.0.1:{port}/", 1)
        self.assertEqual(code, 0)
        self.assertNotEqual(lines[0]["exit"], 0)
        self.assertEqual(lines[0]["http"], "000")


if __name__ == "__main__":
    unittest.main()
