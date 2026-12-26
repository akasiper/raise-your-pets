# Discord setup — Most Wanted Species (one webhook)

Raise Your Pets owns PSA shifting, grading changes, and the Most Wanted Discord board.

## What you create

1. One text channel, suggested name: **`#most-wanted`** (same channel as before)
2. In that channel: **Integrations → Webhooks → New Webhook**
3. Copy the webhook URL
4. Put it in GitHub Actions as **`PSA_BOT_WEBHOOK_URL`**
5. Local/dev `.env` may use `PSA_BOT_WEBHOOK_URL` or the older name `PSA_BOT_DISCORD_WEBHOOK_URL`

No Discord bot token. No second webhook. No channel ID required for this design.

## What the bot posts (visual)

### A) Leaderboard card (edited in place)

One standing teal embed “Most Wanted Species” with medals + habit stats. Each scheduled run **edits this same message** so the channel does not flood. Message id is saved in DataStore `SpeciesWanted` / `discord_board_meta` when Open Cloud is available.

### B) Grade-shift alerts (new messages)

Only when a species **letter grade** changes (e.g. `C → B`): amber upgrade / slate downgrade embeds.

## Kickoff checklist

1. Create `#most-wanted` + webhook  
2. Set GitHub secret **`PSA_BOT_WEBHOOK_URL`** on **raise-your-pets**  
3. Set Roblox Open Cloud credentials (`GLOBAL_API_KEY`, plus `GAME_UNIVERSE_ID_1` / `GAME_PLACE_ID_1`) for live DataStore. Fallbacks remain for older API key and ID names if those env vars exist. Until those exist, CI still posts the Discord board from synthetic grading.  
4. Run `python run_species_grading.py` or `python run_species_wanted_e2e.py --top 5` (CI cron / workflow_dispatch also posts)
