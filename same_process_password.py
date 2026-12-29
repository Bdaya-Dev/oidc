"""Runs the app with a keyring that has a password.

python3 same_process_password.py <folder of keyring_restart.py> <app>
"""

import os
import subprocess
import sys
import tempfile

sys.path.insert(0, sys.argv[1])
from keyring_restart import Keyring

with tempfile.TemporaryDirectory() as folder:
    for name in ("XDG_DATA_HOME", "XDG_RUNTIME_DIR"):
        os.environ[name] = os.path.join(folder, name)
        os.mkdir(os.environ[name], 0o700)
    keyring = Keyring(folder, "a password")
    if keyring.is_text():
        sys.exit("the keyring is not encrypted")
    subprocess.run([sys.argv[2]], check=True, timeout=300)
    if keyring.process.poll() is not None:
        sys.exit("the daemon has ended meanwhile")
    keyring.stop()
