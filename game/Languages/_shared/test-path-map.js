"use strict";

const assert = require("assert");
const { mapSourceToOutputRel } = require("./path-map");

assert.strictEqual(
	mapSourceToOutputRel("ServerScriptService/Services/LuauGameBootstrap.luau"),
	"ServerScriptService/Services/LuauGameBootstrap.luau",
);
assert.strictEqual(
	mapSourceToOutputRel("server/ServerScriptService/Services/MarketDataStoreService.luau"),
	"ServerScriptService/Services/MarketDataStoreService.luau",
);
assert.strictEqual(
	mapSourceToOutputRel("server/ServerStorage/Modules/PostRenderApi.luau"),
	"ServerStorage/Modules/PostRenderApi.luau",
);
assert.strictEqual(
	mapSourceToOutputRel("client/StarterPlayerScripts/Controllers/JavaDefault.luau"),
	"StarterPlayer/StarterPlayerScripts/Controllers/JavaDefault.luau",
);
assert.strictEqual(
	mapSourceToOutputRel("shared/hello.luau"),
	"ReplicatedStorage/Shared/hello.luau",
);

console.log("path-map tests passed");
