#!/usr/bin/env python3
"""Makes launchd restart a runner's LaunchAgent whenever it exits.

`svc.sh install` writes a plist without KeepAlive, so a runner that stops
itself (for example after a network failure) stays offline until someone
restarts it. Reload the agent after running this.

Usage: configure_launchagent.py <plist>
"""

import os
import plistlib
import shutil
import sys
import tempfile

with open(sys.argv[1], "rb") as f:
    agent = plistlib.load(f)
agent["KeepAlive"] = True
agent["ThrottleInterval"] = 30
# A new file renamed over the old one: a write that fails leaves the installed
# plist as it was.
fd, new = tempfile.mkstemp(dir=os.path.dirname(os.path.abspath(sys.argv[1])))
try:
    with os.fdopen(fd, "wb") as f:
        plistlib.dump(agent, f)
    shutil.copymode(sys.argv[1], new)
    os.replace(new, sys.argv[1])
finally:
    if os.path.exists(new):
        os.remove(new)
