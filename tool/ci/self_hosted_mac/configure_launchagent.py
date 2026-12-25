#!/usr/bin/env python3
"""Makes launchd restart a runner's LaunchAgent whenever it exits.

`svc.sh install` writes a plist without KeepAlive, so a runner that stops
itself (for example after a network failure) stays offline until someone
restarts it. Reload the agent after running this.

Usage: configure_launchagent.py <plist>
"""

import plistlib
import sys

with open(sys.argv[1], "rb") as f:
    agent = plistlib.load(f)
agent["KeepAlive"] = True
agent["ThrottleInterval"] = 30
with open(sys.argv[1], "wb") as f:
    plistlib.dump(agent, f)
