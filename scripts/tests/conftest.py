"""Make scripts/*.py importable in tests (loose modules, no package)."""

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
