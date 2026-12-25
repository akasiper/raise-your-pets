"use strict";

const fs = require("fs");
const path = require("path");
const { tokenize } = require("../frontend/lexer");
const { parse } = require("../frontend/parser");
const { optimize } = require("../optimizer/optimize");
const { emitFile } = require("./emitter");
const { mapSourceToOutputRel } = require("../../_shared/path-map");
const { mergeIntoOutput, printMergeResult, ensureDir } = require("../../_shared/merge-output");
const { createOutputTree } = require("../../_shared/create-output-tree");

const LANGUAGE_ROOT = path.resolve(__dirname, "..");
const CODE_ROOT = path.join(LANGUAGE_ROOT, "code");
const STAGING_ROOT = path.join(LANGUAGE_ROOT, "out");
const OUTPUT_ROOT = path.resolve(LANGUAGE_ROOT, "../../output");

function walkJavaFiles(dir, acc) {
	if (!fs.existsSync(dir)) {
		return acc;
	}
	for (const name of fs.readdirSync(dir)) {
		// Skip AppleDouble / Finder metadata (._*) and junk trees
		if (name.startsWith("._") || name === "__MACOSX" || name === ".DS_Store") {
			continue;
		}
		const abs = path.join(dir, name);
		const stats = fs.statSync(abs);
		if (stats.isDirectory()) {
			walkJavaFiles(abs, acc);
			continue;
		}
		if (name.endsWith(".java") && stats.size > 0) {
			acc.push(abs);
		}
	}
	return acc;
}

function compileJavaSource(source, fileName, sourceRel) {
	const tokens = tokenize(source, fileName);
	const ast = parse(tokens);
	const optimized = optimize(ast);
	return emitFile(optimized, sourceRel);
}

function resetStaging() {
	fs.rmSync(STAGING_ROOT, { recursive: true, force: true });
	ensureDir(STAGING_ROOT);
}

function compileAll() {
	resetStaging();
	createOutputTree(OUTPUT_ROOT);
	const files = walkJavaFiles(CODE_ROOT, []);
	if (files.length === 0) {
		// Compiler skeleton: playground may have no Java after animal/event sources move
		// to Raise Your Pets. Still merge so previously compiled Java outputs disappear.
		console.log(`[java] no sources under ${CODE_ROOT}; pruning stale Java outputs`);
		const result = mergeIntoOutput(STAGING_ROOT, OUTPUT_ROOT, "java");
		printMergeResult(result);
		return { compiled: [], result };
	}

	const compiled = [];
	for (const abs of files) {
		const relFromCode = path.relative(CODE_ROOT, abs);
		const mappedRel = mapSourceToOutputRel(relFromCode).replace(/\.java$/i, ".luau");
		const source = fs.readFileSync(abs, "utf8");
		const luau = compileJavaSource(source, abs, relFromCode.split(path.sep).join("/"));
		const dest = path.join(STAGING_ROOT, mappedRel);
		ensureDir(path.dirname(dest));
		fs.writeFileSync(dest, luau);
		compiled.push({ from: relFromCode, to: mappedRel });
		console.log(`[java] ${relFromCode} -> ${mappedRel}`);
	}

	const result = mergeIntoOutput(STAGING_ROOT, OUTPUT_ROOT, "java");
	printMergeResult(result);
	return { compiled, result };
}

module.exports = {
	compileJavaSource,
	compileAll,
	CODE_ROOT,
	STAGING_ROOT,
	OUTPUT_ROOT,
};

if (require.main === module) {
	try {
		compileAll();
	} catch (err) {
		console.error(`[java] compile failed: ${err.message}`);
		process.exit(1);
	}
}
