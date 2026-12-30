"""A keyring service that answers as KWallet and KeePassXC do.

GNOME Keyring never does what they do:

- KWallet returns an empty secret from a locked wallet, without an error. If the
  user refuses to open it, it returns one path too, "/".
- KeePassXC finds nothing in a locked database, and a search asks for its
  password. It also asks before an app may use an entry, and before it stores or
  deletes one. If the user refuses that, the path of the new entry is "/".

Read in kwallet 6.20 and KeePassXC 2.7.9. It keeps nothing, and has one keyring.

It can also end while an app waits for the answer to a question.
"""

import threading
import time

from gi.repository import Gio, GLib

ROOT = "/org/freedesktop/secrets"
KEYRING = f"{ROOT}/collection/one"
PROMPT = "org.freedesktop.Secret.Prompt"


class Lookalike:
    def __init__(self) -> None:
        self.entries: dict[str, dict] = {}
        self.prompts: dict[str, tuple] = {}
        self.count = self.questions = 0
        self.locked = False
        self.accepts = False
        self.is_keepassxc = False
        self.has_access = True
        self.start()

    def start(self) -> None:
        """Every start is another program for the bus, so it needs its own connection."""
        self.ending = ""
        self.prompts.clear()
        flags = Gio.DBusConnectionFlags
        self.bus = Gio.DBusConnection.new_for_address_sync(
            Gio.dbus_address_get_for_bus_sync(Gio.BusType.SESSION),
            flags.AUTHENTICATION_CLIENT | flags.MESSAGE_BUS_CONNECTION,
        )
        self.bus.add_filter(self.on_message)
        self.tell_bus("RequestName", GLib.Variant("(su)", ("org.freedesktop.secrets", 0)))

    def tell_bus(self, method: str, arguments) -> None:
        bus = "org.freedesktop.DBus"
        self.bus.call_sync(bus, "/", bus, method, arguments, None, 0, 5000, None)

    def stop(self) -> None:
        if not self.bus.is_closed():
            self.bus.flush_sync()
            self.bus.close_sync()

    def restart(self) -> None:
        self.stop()
        self.start()

    def leave(self) -> None:
        self.tell_bus("ReleaseName", GLib.Variant("(s)", ("org.freedesktop.secrets",)))

    def set(self, **values) -> None:
        vars(self).update(values)

    def actions(self) -> dict:
        return {
            "lock": lambda: self.set(locked=True),
            "unlock": lambda: self.set(locked=False),
            "accept": lambda: self.set(accepts=True),
            "refuse": lambda: self.set(accepts=False),
            "kwallet": lambda: self.set(is_keepassxc=False, has_access=True),
            "keepassxc": lambda: self.set(is_keepassxc=True, has_access=False),
            "questions": lambda: self.questions,
            "restart": self.restart,
            "stop-soon": lambda: self.later(0.5, self.stop),
            # The ways in which it ends at the next question.
            "end-before": lambda: self.set(ending="before"),
            "end-during": lambda: self.set(ending="during"),
            "answer-late": lambda: self.set(ending="late"),
        }

    def on_message(self, connection, message, incoming):
        is_call = message.get_message_type() == Gio.DBusMessageType.METHOD_CALL
        if not incoming or not is_call or not message.get_path().startswith(ROOT):
            return message
        body = message.get_body()
        arguments = body.unpack() if body else ()
        method = getattr(self, message.get_member(), None)
        path = message.get_path()
        answer = method(path, *arguments) if method else None
        if answer is None:
            reply = Gio.DBusMessage.new_method_error_literal(
                message, "org.freedesktop.DBus.Error.NotSupported", "It does not know that."
            )
        else:
            reply = Gio.DBusMessage.new_method_reply(message)
            reply.set_body(GLib.Variant(*answer))
        connection.send_message(reply, Gio.DBusSendMessageFlags.NONE)
        # Not in this thread, which is the one that sends and receives.
        if self.ending == "before" and self.prompts:
            self.later(0, self.stop)
        elif message.get_member() == "Prompt" and self.ending == "during":
            self.later(0.2, self.stop)
        elif message.get_member() == "Prompt" and self.ending == "late":
            self.later(0, self.leave)
            self.later(0.5, lambda: self.ask(message.get_sender(), path))
        elif message.get_member() == "Prompt":
            self.ask(message.get_sender(), path)
        return None

    @staticmethod
    def later(seconds: float, act) -> None:
        timer = threading.Timer(seconds, act)
        timer.daemon = True
        timer.start()

    def new_path(self, kind: str) -> str:
        self.count += 1
        return f"{ROOT}/{kind}/{self.count}"

    def ask(self, sender: str, path: str) -> None:
        kind, refused, act = self.prompts.pop(path)
        self.questions += 1
        result = act() if self.accepts else refused
        completed = GLib.Variant("(bv)", (not self.accepts, GLib.Variant(kind, result)))
        self.bus.emit_signal(sender, path, PROMPT, "Completed", completed)

    def is_locked(self, path: str) -> bool:
        return self.locked or (path != KEYRING and not self.has_access)

    def secret(self, path: str, session: str) -> tuple:
        # As KWallet does it. KeePassXC would report an error.
        value = b"" if self.is_locked(path) else self.entries[path]["secret"]
        return (session, b"", value, "text/plain")

    # The methods of the service, the keyring, an entry and a question.

    def GetAll(self, path, interface):
        values = {"Locked": GLib.Variant("b", self.is_locked(path))}
        if path in self.entries:
            entry = self.entries[path]
            values["Label"] = GLib.Variant("s", entry["label"])
            values["Attributes"] = GLib.Variant("a{ss}", entry["attributes"])
            values["Created"] = values["Modified"] = GLib.Variant("t", entry["modified"])
        elif path == KEYRING:
            values["Label"] = GLib.Variant("s", "one")
        else:
            values = {"Collections": GLib.Variant("ao", [KEYRING])}
        return "(a{sv})", (values,)

    def OpenSession(self, path, algorithm, _):
        if algorithm == "plain":
            return "(vo)", (GLib.Variant("s", ""), self.new_path("session"))

    def ReadAlias(self, path, name):
        return "(o)", (KEYRING if name == "default" else "/",)

    def SearchItems(self, path, attributes):
        if self.locked and self.is_keepassxc:
            self.questions += 1
            if not self.accepts:
                return "(aoao)", ([], [])
            self.locked = False
        found = [
            path
            for path, entry in self.entries.items()
            if attributes.items() <= entry["attributes"].items()
        ]
        # They are in the same place, so all or none of them are locked.
        return "(aoao)", ([], found) if found and self.is_locked(found[0]) else (found, [])

    def Unlock(self, path, objects):
        if not any(map(self.is_locked, objects)):
            return "(aoo)", (objects, "/")

        def unlock():
            self.locked = False
            self.has_access = self.has_access or objects != [KEYRING]
            return objects

        prompt = self.new_path("prompt")
        self.prompts[prompt] = ("ao", ["/"], unlock)
        return "(aoo)", ([], prompt)

    def Prompt(self, path, window):
        return "()", ()

    def GetSecret(self, path, session):
        return "((oayays))", (self.secret(path, session),)

    def SetSecret(self, path, secret):
        self.entries[path].update(secret=bytes(secret[2]), modified=int(time.time()))
        return "()", ()

    def Delete(self, path):
        def delete():
            del self.entries[path]
            return ""

        if not self.is_keepassxc:
            delete()
            return "(o)", ("/",)
        prompt = self.new_path("prompt")
        self.prompts[prompt] = ("s", "", delete)
        return "(o)", (prompt,)

    def CreateItem(self, path, properties, secret, replace):
        attributes = properties["org.freedesktop.Secret.Item.Attributes"]
        same = [p for p, entry in self.entries.items() if entry["attributes"] == attributes]
        entry = {
            "attributes": attributes,
            "label": properties["org.freedesktop.Secret.Item.Label"],
            "secret": bytes(secret[2]),
            "modified": int(time.time()),
        }

        def create():
            path = same[0] if same and replace else self.new_path("item")
            self.entries[path] = entry
            # Without another question.
            self.has_access = True
            return path

        if not self.is_keepassxc:
            return "(oo)", (create(), "/")
        prompt = self.new_path("prompt")
        self.prompts[prompt] = ("o", "/", create)
        return "(oo)", ("/", prompt)
