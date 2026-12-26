import os
import sys
import unittest
from pathlib import Path

PYTHON_ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(PYTHON_ROOT))

os.environ["OPENCLOUD_ALLOW_DRY_RUN"] = "true"
os.environ.pop("GLOBAL_API_KEY", None)
os.environ.pop("ANCIENT_WORLDS_GLOBAL_API_KEY", None)
os.environ.pop("RAISE_YOUR_PETS_GLOBAL_API_KEY", None)
os.environ.pop("ROBLOX_API_KEY", None)
os.environ.pop("ROBLOX_UNIVERSE_ID", None)
os.environ.pop("GAME_UNIVERSE_ID_1", None)
os.environ.pop("GAME_PLACE_ID_1", None)
os.environ.pop("RAISE_YOUR_PETS_UNIVERSE_ID", None)
os.environ.pop("RAISE_YOUR_PETS_PLACE_ID", None)


class BridgeDryRunTests(unittest.TestCase):
    def test_dry_run_snapshot(self):
        from opencloud.bridge import run

        snapshot = run()
        self.assertEqual(snapshot.mode, "dry-run")
        self.assertTrue(snapshot.generated_at)


if __name__ == "__main__":
    unittest.main()
