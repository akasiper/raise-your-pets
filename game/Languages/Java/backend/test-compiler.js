"use strict";

const assert = require("assert");
const fs = require("fs");
const os = require("os");
const path = require("path");
const { compileJavaSource } = require("./RunAutoCompiler");
const { tokenize } = require("../frontend/lexer");
const { parse } = require("../frontend/parser");
const { optimize } = require("../optimizer/optimize");
const { emitFile } = require("./emitter");

const source = fs.readFileSync(
	path.join(__dirname, "../code/ServerScriptService/Services/JavaGameBootstrap.java"),
	"utf8",
);

const luau = compileJavaSource(source, "JavaGameBootstrap.java", "ServerScriptService/Services/JavaGameBootstrap.java");

assert.ok(luau.includes("Java compiler mapped into ServerScriptService"), "compiled Luau must contain strings from the Java source");
assert.ok(luau.includes("function JavaGameBootstrap.add"), "compiled Luau must emit real methods from Java, not a hardcoded stub");
assert.ok(luau.includes("players = players + 1") || luau.includes("players + 1"), "compiled Luau must include the players increment from Java");
assert.ok(!luau.includes("HARDCODED"), "compiler must not emit hardcoded placeholder output");

const folded = emitFile(
	optimize(
		parse(
			tokenize(
				`
public class FoldMe {
  public static int value() {
    return 2 + 3;
  }
}
`,
				"FoldMe.java",
			),
		),
	),
	"FoldMe.java",
);
assert.ok(folded.includes("return 5"), "optimizer should constant-fold 2 + 3");

console.log("java compiler tests passed");
