create your own num py  node.js npx rbxcsharp build to power your compiler

*To Run Do*:
"bash compile.sh"

*Why Have A Compiler?*:
We have this compiler because you generally don’t want to hardcode raw Luau code directly into the final compiled state of your game. By the time the game reaches its final build, it should be a polished version with as few bugs as possible.

Instead, we keep the development code in a separate directory and use a process that copies the finalized files into the build directory. This allows you to catch and fix any issues before the code becomes part of the final build.

To run this process, execute `bash compile.sh` from `game/Languages/Luau`, which copies finalized files into `game/output`.