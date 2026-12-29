"""Starts an app with the Secret Service in different states.

xvfb-run /usr/bin/python3 service_cases.py <app> <label> [<case>...]
"""

import glob
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time

SERVICE = "org.freedesktop.secrets"
ROOT = "/org/freedesktop/secrets"
SECRET_SERVICE = "org.freedesktop.Secret.Service"
INTERNAL = "org.gnome.keyring.InternalUnsupportedGuiltRiddenInterface"
CASES = (
    "no bus",
    "no service",
    "no default keyring",
    "locked, nothing can ask",
    "locked, prompt closed",
    "entry not readable",
    "service ends",
)


class Service:
    def __init__(self, folder):
        from gi.repository import Gio, GLib

        self.variant = GLib.Variant
        self.bus = Gio.bus_get_sync(Gio.BusType.SESSION)
        self.folder = folder
        self.start()

    def call(self, interface, method, signature, *arguments, name=SERVICE, path=ROOT):
        return self.bus.call_sync(
            name, path, interface, method, self.variant(signature, arguments), None, 0, 20000, None
        ).unpack()

    def wait(self, running):
        bus = "org.freedesktop.DBus"
        end = time.monotonic() + 20
        while self.call(bus, "NameHasOwner", "(s)", SERVICE, name=bus, path="/")[0] != running:
            if time.monotonic() > end:
                raise TimeoutError(f"service running={running}")
            time.sleep(0.05)

    def start(self):
        self.process = subprocess.Popen(
            ["gnome-keyring-daemon", "--foreground", "--components=secrets",
             f"--control-directory={self.folder}"],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        self.wait(True)

    def stop(self):
        self.process.terminate()
        self.process.wait(20)
        self.wait(False)

    def create(self, password):
        session = self.call(SECRET_SERVICE, "OpenSession", "(sv)", "plain", self.variant("s", ""))[1]
        label = {"org.freedesktop.Secret.Collection.Label": self.variant("s", "test")}
        path = self.call(
            INTERNAL, "CreateWithMasterPassword", "(a{sv}(oayays))", label,
            (session, b"", password.encode(), "text/plain"),
        )[0]
        self.call(SECRET_SERVICE, "SetAlias", "(so)", "default", path)


def start_app(app, action, **more):
    env = {**os.environ, "ACTION": action, **more}
    try:
        done = subprocess.run([app], env=env, timeout=100, capture_output=True, text=True, errors="replace")
        code, out, err = done.returncode, done.stdout, done.stderr
    except subprocess.TimeoutExpired as e:
        code = "none, still running after 100 s"
        out, err = ((x or b"").decode(errors="replace") for x in (e.stdout, e.stderr))
    for line in out.splitlines():
        if line.startswith("record: "):
            print(f"  {action} | {line[8:]}")
    if out and not out.endswith("\n"):
        print()
    for line in err.splitlines():
        if "terminate called" in line:
            print(f"  {action} | stderr: {line[:160]}")
            break
    print(f"  {action} | exit code: {code}", flush=True)


def close_prompt(log):
    """Presses Escape in the prompt, and ends its process if that has no effect."""
    end = time.monotonic() + 95
    while time.monotonic() < end:
        time.sleep(1)
        found = subprocess.run(["pgrep", "-f", "gcr.*prompter"], capture_output=True, text=True).stdout.split()
        if not found:
            continue
        time.sleep(3)
        windows = subprocess.run(
            ["xdotool", "search", "--onlyvisible", "--name", ".*"], capture_output=True, text=True
        ).stdout.split()
        for window in windows:
            subprocess.run(["xdotool", "windowfocus", window, "key", "Escape"], capture_output=True)
        time.sleep(3)
        still = subprocess.run(["pgrep", "-f", "gcr.*prompter"], capture_output=True, text=True).stdout.split()
        log.append(f"prompt seen, {len(windows)} windows, process after Escape: {bool(still)}")
        for pid in still:
            try:
                os.kill(int(pid), signal.SIGTERM)
            except ProcessLookupError:
                pass
        time.sleep(1)


def run_case(app, case):
    folder = os.environ["CASE_FOLDER"]
    if case in ("no bus", "no service"):
        return start_app(app, "use")
    service = Service(folder)
    try:
        if case == "no default keyring":
            start_app(app, "use")
        elif case.startswith("locked"):
            service.create("a password")
            start_app(app, "write")
            service.stop()
            service.start()
            log = []
            if case.endswith("closed"):
                threading.Thread(target=close_prompt, args=(log,), daemon=True).start()
            start_app(app, "use")
            for line in log:
                print(f"  {line}")
        elif case == "entry not readable":
            service.create("")
            start_app(app, "own")
            time.sleep(1.1)
            start_app(app, "use")
            start_app(app, "use")
        elif case == "service ends":
            service.create("a password")
            start_app(app, "stop", SERVICE_PID=str(service.process.pid))
    finally:
        if service.process.poll() is None:
            service.process.terminate()


def main(app, label, cases):
    # A bus that starts nothing by itself, and one that can start the prompt.
    with open("/usr/share/dbus-1/session.conf", encoding="utf-8") as file:
        config = file.read()
    for case in cases or CASES:
        print(f"== {label} | {case}", flush=True)
        with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as folder:
            env = {k: v for k, v in os.environ.items() if not k.startswith(("DBUS_", "XDG_", "GNOME_"))}
            env.update(HOME=folder, CASE_FOLDER=folder)
            for name in ("XDG_DATA_HOME", "XDG_CONFIG_HOME", "XDG_RUNTIME_DIR"):
                env[name] = os.path.join(folder, name)
                os.mkdir(env[name], 0o700)
            services = os.path.join(folder, "services")
            os.mkdir(services)
            if case.endswith("closed"):
                for file in glob.glob("/usr/share/dbus-1/services/*rompter*.service"):
                    shutil.copy(file, services)
                if not os.listdir(services):
                    print("  no prompter installed")
            path = os.path.join(folder, "bus.conf")
            with open(path, "w", encoding="utf-8") as file:
                file.write(re.sub(r"<standard_session_servicedirs\s*/>",
                                  f"<servicedir>{services}</servicedir>", config))
            command = [sys.executable, __file__, "--case", app, case]
            if case != "no bus":
                command = ["dbus-run-session", f"--config-file={path}", "--", *command]
            try:
                subprocess.run(command, env=env, timeout=300)
            except subprocess.TimeoutExpired:
                print("  the case did not end")


if __name__ == "__main__":
    if sys.argv[1] == "--case":
        run_case(sys.argv[2], sys.argv[3])
    else:
        main(sys.argv[1], sys.argv[2], sys.argv[3:])
