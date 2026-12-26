"""Test isolation for rail: tests use temp roots, never the owner's real state.

Tool modules build state, cache, config and vault paths from `Path.home()` when they are
imported. Every test module imports this module first, so those paths resolve inside a
temporary HOME. Ambient overrides that point at real state are removed.
"""

import atexit
import os
import shutil
import tempfile

HOME = tempfile.mkdtemp(prefix="sjel-rail-test-home-")
os.environ["HOME"] = HOME
for name in (
    "SJEL_VAULT",
    "XDG_STATE_HOME",
    "XDG_CACHE_HOME",
    "XDG_CONFIG_HOME",
    "SJEL_RAIL_STATE_DIR",
):
    os.environ.pop(name, None)
atexit.register(shutil.rmtree, HOME, ignore_errors=True)
