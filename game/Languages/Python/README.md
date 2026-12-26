Python in this repo is **Open Cloud + ops**, not a compiler.

Roblox Open Cloud is driven from Python (`rblx-open-cloud`) and GitHub Actions.
`.github/workflows/raise-your-pets.yml` reads GitHub secrets and exports them as env vars.

## Secrets (legacy names may stay)

| Secret name | Purpose |
| --- | --- |
| `ANCIENT_WORLDS_GLOBAL_API_KEY` | Open Cloud API key (legacy name kept) |
| `RAISE_YOUR_PETS_GLOBAL_API_KEY` | Optional new API key name |
| `ROBLOX_API_KEY` | Place publish |
| `PSA_BOT_WEBHOOK_URL` | Most Wanted Discord webhook (local/dev fallback: `PSA_BOT_DISCORD_WEBHOOK_URL`) |

## Repository variables

| Variable | Purpose |
| --- | --- |
| `RAISE_YOUR_PETS_UNIVERSE_ID` | Universe ID |
| `RAISE_YOUR_PETS_PLACE_ID` | Place ID |

```bash
python -m pip install -r game/Languages/Python/requirements.txt
python game/Languages/Python/run_opencloud_bridge.py
python game/Languages/Python/run_species_grading.py
```
