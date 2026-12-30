#!/usr/bin/env python3
"""Runs the Lens stream and prediction tests outside Roblox.

    python3 game/Languages/Luau/tests/lens/run.py [--codegen] [test ...]

    python3 .../run.py --import <specs/fixtures>   takes over Lumina's published fixtures
    python3 .../run.py --lumina <WebAssembly/Rust> [--codegen] [net|terrain|latency|routes|traffic]
                                 the real relay and clients against Lumina's real tick server (net) and
                                 HTTP routes (routes, traffic: bytes and times; real time); latency: how
                                 long every action takes to show (needs cargo)
    python3 .../run.py --lumina <WebAssembly/Rust> [--codegen] [--native-types] [--base=<code folder>]
                       [--seconds=60] [--rounds=5] [--paced] frames
                                 what one rendered frame costs a client, part by part. --base measures another
                                 version of the code on the same input and checks that it draws the same.
                                 --native-types: Vector3 and CFrame in native code, as in Roblox, instead of
                                 tables. --paced: real pauses between frames, so caches go cold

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
# Commits from before the layout cleanup keep the decoder here; --base, --old and $LENS_CODE may load them.
OLD_DECODER = "Codec/LuminaFrameDecoder"
FOLDERS = ["LensPredict", "LensStream", "LensRenderer", "LensHud", "LuminaFrameDecoder", OLD_DECODER, "Partner", "Constants", "Version"]
SERVER = "ServerScriptService/Services/LensStreamRelay.service.server"
TESTS = ["wire", "predict", "guess"]
LUMINA_TESTS = ["net", "terrain", "latency", "routes", "traffic"]
HEAD = "function(script, require, game, workspace, task, os, warn, Instance, Enum)"


def modules(table, code, engine, types):
    """The game's modules. The test host compiles each one by itself, like Roblox: native code only where
    `--!native` asks for it. (All in one piece they are too big for native code and get none at all.)"""
    files = [f for folder in FOLDERS for f in sorted((code / SHARED / folder).rglob("*.luau"))]
    files += [f for f in [code / SHARED / "Version.luau", code / (SERVER + ".luau")] if f.exists()]
    for f in files:
        name = f.relative_to(code).as_posix()[: -len(".luau")].removesuffix("/init")
        text = f.read_text()
        if engine:
            native = json.dumps("--!native" in text.split("local ", 1)[0])
            # Native types are globals of the host, as in Roblox; the tables are handed in.
            head = HEAD if types else HEAD[:-1] + ", Vector3, CFrame)"
            text = f"[======[return {head}\n{text}\nend]======]"
            yield f"{table}[{name!r}] = LUMINA.compile({text}, {name!r}, {native})()\n"
        else:
            yield f"{table}[{name!r}] = {HEAD}\n{text}\nend\n"


def bundle(test, engine, options=()):
    # The stand-ins come first: the modules see them as if they were Roblox's own globals.
    out = ["local MODULES, FIXTURES, BASE = {}, {}, {}\n"]
    known = dict(o.removeprefix("--").partition("=")[::2] for o in options)
    values = ", ".join(f"[{k!r}] = {json.dumps(v or True)}" for k, v in known.items())
    out.append(f"local OPTIONS: any = {{ {values} }}\n")
    types = (HERE / "roblox.luau").read_text()
    if "native-types" in known:
        # The host brings its own (lumina/src/types.rs).
        types = types[types.index("-- Instance-path stand-in") :]
    out += [types, "\n"]
    if engine:
        out.append((HERE / "engine.luau").read_text() + "\n")
    out += modules("MODULES", CODE, engine, "native-types" in known)
    if known.get("base"):
        out += modules("BASE", pathlib.Path(known["base"]), engine, "native-types" in known)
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
    drops = json.loads((source / "predict/drops.json").read_text())
    text = json.dumps({"runs": runs, "samples": samples, "drops": drops}, separators=(",", ":"))
    (target / "predict.json").write_text(text + "\n")


def lumina_host(source):
    """Builds the test host around a Lumina checkout, outside both repositories."""
    build = pathlib.Path(tempfile.gettempdir()) / "lens-lumina-host"
    (build / "src").mkdir(parents=True, exist_ok=True)
    path = str(pathlib.Path(source).resolve())
    (build / "Cargo.toml").write_text((HERE / "lumina/Cargo.toml").read_text().replace('"LUMINA"', f'"{path}"'))
    for f in ["main.rs", "types.rs"]:
        (build / "src" / f).write_text((HERE / "lumina/src" / f).read_text())
    subprocess.run(["cargo", "build", "--release", "--quiet"], cwd=build, check=True)
    return str(build / "target/release/lens-lumina-host")


def main():
    args = sys.argv[1:]
    if args[:1] == ["--import"]:
        return take(args[1])
    host = None
    if args[:1] == ["--lumina"]:
        host, args = lumina_host(args[1]), args[2:]
    flags = ["-O2"] + [a for a in args if a in ("--codegen", "--native-types")]
    options = [a for a in args if a.startswith("--")]
    tests = [a for a in args if not a.startswith("-")] or [
        t for t in (LUMINA_TESTS if host else TESTS)
    ]
    failed = 0
    for test in tests:
        print(f"== {test}", flush=True)
        with tempfile.TemporaryDirectory() as d:
            path = pathlib.Path(d) / f"{test}.luau"
            path.write_text(bundle(test, host is not None, options))
            run = [host, str(path), *flags[1:]] if host else [os.environ.get("LUAU", "luau"), *flags, str(path)]
            failed += subprocess.run(run).returncode != 0
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
