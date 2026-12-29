#!/usr/bin/env python3
"""Runs the Lens stream and prediction tests outside Roblox.

    python3 game/Languages/Luau/tests/lens/run.py [--codegen] [test ...]

    python3 .../run.py --import <specs/fixtures>   takes over Lumina's published fixtures
    python3 .../run.py --lumina <WebAssembly/Rust> [--codegen] [net|routes|traffic]
                                 the real relay and clients against Lumina's real tick server (net) and
                                 HTTP routes (routes, traffic: bytes and times; real time) (needs cargo)

Needs the standard `luau` CLI (on PATH, or its path in $LUAU). The CLI has no `script`, no file
access and no Roblox types, so this bundles the real modules, the stand-ins in roblox.luau, the
fixtures and one test into a single file per test. `--codegen` compiles to native code, which is
what `--!native` asks for on Roblox servers.
"""
import json
import os
import pathlib
import subprocess
import sys
import tempfile

HERE = pathlib.Path(__file__).resolve().parent
# Another checkout can be measured with the same tests (traffic): $LENS_CODE.
CODE = pathlib.Path(os.environ.get("LENS_CODE", HERE.parent.parent / "code"))
SHARED = "ReplicatedStorage/Shared"
FOLDERS = ["LensPredict", "LensStream", "LensRenderer", "Codec/LuminaFrameDecoder", "Partner", "Constants", "Version"]
SERVER = "ServerScriptService/Services/LensStreamRelay.service.server"
TESTS = ["wire", "predict"]
LUMINA_TESTS = ["net", "routes", "traffic"]
HEAD = "function(script, require, game, workspace, task, os, warn, Instance)"


def bundle(test, engine):
    # The stand-ins come first: the modules see them as if they were Roblox's own globals.
    out = ["local MODULES, FIXTURES = {}, {}\n", (HERE / "roblox.luau").read_text(), "\n"]
    if engine:
        out.append((HERE / "engine.luau").read_text() + "\n")
    files = [f for folder in FOLDERS for f in sorted((CODE / SHARED / folder).rglob("*.luau"))]
    files += [f for f in [CODE / SHARED / "Version.luau", CODE / (SERVER + ".luau")] if f.exists()]
    for f in files:
        name = f.relative_to(CODE).as_posix()[: -len(".luau")].removesuffix("/init")
        out.append(f"MODULES[{name!r}] = {HEAD}\n{f.read_text()}\nend\n")
    for f in sorted((HERE / "fixtures").rglob("*")):
        name = f.relative_to(HERE / "fixtures").as_posix()
        if f.suffix == ".json":
            out.append(f"FIXTURES[{name!r}] = function() return parseJson({json.dumps(f.read_text())}) end\n")
        elif f.suffix == ".txt":
            out.append(f"FIXTURES[{name!r}] = function() return [==[\n{f.read_text()}]==] end\n")
    out.append(f"\ndo\n{(HERE / (test + '.luau')).read_text()}\nend\nfinish()\n")
    return "".join(out)


def take(source):
    """Copies Lumina's fixtures. Recorded runs keep every input but only each tenth state: errors
    add up from step to step, so the ones between prove nothing more and would weigh 16 MB."""
    source, target = pathlib.Path(source), HERE / "fixtures"
    (target / "wire-v2.json").write_bytes((source / "wire-v2.json").read_bytes())
    runs, samples = [], json.loads((source / "predict/terrain_samples.json").read_text())
    for f in sorted((source / "predict").glob("*.*.json")):
        run = json.loads(f.read_text())
        last = len(run["steps"]) - 1
        run["steps"] = [[i, s if n % 10 == 9 or n == last else None] for n, (i, _, s) in enumerate(run["steps"])]
        runs.append(run)
    text = json.dumps({"runs": runs, "samples": samples}, separators=(",", ":"))
    (target / "predict.json").write_text(text + "\n")


def lumina_host(source):
    """Builds the test host around a Lumina checkout, outside both repositories."""
    build = pathlib.Path(tempfile.gettempdir()) / "lens-lumina-host"
    (build / "src").mkdir(parents=True, exist_ok=True)
    path = str(pathlib.Path(source).resolve())
    (build / "Cargo.toml").write_text((HERE / "lumina/Cargo.toml").read_text().replace('"LUMINA"', f'"{path}"'))
    (build / "src/main.rs").write_text((HERE / "lumina/src/main.rs").read_text())
    subprocess.run(["cargo", "build", "--release", "--quiet"], cwd=build, check=True)
    return str(build / "target/release/lens-lumina-host")


def main():
    args = sys.argv[1:]
    if args[:1] == ["--import"]:
        return take(args[1])
    host = None
    if args[:1] == ["--lumina"]:
        host, args = lumina_host(args[1]), args[2:]
    flags = ["-O2"] + (["--codegen"] if "--codegen" in args else [])
    tests = [a for a in args if not a.startswith("-")] or [
        t for t in (LUMINA_TESTS if host else TESTS)
    ]
    failed = 0
    for test in tests:
        print(f"== {test}", flush=True)
        with tempfile.TemporaryDirectory() as d:
            path = pathlib.Path(d) / f"{test}.luau"
            path.write_text(bundle(test, host is not None))
            run = [host, str(path), *flags[1:]] if host else [os.environ.get("LUAU", "luau"), *flags, str(path)]
            failed += subprocess.run(run).returncode != 0
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
