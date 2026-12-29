"""Checks that GNOME Keyring keeps a session.

    xvfb-run --auto-servernum /usr/bin/python3 tool/keyring_restart.py <app>

<app> is the example built with integration_test/keyring_restart_app.dart. It
saves a session and reads it back in the same process. Then the daemon is
restarted, and a new process reads the session.

A keyring without a password is a text file, and the daemon can't read a value
with a quote back from it. One with a password is encrypted and takes any value.
The daemon reads the file again after a restart, but also when a write has
changed the time of the file, in whole seconds.

Needs gnome-keyring, dbus and python3-gi.
"""

import json
import os
import subprocess
import sys
import tempfile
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


class Keyring:
    """A daemon whose default keyring has `password`."""

    def __init__(self, folder: str, password: str) -> None:
        from gi.repository import Gio, GLib

        self.variant = GLib.Variant
        self.bus = Gio.bus_get_sync(Gio.BusType.SESSION)
        self.folder = folder
        self.password = password.encode()
        self.start()
        label = {"org.freedesktop.Secret.Collection.Label": self.variant("s", "test")}
        self.path = self.call(
            INTERNAL, "CreateWithMasterPassword", "(a{sv}(oayays))", label, self.master()
        )[0]
        self.call(SECRET_SERVICE, "SetAlias", "(so)", "default", self.path)

    def call(self, interface, method, signature, *arguments, name=SERVICE, path=ROOT):
        reply = self.bus.call_sync(
            name, path, interface, method, self.variant(signature, arguments), None, 0, 20000, None
        )
        return reply.unpack()

    def master(self):
        plain = self.variant("s", "")
        session = self.call(SECRET_SERVICE, "OpenSession", "(sv)", "plain", plain)[1]
        return (session, b"", self.password, "text/plain")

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

    def restart(self) -> None:
        self.stop()
        self.start()
        self.call(
            INTERNAL, "UnlockWithMasterPassword", "(o(oayays))", self.path, self.master()
        )

    def is_text(self) -> bool:
        name = os.path.basename(self.path) + ".keyring"
        with open(os.path.join(os.environ["XDG_DATA_HOME"], "keyrings", name), "rb") as file:
            return file.read(9) == b"[keyring]"


def run_case(app: str, password: str, action: str) -> None:
    with tempfile.TemporaryDirectory() as folder:
        for name in ("XDG_DATA_HOME", "XDG_RUNTIME_DIR"):
            os.environ[name] = os.path.join(folder, name)
            os.mkdir(os.environ[name], 0o700)
        values = os.path.join(folder, "values.json")
        result = os.path.join(folder, "result.json")

        def start_app(action: str, when: str) -> None:
            # Only a start that saves gets the values. One that reads has to find
            # them, and one that does nothing leaves no result.
            with open(values, "w", encoding="utf-8") as file:
                json.dump(dict.fromkeys(SESSION, "") if action == "read" else SESSION, file)
            if os.path.exists(result):
                os.remove(result)
            # The example takes arguments for files to open. A daemon that asks
            # for a password never answers.
            env = {**os.environ, "ACTION": action, "VALUES": values, "RESULT": result}
            subprocess.run([app], check=True, timeout=60, env=env)
            with open(result, encoding="utf-8") as file:
                stored = json.load(file)
            if stored != SESSION:
                lost = [key for key in SESSION if stored.get(key) != SESSION[key]]
                sys.exit(f"{when}: {', '.join(lost)} lost")

        keyring = Keyring(folder, password)
        try:
            start_app(action, "the start that saves the session")
            if action == "save-plaintext":
                start_app("read", "the start that moves the session")
            keyring.restart()
            if keyring.is_text() != (not password):
                sys.exit("the keyring does not have the expected format")
            start_app("read", "the start after a restart of the keyring")
        finally:
            keyring.stop()


def main(app: str) -> int:
    failed = 0
    for password in ("", "a password"):
        for action in ("save", "save-plaintext"):
            done = subprocess.run(
                ["dbus-run-session", "--", sys.executable, __file__, app, password, action],
                timeout=300,
            )
            kind = "with" if password else "without"
            result = "ok" if done.returncode == 0 else "FAILED"
            print(f"keyring {kind} a password, {action}: {result}", flush=True)
            failed += done.returncode != 0
    return 1 if failed else 0


if __name__ == "__main__":
    if len(sys.argv) == 4:
        run_case(*sys.argv[1:])
    else:
        sys.exit(main(os.path.abspath(sys.argv[1])))
