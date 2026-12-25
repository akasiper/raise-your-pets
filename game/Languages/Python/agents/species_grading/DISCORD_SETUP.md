# Discord setup — Most Wanted Species (one webhook)

## What you create

1. One text channel, suggested name: **`#most-wanted`**
2. In that channel: **Integrations → Webhooks → New Webhook**
3. Copy the webhook URL
4. Put it in GitHub Actions / `.env` as **`PSA_BOT_DISCORD_WEBHOOK_URL`**

No Discord bot token. No second webhook. No channel ID required for this design.

## What the bot posts (visual)

### A) Leaderboard card (edited in place)

One standing teal embed “Most Wanted Species” with medals + habit stats. Each scheduled run **edits this same message** so the channel does not flood. Message id is saved in DataStore `SpeciesWanted` / `discord_board_meta`.

### B) Grade-shift alerts (new messages)

Only when a species **letter grade** changes (e.g. `C → B`): amber upgrade / slate downgrade embeds.

## Kickoff checklist

1. Create `#most-wanted` + webhook  
2. Set secret **`PSA_BOT_DISCORD_WEBHOOK_URL`**  
3. Set Roblox Open Cloud credentials (`ANCIENT_WORLDS_GLOBAL_API_KEY` secret, `RAISE_YOUR_PETS_ENV` + `RAISE_YOUR_PETS_UNIVERSE_ID` / `RAISE_YOUR_PETS_PLACE_ID`) for live DataStore  
4. Run `python run_species_grading.py` (or wire it on a schedule / CI cron)  
