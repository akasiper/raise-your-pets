#!/usr/bin/env python3
"""Run species PSA grading + Most Wanted Discord leaderboard (Open Cloud DataStore)."""

import sys
from pathlib import Path

PYTHON_ROOT = Path(__file__).resolve().parent
if str(PYTHON_ROOT) not in sys.path:
    sys.path.insert(0, str(PYTHON_ROOT))

from agents.species_grading.controller import run

if __name__ == "__main__":
    run()
