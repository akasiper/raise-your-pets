# Agent rules: Raise Your Pets

## Scope

This repo is one Roblox experience: **Raise Your Pets**. There is one Rojo project (`game/output/default.project.json`). Do not add closed/open/uat/prod splits unless tooling later requires it.

Lens renderer, flight, and LENS playground rendering stay out of this repo unless a file is required by animal events.

## Compilers

- Author in `game/Languages/{Java,Luau}`. Python under `game/Languages/Python` is Open Cloud / Discord / PSA, not a compiler.
- `game/output` is the Rojo tree.
- After editing Luau, run `bash game/Languages/compile-all.sh`.

## Persistence

- Permanent storage is ProfileStore (`ServerStorage/Modules/ProfileStore`).
- Cache is MemoryStoreService (`ServerStorage/Modules/MemoryCache`).
- Keep Discord / OpenCloud / Metadata event flow: facts → Metadata `/events/ingest`; decisions ← Open Cloud `AWDecisions`; PSA grading reads `SpeciesWanted`.
- Raise Your Pets owns Most Wanted / PSA Discord posting. GitHub Actions uses secret `PSA_BOT_WEBHOOK_URL`. Experiences Playground must not post those events.

## Hosts and EPI

- Metadata: `https://metadata-engine.experiences.siperstudios.com`
- Lumina: `https://lumina-engine.experiences.siperstudios.com`
- EPI constant `EPI_SIPER_STUDIOS_RYP_1` wire value `raise-your-pets`.

## Version

- Version lives only in root `VERSION`.
- After changing `VERSION`, run `bash scripts/sync-version.sh`.
