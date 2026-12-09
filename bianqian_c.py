#!/usr/bin/env python3
"""Canonical C-line entrypoint for the Hammerspoon annotation overlay.

The implementation lives in :mod:`overlay_bridge` so older development
commands keep working. Hammerspoon and documentation use this stable name.
"""

import sys

from overlay_bridge import main


if __name__ == "__main__":
    sys.exit(main())
