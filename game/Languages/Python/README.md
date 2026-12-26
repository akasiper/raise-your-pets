Python in this repo is **Open Cloud + ops**, not a compiler.

Roblox Open Cloud is driven from Python (`rblx-open-cloud`) and GitHub Actions.
`.github/workflows/raise-your-pets.yml` reads GitHub secrets and exports them as env vars.

## Secrets

| Secret name | Purpose |
| --- | --- |
| `GLOBAL_API_KEY` | Open Cloud API key (preferred) |
| `ANCIENT_WORLDS_GLOBAL_API_KEY` | Fallback API key name if still present |
| `RAISE_YOUR_PETS_GLOBAL_API_KEY` | Fallback API key name if still present |
| `ROBLOX_API_KEY` | Fallback API key / place publish |
| `PSA_BOT_WEBHOOK_URL` | Most Wanted Discord webhook (local/dev fallback: `PSA_BOT_DISCORD_WEBHOOK_URL`) |

## Repository variables

| Variable | Purpose |
| --- | --- |
| `GAME_UNIVERSE_ID_1` | Universe ID (preferred) |
| `GAME_PLACE_ID_1` | Place ID (preferred) |
| `RAISE_YOUR_PETS_UNIVERSE_ID` | Fallback universe ID |
| `RAISE_YOUR_PETS_PLACE_ID` | Fallback place ID |

```bash
python -m pip install -r game/Languages/Python/requirements.txt
python game/Languages/Python/run_opencloud_bridge.py
python game/Languages/Python/run_species_grading.py
```
