"""Writes a value in one process, reads it in the next, many times, and reports lost values.

`cases.py <system> <results.jsonl>` runs every case, each in a D-Bus session, a
data directory and a keyring of its own. Exits with 1 if a value was lost.
"""

import base64
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time

SIZES = (120, 2048, 8192)
SERVICE = "org.freedesktop.secrets"
ROOT = "/org/freedesktop/secrets"
INTERNAL = "org.gnome.keyring.InternalUnsupportedGuiltRiddenInterface"
HERE = os.path.dirname(os.path.abspath(__file__))


def cases(system):
    daemons = {"system": shutil.which("gnome-keyring-daemon")}
    for name in ("released", "escaped"):
        if os.path.exists(f"/opt/keyring/{name}"):
            daemons[name] = f"/opt/keyring/{name}"

    def case(client, plugin, keyring, kind, pace, busy, count, daemon="system"):
        return dict(
            system=system, client=client, plugin=plugin, keyring=keyring, kind=kind,
            pace=pace, busy=busy, count=count, daemon=daemon, daemon_path=daemons[daemon],
        )

    # Without Flutter, as many as possible.
    for plugin in ("3.0.3", "4.0.0-beta.1"):
        for busy in (False, True):
            yield case("native", plugin, "password", "token", "fast", busy, 200)
        yield case("native", plugin, "password", "token", "slow", True, 5)
        yield case("native", plugin, "blank", "token", "slow", False, 5)
        yield case("native", plugin, "blank", "token", "fast", True, 50)
    yield case("native", "3.0.3", "blank", "plain", "slow", False, 5)
    yield case("native", "3.0.3", "blank", "plain", "fast", True, 50)
    yield case("native", "3.0.3-base64", "blank", "token", "slow", False, 5)
    yield case("native", "3.0.3-base64", "blank", "token", "fast", True, 50)

    # The plugin in a release build.
    for busy in (False, True):
        yield case("app", "3.0.3", "password", "token", "slow", busy, 12)
    yield case("app", "4.0.0-beta.1", "password", "token", "slow", True, 12)
    yield case("app", "3.0.3", "blank", "token", "slow", False, 4)
    yield case("app", "4.0.0-beta.1", "blank", "token", "slow", False, 4)
    yield case("app", "3.0.3", "blank", "plain", "slow", False, 4)
    yield case("app", "3.0.3", "blank", "token-base64", "slow", False, 4)

    # The store: `starts` lists the build and the mode of each start.
    def store(keyring, starts, daemon="system"):
        return dict(
            system=system, client="store", keyring=keyring, starts=starts, kind="token",
            count=2, daemon=daemon, daemon_path=daemons[daemon],
        )

    update = [("old", "default")] + [("new", "default")] * 3
    yield store("password", update)
    yield store("blank", update)
    yield store("blank", [("old", "secure")] * 3)
    yield store("blank", [("old", "secure")] + [("new", "default")] * 2)

    # The same daemon source as released, and with its file format repaired.
    for daemon in ("released", "escaped"):
        if daemon in daemons:
            yield case("native", "3.0.3", "blank", "token", "slow", False, 5, daemon)
            yield case("native", "3.0.3", "blank", "token", "fast", True, 50, daemon)
            yield case("app", "3.0.3", "blank", "token", "slow", False, 4, daemon)
            yield store("blank", update, daemon)


def make_value(kind, size, seed):
    text = ""
    block = 0
    while len(text) < size:
        digest = hashlib.sha256(f"{seed}/{block}".encode()).digest()
        text += base64.urlsafe_b64encode(digest).decode().rstrip("=")
        block += 1
    if kind == "plain":
        return text[:size]
    token = {"access_token": "", "token_type": "Bearer", "expires_in": 300}
    if size > 500:
        token.update(
            scope="openid profile offline_access",
            refresh_token=hashlib.sha256(seed.encode()).hexdigest(),
            expiresInReferenceDate="2026-12-29T09:00:00.000Z",
        )
    room = size - len(json.dumps(token, separators=(",", ":")))
    token["access_token"] = text[:room]
    value = json.dumps(token, separators=(",", ":"))
    if kind == "token-base64":
        return base64.b64encode(value.encode()).decode()
    return value


def compare(found, value):
    if found is None:
        return "missing"
    if found == "":
        return "empty"
    return "ok" if found == value else "different"


class Keyring:
    """A daemon with one keyring, which is the default one."""

    def __init__(self, case, folder):
        from gi.repository import Gio, GLib

        self.GLib = GLib
        self.case = case
        self.password = b"" if case["keyring"] == "blank" else b"a password"
        self.log = open(os.path.join(folder, "daemon.log"), "ab")
        self.control = os.path.join(folder, "control")
        os.mkdir(self.control, 0o700)
        self.bus = Gio.bus_get_sync(Gio.BusType.SESSION)
        self.process = None
        self.start()
        label = {"org.freedesktop.Secret.Collection.Label": GLib.Variant("s", "probe")}
        self.path = self.call(
            INTERNAL, "CreateWithMasterPassword", "(a{sv}(oayays))", (label, self.master())
        )[0]
        self.call(
            "org.freedesktop.Secret.Service", "SetAlias", "(so)", ("default", self.path)
        )

    def call(self, interface, method, signature, arguments, name=SERVICE, path=ROOT):
        reply = self.bus.call_sync(
            name, path, interface, method, self.GLib.Variant(signature, arguments),
            None, 0, 20000, None,
        )
        return reply.unpack()

    def master(self):
        session = self.call(
            "org.freedesktop.Secret.Service", "OpenSession", "(sv)",
            ("plain", self.GLib.Variant("s", "")),
        )[1]
        return (session, b"", self.password, "text/plain")

    def owned(self):
        return self.call(
            "org.freedesktop.DBus", "NameHasOwner", "(s)", (SERVICE,),
            "org.freedesktop.DBus", "/org/freedesktop/DBus",
        )[0]

    def wait(self, owned):
        end = time.monotonic() + 20
        while self.owned() != owned:
            if time.monotonic() > end:
                raise RuntimeError(f"the keyring's name is not in the state owned={owned}")
            time.sleep(0.05)

    def start(self):
        self.process = subprocess.Popen(
            [
                self.case["daemon_path"], "--foreground", "--components=secrets",
                f"--control-directory={self.control}",
            ],
            stdin=subprocess.DEVNULL, stdout=self.log, stderr=self.log,
        )
        self.wait(True)

    def stop(self):
        self.process.terminate()
        self.process.wait(20)
        self.wait(False)

    def restart(self):
        self.stop()
        self.start()
        self.call(
            INTERNAL, "UnlockWithMasterPassword", "(o(oayays))", (self.path, self.master())
        )


def file_state(account):
    """How the daemon saved the keyring. The values are made up, so they may be read."""
    folder = os.path.join(os.environ["XDG_DATA_HOME"], "keyrings")
    state = {}
    for name in sorted(os.listdir(folder)):
        if not name.endswith(".keyring"):
            continue
        with open(os.path.join(folder, name), "rb") as file:
            data = file.read()
        text = data.startswith(b"[keyring]")
        state[name] = {"format": "text" if text else "encrypted"}
        if text:
            secrets = [line for line in data.splitlines() if line.startswith(b"secret=")]
            state[name]["items"] = data.count(b"value=" + account.encode())
            state[name]["secrets"] = len(secrets)
            state[name]["with_backslash_quote"] = sum(b'\\"' in line for line in secrets)
            state[name]["start"] = [line[:40].decode() for line in secrets]
    return state


TIME_LIMIT = 25


def limited(command, **options):
    """Runs a client. A client that waits for a password prompt never ends, so it is stopped."""
    try:
        return subprocess.run(
            command, capture_output=True, check=False, timeout=TIME_LIMIT, **options
        )
    except subprocess.TimeoutExpired as error:
        return subprocess.CompletedProcess(
            command, 124, error.stdout or b"", (error.stderr or b"") + b"stopped: no end"
        )


def snapshot(keyring):
    """The state of the daemon and its files after something odd."""
    folder = os.path.join(os.environ["XDG_DATA_HOME"], "keyrings")
    state = {"daemon_exit_code": keyring.process.poll(), "files": {}}
    for name in sorted(os.listdir(folder)):
        with open(os.path.join(folder, name), "rb") as file:
            state["files"][name] = file.read()[:300].decode(errors="replace")
    for name in ("Collections",):
        try:
            state[name] = keyring.call(
                "org.freedesktop.DBus.Properties", "Get", "(ss)",
                ("org.freedesktop.Secret.Service", name),
            )
        except Exception as error:  # the state itself is the finding
            state[name] = str(error)[:200]
    try:
        state["default"] = keyring.call(
            "org.freedesktop.Secret.Service", "ReadAlias", "(s)", ("default",)
        )
    except Exception as error:
        state["default"] = str(error)[:200]
    return state


class Busy:
    """Another program that keeps writing and reading an entry of its own."""

    def __init__(self):
        self.rounds = 0
        self.wrong = 0
        self.errors = []
        self.running = True
        self.thread = threading.Thread(target=self.run)
        self.thread.start()

    def run(self):
        while self.running:
            value = f"other-{self.rounds}"
            stored = limited(
                ["secret-tool", "store", "--label=other", "other", "entry"], input=value.encode()
            )
            if stored.returncode and len(self.errors) < 5:
                self.errors.append(stored.stderr.decode(errors="replace")[:200])
            found = limited(["secret-tool", "lookup", "other", "entry"])
            self.rounds += 1
            self.wrong += found.stdout.decode() != value

    def stop(self):
        self.running = False
        self.thread.join()


class Native:
    account = "com.example.native_probe.secureStorage"

    def __init__(self, case, folder):
        self.binary = os.path.join(HERE, "bin", f"native-{case['plugin']}")

    def run(self, *arguments):
        done = limited([self.binary, *arguments])
        if done.returncode:
            return None, f"{done.returncode}: {done.stderr.decode(errors='replace')[:200]}"
        return done.stdout.decode(), None

    def write(self, key, value, path):
        found, error = self.run("write", key, path)
        return {"error": error} if error else {"now": {"same": "ok"}.get(found, found)}

    def read(self, key, value):
        found, error = self.run("read", key)
        return "error" if error else compare(found, value), error


def run_app(folder, binary, *arguments):
    result = os.path.join(folder, "result.json")
    if os.path.exists(result):
        os.remove(result)
    done = limited([binary, *arguments, result])
    if done.returncode == 124:
        return {"error": "stopped: no end", "value": None}
    if not os.path.exists(result):
        raise RuntimeError(
            f"no result from {binary}, exit code {done.returncode}: {done.stderr.decode()[-500:]}"
        )
    with open(result, encoding="utf-8") as file:
        return json.load(file)


class App:
    account = "com.example.plugin_probe.secureStorage"

    def __init__(self, case, folder):
        self.folder = folder
        self.binary = os.path.join(
            HERE, "bundles", f"plugin-{case['plugin']}", "plugin_probe"
        )

    def write(self, key, value, path):
        result = run_app(self.folder, self.binary, "write", key, path)
        if "error" in result:
            return {"error": result["error"][:200]}
        return {name: compare(result[name], value) for name in ("now", "later")}

    def read(self, key, value):
        result = run_app(self.folder, self.binary, "read", key)
        if "error" in result:
            return "error", result["error"][:200]
        return compare(result["value"], value), None


def independent(account, key, value):
    """What secret-tool finds, a client that isn't the plugin."""
    done = limited(["secret-tool", "lookup", "account", account])
    if done.returncode == 124:
        return "stopped: no end"
    text = done.stdout.decode()
    if done.returncode:
        return "no entry"
    if not text:
        return "entry is empty"
    if not text.startswith("{"):
        text = base64.b64decode(text).decode()
    try:
        return compare(json.loads(text).get(key), value)
    except ValueError:
        return "not JSON"


def run_case(case, out):
    folder = tempfile.mkdtemp(prefix="probe-")
    os.environ["XDG_DATA_HOME"] = os.path.join(folder, "data")
    os.environ["XDG_RUNTIME_DIR"] = os.path.join(folder, "runtime")
    os.mkdir(os.environ["XDG_DATA_HOME"], 0o700)
    os.mkdir(os.environ["XDG_RUNTIME_DIR"], 0o700)
    description = {k: v for k, v in case.items() if k not in ("daemon_path", "count")}

    def report(**fields):
        out.write(json.dumps({**description, **fields}) + "\n")
        out.flush()

    if case["client"] == "store":
        return run_store(case, folder, report)

    keyring = Keyring(case, folder)
    client = (Native if case["client"] == "native" else App)(case, folder)
    busy = Busy() if case["busy"] else None
    slow = case["pace"] == "slow"
    counts = dict(runs=0, lost=0, write_errors=0, lost_in_same_run=0, odd=0)
    path = os.path.join(folder, "value")

    def once(size, index, after=None):
        value = make_value(case["kind"], size, f"{size}/{index}")
        with open(path, "w", encoding="utf-8") as file:
            file.write(value)
        if slow:
            time.sleep(1.1)
        written = client.write("oidc.token", value, path)
        if slow:
            time.sleep(1.1)
        if after:
            after()
        found, error = client.read("oidc.token", value)
        tool = independent(client.account, "oidc.token", value)
        counts["runs"] += 1
        counts["write_errors"] += "error" in written
        same_run = [written[name] for name in ("now", "later") if name in written]
        counts["lost_in_same_run"] += any(state != "ok" for state in same_run)
        lost = found != "ok"
        counts["lost"] += lost
        if ("error" in written or error or "stopped" in tool) and counts["odd"] < 5:
            counts["odd"] += 1
            report(event="odd", size=size, index=index, written=written, read=error, tool=tool, state=snapshot(keyring))
        report(
            event="run", size=size, index=index, written=written, next_start=found,
            read_error=error, secret_tool=tool, lost=lost,
            keyring_restarted=after is not None,
        )

    try:
        for index in range(case["count"]):
            for size in SIZES:
                once(size, index)
            if counts["odd"] >= 5:
                break
        if busy:
            busy.stop()
        before_restart = dict(counts)
        state = file_state(client.account)
        once(SIZES[1], "restart", after=keyring.restart)
    finally:
        if busy:
            busy.stop()
        keyring.stop()
    with open(os.path.join(folder, "daemon.log"), "rb") as file:
        log = file.read().decode(errors="replace").splitlines()
    report(
        event="case", **before_restart, lost_after_keyring_restart=counts["lost"] - before_restart["lost"],
        other_program=busy and {"rounds": busy.rounds, "wrong": busy.wrong, "errors": busy.errors},
        file=state, daemon_log=sorted(set(log))[:10],
    )


def run_store(case, folder, report):
    """The app is started once for each entry of `starts`. The first one stores the token."""
    counts = dict(runs=0, lost=0)
    keyring = Keyring(case, folder)
    try:
        for index in range(case["count"]):
            for size in SIZES:
                # A new user: no data of the app from the round before.
                shutil.rmtree(
                    os.path.join(os.environ["XDG_DATA_HOME"], "com.example.store_probe"),
                    ignore_errors=True,
                )
                limited(
                    ["secret-tool", "clear", "account", "com.example.store_probe.secureStorage"]
                )
                value = make_value(case["kind"], size, f"{size}/{index}")
                path = os.path.join(folder, "value")
                with open(path, "w", encoding="utf-8") as file:
                    file.write(value)
                found = []
                plaintext = []
                for number, (build, mode) in enumerate(case["starts"]):
                    time.sleep(1.1)
                    binary = os.path.join(HERE, "bundles", f"store-{build}", "store_probe")
                    action = ["get", mode] if number else ["set", mode, path]
                    result = run_app(folder, binary, *action)
                    found.append(
                        "error: " + result["error"][:200]
                        if "error" in result
                        else compare(result["value"], value)
                    )
                    plaintext.append(has_plaintext(value))
                lost = found[-1] != "ok"
                counts["runs"] += 1
                counts["lost"] += lost
                report(
                    event="run", size=size, index=index, each_start=found,
                    token_in_plaintext_after_each_start=plaintext, lost=lost,
                )
        state = file_state("com.example.store_probe.secureStorage")
    finally:
        keyring.stop()
    report(event="case", **counts, file=state)


def has_plaintext(value):
    folder = os.path.join(os.environ["XDG_DATA_HOME"], "com.example.store_probe")
    part = json.loads(value)["access_token"].encode()
    for parent, _, names in os.walk(folder):
        for name in names:
            with open(os.path.join(parent, name), "rb") as file:
                if part in file.read():
                    return True
    return False


def versions(system):
    if system == "arch":
        command = ["pacman", "-Q", "gnome-keyring", "libsecret", "glib2"]
    else:
        command = [
            "dpkg-query", "-W", "-f", "${Package} ${Version}\n",
            "gnome-keyring", "libsecret-1-0", "libglib2.0-0t64",
        ]
    output = subprocess.run(command, capture_output=True, check=True, text=True).stdout
    return dict(line.split(" ", 1) for line in output.splitlines())


def main(system, path):
    failed = False
    with open(path, "w", encoding="utf-8") as out:
        out.write(json.dumps({"event": "versions", "system": system, **versions(system)}) + "\n")
    ordered = list(cases(system))
    if system == "arch":
        ordered.sort(key=lambda case: case["keyring"] != "blank")
    for case in ordered:
        started = time.monotonic()
        done = subprocess.run(
            ["dbus-run-session", "--", sys.executable, __file__, "--case", json.dumps(case), path],
            check=False, timeout=900,
        )
        if done.returncode:
            failed = True
            with open(path, "a", encoding="utf-8") as out:
                broken = {"event": "broken case", "exit_code": done.returncode, **case}
                out.write(json.dumps(broken) + "\n")
        print(f"{time.monotonic() - started:.0f}s {json.dumps(case)}", flush=True)

    with open(path, encoding="utf-8") as file:
        records = [json.loads(line) for line in file]
    lost = 0
    table = ["| Client | Plugin | Keyring | Daemon | Value | Pace | Other program | Runs | Lost | Lost after keyring restart |", "|" + "---|" * 10]
    for record in records:
        if record["event"] != "case":
            continue
        lost += record["lost"] + record.get("lost_after_keyring_restart", 0)
        plugin = record.get("plugin") or " > ".join("/".join(start) for start in record["starts"])
        table.append(
            f"| {record['client']} | {plugin} | {record['keyring']} | {record['daemon']} "
            f"| {record['kind']} | {record.get('pace', '')} | {bool(record.get('other_program'))} "
            f"| {record['runs']} | {record['lost']} | {record.get('lost_after_keyring_restart', '')} |"
        )
    text = "\n".join(table)
    print(text)
    if summary := os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(summary, "a", encoding="utf-8") as file:
            file.write(text + "\n")
    print(f"lost values: {lost}")
    return 1 if lost or failed else 0


if __name__ == "__main__":
    if sys.argv[1] == "--case":
        with open(sys.argv[3], "a", encoding="utf-8") as results:
            run_case(json.loads(sys.argv[2]), results)
    else:
        sys.exit(main(*sys.argv[1:]))
