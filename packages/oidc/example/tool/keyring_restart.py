"""Checks that GNOME Keyring keeps a session, and what happens without one.

    xvfb-run --auto-servernum /usr/bin/python3 tool/keyring_restart.py <app>

<app> is the example built with integration_test/keyring_restart_app.dart. It
saves a session and reads it back in the same process. Then the daemon is
restarted, and a new process reads the session.

A keyring without a password is a text file, and the daemon can't read a value
with a quote back from it. One with a password is encrypted and takes any value.
The daemon reads the file again after a restart, but also when a write has
changed the time of the file, in whole seconds.

Without a keyring service, or with a locked keyring that nobody can unlock, the
app has to go on: every call ends with an OidcException, also a sign-in.

    python3 tool/keyring_restart.py test <command>

runs <command> with a keyring that has a password. The command can send these
lines to the socket in KEYRING_CONTROL:

- `lock` and `unlock`
- `stop` and `start`, for the service
- `no-default`, `other-default` (a second keyring) and `default`
- `plain-default` (a second keyring, without a password) and `lock-other`. The
  daemon opens such a keyring again without a question.
- `questions`, which returns how often a user would have been asked for a
  password. Every question is closed at once.

    python3 tool/keyring_restart.py lookalike <command>

does the same with keyring_lookalike.py in place of GNOME Keyring, which has the
lines that it knows.

A wrong call of GLib or libsecret ends <command>, instead of only a warning.

Needs gnome-keyring, dbus and python3-gi.
"""

import json
import os
import socketserver
import subprocess
import sys
import tempfile
import threading
import time

SERVICE = "org.freedesktop.secrets"
ROOT = "/org/freedesktop/secrets"
SECRET_SERVICE = "org.freedesktop.Secret.Service"
# The only way to make or open a keyring without a password prompt.
INTERNAL = "org.gnome.keyring.InternalUnsupportedGuiltRiddenInterface"

SESSION = {
    "currentToken": json.dumps({"access_token": "a" * 2000, "token_type": "Bearer"}),
    "userInfo": json.dumps({"sub": "1", "name": 'Zoë "Z" \\ 北\n'}, ensure_ascii=False),
}

# A session bus that starts nothing by itself: neither the daemon, or `stop` would
# only last until the next call, nor the window that asks for a password and waits.
BUS ="""<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN"
  "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig>
  <type>session</type>
  <listen>unix:tmpdir=/tmp</listen>
  <policy context="default">
    <allow send_destination="*" eavesdrop="true"/>
    <allow eavesdrop="true"/>
    <allow own="*"/>
  </policy>
</busconfig>
"""

# The keyrings an app can't use: how the store's error begins, and the code of the
# one that flutter_secure_storage throws in C++.
UNAVAILABLE = {
    "no service": ("The keyring could not be reached", "Libsecret error"),
    "locked": ("The keyring is locked.", "KeyringLocked"),
}


class Keyring:
    """A daemon whose default keyring has `password`."""

    def __init__(self, folder: str, password: str) -> None:
        from gi.repository import Gio, GLib

        self.variant = GLib.Variant
        self.bus = Gio.bus_get_sync(Gio.BusType.SESSION)
        self.folder = folder
        self.password = password.encode()
        self.start()
        self.path = self.other = self.create(password)
        self.make_default(self.path)

    def create(self, password: str) -> str:
        label = {"org.freedesktop.Secret.Collection.Label": self.variant("s", "test")}
        master = self.master(password.encode())
        return self.call(INTERNAL, "CreateWithMasterPassword", "(a{sv}(oayays))", label, master)[0]

    def make_other_default(self, password: str) -> None:
        self.other = self.create(password)
        self.make_default(self.other)

    def make_default(self, path: str) -> None:
        self.call(SECRET_SERVICE, "SetAlias", "(so)", "default", path)

    def call(self, interface, method, signature, *arguments, name=SERVICE, path=ROOT):
        reply = self.bus.call_sync(
            name, path, interface, method, self.variant(signature, arguments), None, 0, 20000, None
        )
        return reply.unpack()

    def master(self, password: bytes):
        plain = self.variant("s", "")
        session = self.call(SECRET_SERVICE, "OpenSession", "(sv)", "plain", plain)[1]
        return (session, b"", password, "text/plain")

    def wait(self, running: bool) -> None:
        bus = "org.freedesktop.DBus"
        end = time.monotonic() + 20
        while True:
            owned = self.call(bus, "NameHasOwner", "(s)", SERVICE, name=bus, path="/")[0]
            if owned == running:
                return
            if time.monotonic() > end:
                raise TimeoutError(f"the keyring daemon is not in the state running={running}")
            time.sleep(0.05)

    def start(self) -> None:
        self.process = subprocess.Popen(
            [
                "gnome-keyring-daemon", "--foreground", "--components=secrets",
                f"--control-directory={self.folder}",
            ],
            stdin=subprocess.DEVNULL,
        )
        self.wait(running=True)

    def stop(self) -> None:
        self.process.terminate()
        self.process.wait(20)
        self.wait(running=False)

    def lock(self, path: str) -> None:
        self.call(SECRET_SERVICE, "Lock", "(ao)", [path])

    def unlock(self) -> None:
        master = self.master(self.password)
        self.call(INTERNAL, "UnlockWithMasterPassword", "(o(oayays))", self.path, master)

    def restart(self) -> None:
        self.stop()
        self.start()
        self.unlock()

    def is_text(self) -> bool:
        name = os.path.basename(self.path) + ".keyring"
        with open(os.path.join(os.environ["XDG_DATA_HOME"], "keyrings", name), "rb") as file:
            return file.read(9) == b"[keyring]"


def make_folders(folder: str) -> None:
    for name in ("XDG_DATA_HOME", "XDG_RUNTIME_DIR"):
        os.environ[name] = os.path.join(folder, name)
        os.mkdir(os.environ[name], 0o700)


def start_app(app: str, folder: str, action: str, when: str) -> dict:
    values = os.path.join(folder, "values.json")
    result = os.path.join(folder, "result.json")
    # Only a start that saves gets the values. One that reads has to find them,
    # and one that does nothing leaves no result.
    with open(values, "w", encoding="utf-8") as file:
        json.dump(dict.fromkeys(SESSION, "") if action == "read" else SESSION, file)
    if os.path.exists(result):
        os.remove(result)
    # The example takes arguments for files to open. A daemon that asks for a
    # password never answers.
    env = {**os.environ, "ACTION": action, "VALUES": values, "RESULT": result}
    code = subprocess.run([app], timeout=60, env=env).returncode
    if code != 0:
        sys.exit(f"{when}: the app ended with exit code {code}")
    with open(result, encoding="utf-8") as file:
        return json.load(file)


def run_unavailable(app: str, state: str, folder: str) -> None:
    keyring = None
    if state == "locked":
        keyring = Keyring(folder, "a password")
        keyring.stop()
        keyring.start()
    try:
        result = start_app(app, folder, "unavailable", "the start without a keyring")
    finally:
        if keyring:
            keyring.stop()
    store, plugin = UNAVAILABLE[state]
    error = f"OidcException, TokenFileException: {store}"
    expected = {
        "read": error,
        "save": error,
        "start": "done",
        "session": "storeUnavailable",
        "sign-in": error,
        "plugin read": f"PlatformException, {plugin}",
        "plugin save": f"PlatformException, {plugin}",
    }
    # D-Bus has its own text after that.
    result = {key: error if str(value).startswith(error) else value for key, value in result.items()}
    if result != expected:
        sys.exit(f"expected {json.dumps(expected)}, got {json.dumps(result)}")


def run_session(app: str, password: str, action: str, folder: str) -> None:
    def expect_session(action: str, when: str) -> None:
        stored = start_app(app, folder, action, when)
        if stored != SESSION:
            lost = [key for key in SESSION if stored.get(key) != SESSION[key]]
            sys.exit(f"{when}: {', '.join(lost)} lost")

    keyring = Keyring(folder, password)
    try:
        expect_session(action, "the start that saves the session")
        if action == "save-plaintext":
            expect_session("read", "the start that moves the session")
        keyring.restart()
        if keyring.is_text() != (not password):
            sys.exit("the keyring does not have the expected format")
        expect_session("read", "the start after a restart of the keyring")
    finally:
        keyring.stop()


def run_case(app: str, keyring: str, action: str) -> None:
    with tempfile.TemporaryDirectory() as folder:
        make_folders(folder)
        if action == "unavailable":
            run_unavailable(app, keyring, folder)
        else:
            run_session(app, keyring, action, folder)


PROMPTER = """<node><interface name="org.gnome.keyring.internal.Prompter">
<method name="BeginPrompting"><arg type="o" direction="in"/></method>
</interface></node>"""


def close_questions(bus) -> list[str]:
    """Takes the place of the program that asks the user. Returns the questions."""
    from gi.repository import Gio, GLib

    questions = []

    def close(connection, sender, path, interface, method, arguments, invocation) -> None:
        questions.append(method)
        invocation.return_dbus_error("com.example.Closed", "The test closes every question.")

    interface = Gio.DBusNodeInfo.new_for_xml(PROMPTER).interfaces[0]
    bus.register_object("/org/gnome/keyring/Prompter", interface, close, None, None)
    Gio.bus_own_name_on_connection(bus, "org.gnome.keyring.SystemPrompter", 0, None, None)
    threading.Thread(target=GLib.MainLoop().run, daemon=True).start()
    return questions


def run_on_own_bus() -> int:
    with tempfile.NamedTemporaryFile("w", suffix=".conf") as config:
        config.write(BUS)
        config.flush()
        command = ["dbus-run-session", f"--config-file={config.name}", "--", sys.executable]
        env = {**os.environ, "KEYRING_TEST_BUS": "1"}
        return subprocess.run([*command, *sys.argv], env=env).returncode


def run_command(kind: str, command: list[str], actions: dict) -> int:
    class Handler(socketserver.StreamRequestHandler):
        def handle(self) -> None:
            answer = actions[self.rfile.readline().decode().strip()]()
            self.wfile.write(b"ok\n" if answer is None else b"%d\n" % answer)

    with tempfile.TemporaryDirectory() as folder:
        control = os.path.join(folder, "control")
        with socketserver.UnixStreamServer(control, Handler) as server:
            threading.Thread(target=server.serve_forever, daemon=True).start()
            env = {
                **os.environ,
                "KEYRING_CONTROL": control,
                "KEYRING_KIND": kind,
                "G_DEBUG": "fatal-criticals",
            }
            try:
                return subprocess.run(command, env=env).returncode
            finally:
                server.shutdown()


def run_with_lookalike(command: list[str]) -> int:
    from keyring_lookalike import Lookalike

    return run_command("lookalike", command, Lookalike().actions())


def run_with_gnome(command: list[str]) -> int:
    with tempfile.TemporaryDirectory() as folder:
        make_folders(folder)
        keyring = Keyring(folder, "a password")
        questions = close_questions(keyring.bus)

        def start() -> None:
            keyring.start()
            keyring.unlock()

        actions = {
            "lock": lambda: keyring.lock(keyring.path),
            "lock-other": lambda: keyring.lock(keyring.other),
            "unlock": keyring.unlock,
            "stop": keyring.stop,
            "start": start,
            "no-default": lambda: keyring.make_default("/"),
            "other-default": lambda: keyring.make_other_default("a password"),
            "plain-default": lambda: keyring.make_other_default(""),
            "default": lambda: keyring.make_default(keyring.path),
            "questions": lambda: len(questions),
        }
        try:
            return run_command("gnome", command, actions)
        finally:
            if keyring.process.poll() is None:
                keyring.stop()


def main(app: str) -> int:
    failed = 0

    def run(name: str, keyring: str, action: str, *bus: str) -> None:
        nonlocal failed
        done = subprocess.run(
            ["dbus-run-session", *bus, "--", sys.executable, __file__, app, keyring, action],
            timeout=300,
        )
        print(f"{name}, {action}: {'ok' if done.returncode == 0 else 'FAILED'}", flush=True)
        failed += done.returncode != 0

    for password in ("", "a password"):
        for action in ("save", "save-plaintext"):
            run(f"keyring {'with' if password else 'without'} a password", password, action)
    with tempfile.NamedTemporaryFile("w", suffix=".conf") as config:
        config.write(BUS)
        config.flush()
        for state in UNAVAILABLE:
            run(f"keyring: {state}", state, "unavailable", f"--config-file={config.name}")
    return 1 if failed else 0


if __name__ == "__main__":
    runs = {"test": run_with_gnome, "lookalike": run_with_lookalike}
    if sys.argv[1] in runs and "KEYRING_TEST_BUS" in os.environ:
        sys.exit(runs[sys.argv[1]](sys.argv[2:]))
    elif sys.argv[1] in runs:
        sys.exit(run_on_own_bus())
    elif len(sys.argv) == 4:
        run_case(*sys.argv[1:])
    else:
        sys.exit(main(os.path.abspath(sys.argv[1])))
