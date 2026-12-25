"use strict";

const assert = require("assert");
const fs = require("fs");
const os = require("os");
const path = require("path");
const { mergeIntoOutput } = require("./merge-output");

const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "aw-merge-"));
const output = path.join(tmp, "output");
const javaStage = path.join(tmp, "java");
const tsStage = path.join(tmp, "ts");

fs.mkdirSync(path.join(javaStage, "ServerScriptService", "Services"), { recursive: true });
fs.mkdirSync(path.join(tsStage, "ServerScriptService", "Services"), { recursive: true });
fs.mkdirSync(path.join(tsStage, "ReplicatedStorage", "Shared", "Libs"), { recursive: true });

fs.writeFileSync(path.join(javaStage, "ServerScriptService", "Services", "JavaGameBootstrap.luau"), "return 'java'\n");
fs.writeFileSync(path.join(tsStage, "ServerScriptService", "Services", "Hello.server.luau"), "return 'ts'\n");
fs.writeFileSync(path.join(tsStage, "ReplicatedStorage", "Shared", "Libs", "Hello.luau"), "return 'hello'\n");

mergeIntoOutput(javaStage, output, "java");
mergeIntoOutput(tsStage, output, "typescript");

assert.ok(fs.existsSync(path.join(output, "ServerScriptService", "Services", "JavaGameBootstrap.luau")));
assert.ok(fs.existsSync(path.join(output, "ServerScriptService", "Services", "Hello.server.luau")));
assert.ok(fs.existsSync(path.join(output, "ReplicatedStorage", "Shared", "Libs", "Hello.luau")));

fs.writeFileSync(path.join(tsStage, "ServerScriptService", "Services", "JavaGameBootstrap.luau"), "return 'should-not-overwrite'\n");
const result = mergeIntoOutput(tsStage, output, "typescript");
assert.strictEqual(result.skipped.length, 1, "same filename owned by java must be skipped");
assert.strictEqual(
	fs.readFileSync(path.join(output, "ServerScriptService", "Services", "JavaGameBootstrap.luau"), "utf8").trim(),
	"return 'java'",
);

console.log("merge tests passed");
