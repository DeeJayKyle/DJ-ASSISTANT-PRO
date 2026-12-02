"""PyInstaller entry point for the bundled analysis worker."""
import os
import sys

from djworker.__main__ import main

if __name__ == "__main__":
    os.environ.setdefault("PYTHONIOENCODING", "utf-8")
    sys.exit(main())
