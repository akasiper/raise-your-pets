#!/usr/bin/env python3
"""Draws a recorded tour with two versions of the renderer: same picture? how fast?

    draw.py record <lens-lumina-host> <tour>       flies the tour against Lumina (record.luau; the host is
                                                   what `run.py --lumina` builds)
    draw.py compare <tour> --old <commit>          every picture, byte for byte
    draw.py scan <tour>                            triangles per recorded view
    draw.py time <tour> --old <commit> --at 27.2 50 [--each] [--interpret]

`--old` is a commit or a folder with a `code` tree; new is this checkout. Timing is native
(`--codegen`) unless `--interpret` is given: Roblox clients interpret Luau.
"""
import argparse
import io
import os
import pathlib
import subprocess
import sys
import tarfile
import tempfile

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
import run  # noqa: E402

FOLDERS = ["LensPredict", "LensStream", "LensRenderer", "LuminaFrameDecoder", run.OLD_DECODER]


def tree(code):
    out = []
    files = [f for d in FOLDERS for f in sorted((code / run.SHARED / d).rglob("*.luau")) if not f.name.startswith("._")]
    for f in files + [code / run.SHARED / "Version.luau"]:
        name = f.relative_to(code).as_posix()[: -len(".luau")].removesuffix("/init")
        out.append(f"MODULES[{name!r}] = {run.HEAD}\n{f.read_text()}\nend\n")
    return "".join(out)


def checkout(commit, into):
    if pathlib.Path(commit).is_dir():
        return pathlib.Path(commit)
    data = subprocess.run(
        ["git", "-C", str(HERE.parents[5]), "archive", f"{commit}:game/Languages/Luau/code", run.SHARED],
        check=True, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
    ).stdout
    tarfile.open(fileobj=io.BytesIO(data)).extractall(into)
    return pathlib.Path(into)


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("mode", choices=["record", "compare", "scan", "time"])
    p.add_argument("files", nargs="+")
    p.add_argument("--old", help="commit, or a folder with a copy of game/Languages/Luau/code")
    p.add_argument("--at", nargs="*", type=float, default=[])
    p.add_argument("--rounds", type=int, default=7)
    p.add_argument("--every", type=int, default=3)
    p.add_argument("--bands", type=int, default=24)
    p.add_argument("--size", nargs=2, type=int, default=[1280, 720])
    p.add_argument("--air", type=float, help="atmosphere to draw with, 0 to 1 (below 0.6: stars, planet halo)")
    p.add_argument("--each", action="store_true", help="show every band's time")
    p.add_argument("--best", action="store_true", help="fastest round instead of the median (busy computer)")
    p.add_argument("--interpret", action="store_true")
    p.add_argument("--keep", help="also write the bundled script here (for luau --profile)")
    a = p.parse_args()
    with tempfile.TemporaryDirectory() as d:
        script = pathlib.Path(d) / "draw.luau"
        if a.mode == "record":
            script.write_text(run.bundle("draw/record", True))
            out = subprocess.run([a.files[0], str(script), "--codegen"], check=True, stdout=subprocess.PIPE, text=True)
            pathlib.Path(a.files[1]).write_text(out.stdout)
            return 0
        trees = {"new": run.CODE}
        if a.old:
            folder = pathlib.Path(a.old)
            trees = {"old": folder if folder.is_dir() else checkout(a.old, pathlib.Path(d) / "old"), "new": run.CODE}
        out = ["local MODULES, FIXTURES = {}, {}\n", (HERE.parent / "roblox.luau").read_text(), "\nlocal TREES = {}\n"]
        for name, code in trees.items():
            out.append(f"MODULES = {{}}\ndo\n{tree(code)}end\nTREES[{name!r}] = MODULES\n")
        lua = lambda v: str(v).lower()  # noqa: E731
        out.append(
            f"local OPTIONS = {{ mode = {a.mode!r}, width = {a.size[0]}, height = {a.size[1]}, bands = {a.bands}, "
            f"every = {a.every}, rounds = {a.rounds}, each = {lua(a.each)}, air = {'nil' if a.air is None else a.air}, best = {lua(a.best)}, "
            f"at = {{ {', '.join(map(str, a.at))} }}, trees = {{ {', '.join(map(repr, trees))} }} }}\n"
        )
        out.append(f"local TOUR = [==[\n{pathlib.Path(a.files[0]).read_text()}]==]\n")
        out.append((HERE / "replay.luau").read_text())
        script.write_text("".join(out))
        if a.keep:
            pathlib.Path(a.keep).write_text("".join(out))
        flags = ["-O2"] + ([] if a.interpret else ["--codegen"])
        return subprocess.run([os.environ.get("LUAU", "luau"), *flags, str(script)]).returncode


if __name__ == "__main__":
    sys.exit(main())
