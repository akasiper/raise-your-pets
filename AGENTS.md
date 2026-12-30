# Agent rules: Raise Your Pets

## Scope

This repo is one Roblox experience: **Raise Your Pets**. There is one Rojo project (`game/output/default.project.json`). Do not add closed/open/uat/prod splits unless tooling later requires it.

The Lens Renderer is installed but switched off (see below). Other Playground features stay out of this repo unless a file is required by animal events.

## Lens Renderer

An unchanged copy of the Experiences Playground's Lens Renderer: Lumina's planet, drawn full screen, with the player's movement predicted on their machine.

- Switch: `ENABLED` in `ReplicatedStorage/Shared/Constants/LensConfig.luau`, `false` by default. While it is off, no lens code runs and nothing is sent to Lumina. While it is on, it takes over the screen and the controls. Every game server has its own planet since Lumina Engine v0.2.2. Lumina gives this game no ship, cube or ball, and the predictor follows that.
- Before turning it on for players: the experience must allow the Mesh / Image APIs (Experience Settings, Security). Without them the world loads and movement works, but no picture is shown and `EditableImage is not accessible` is logged every frame. Test in Studio again after changing that setting.
- Copied files: the list in `scripts/sync-lens-renderer.sh`. Never edit them here. Change them in the Playground, then run `bash scripts/sync-lens-renderer.sh <playground checkout> [ref]`, which also compiles. `--check` only reports differences. `scripts/lens-renderer.commit` names the copied Playground commit.
- Owned by this game: `Constants/LensConfig`, `Constants/ExperienceHosts`, `Constants/Environment`, `Network/GamePackets`, `Partner/Epi`, `Services/LensRenderer.service.server` and `Controllers/LensRenderer.controller.client`. If an update makes a copied file use something new from one of these, add it there.
- `LensStreamRelay` and `PlanetSeed` are disabled in the place by their `.meta.json` files in `game/output`; `LensRenderer.service.server` enables them when the switch is on. Keep those two files.
- The wire layout must match Lumina's (`LensStream.SCHEMA_HASH`). When Lumina changes it, update this copy in the same release as the Playground.
- Tests, with the standard `luau` CLI on PATH or in `$LUAU`: `python3 game/Languages/Luau/tests/lens/run.py`, `luau game/Languages/Luau/tests/lfc/run_lfc_decoder_tests.luau` and `bash scripts/check-lens-renderer-boundary.sh`.

## Compilers

- Author in `game/Languages/{Java,Luau}`. Python under `game/Languages/Python` is Open Cloud / Discord / PSA, not a compiler.
- `game/output` is the Rojo tree.
- After editing Luau, run `bash game/Languages/compile-all.sh`.

## Persistence

- Permanent storage is ProfileStore (`ServerStorage/Modules/ProfileStore`).
- Cache is MemoryStoreService (`ServerStorage/Modules/MemoryCache`).
- Keep Discord / OpenCloud / Metadata event flow: facts → Metadata `/events/ingest`; decisions ← Open Cloud `SiperDecisions`; PSA grading reads `SpeciesWanted`.
- Raise Your Pets owns Most Wanted / PSA Discord posting. GitHub Actions uses secret `PSA_BOT_WEBHOOK_URL`. Experiences Playground must not post those events.

## Hosts and EPI

- Metadata: `https://metadata-engine-prod.siperstudios.com`
- Lumina: `https://lumina-engine-prod.siperstudios.com`
- EPI constant `EPI_SIPER_STUDIOS_RYP_1` wire value `raise-your-pets`.

## Version

- Version lives only in root `VERSION`.
- After changing `VERSION`, run `bash scripts/sync-version.sh`.
