"use strict";

const fs = require("fs");
const path = require("path");
const { mapSourceToOutputRel } = require("../../_shared/path-map");
const { mergeIntoOutput, printMergeResult, ensureDir } = require("../../_shared/merge-output");
const { createOutputTree } = require("../../_shared/create-output-tree");

const LANGUAGE_ROOT = path.resolve(__dirname, "..");
const CODE_ROOT = path.join(LANGUAGE_ROOT, "code");
const STAGING_ROOT = path.join(LANGUAGE_ROOT, "out");
const OUTPUT_ROOT = path.resolve(LANGUAGE_ROOT, "../../output");

function walkLuauFiles(dir, acc) {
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
			walkLuauFiles(abs, acc);
			continue;
		}
		if ((name.endsWith(".luau") || name.endsWith(".lua")) && stats.size > 0) {
			acc.push(abs);
		}
	}
	return acc;
}

function compileLuauSource(source, sourceRel) {
	const trimmed = source.replace(/^\uFEFF/, "");
	if (trimmed.includes("HARDCODED_COMPILER_OUTPUT")) {
		throw new Error(`${sourceRel} looks like a stub; write real Luau instead of a hardcoded placeholder`);
	}
	const header =
		`-- Compiled from Luau: ${sourceRel}\n` +
		`-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)\n\n`;
	if (trimmed.startsWith("-- Compiled from Luau:")) {
		return trimmed.endsWith("\n") ? trimmed : `${trimmed}\n`;
	}
	return header + (trimmed.endsWith("\n") ? trimmed : `${trimmed}\n`);
}

function resetStaging() {
	fs.rmSync(STAGING_ROOT, { recursive: true, force: true });
	ensureDir(STAGING_ROOT);
}

function compileAll() {
	resetStaging();
	createOutputTree(OUTPUT_ROOT);
	const files = walkLuauFiles(CODE_ROOT, []);
	if (files.length === 0) {
		throw new Error(`No non-empty .luau/.lua files found under ${CODE_ROOT}`);
	}

	const compiled = [];
	for (const abs of files) {
		const relFromCode = path.relative(CODE_ROOT, abs);
		const mappedRel = mapSourceToOutputRel(relFromCode).replace(/\.lua$/i, ".luau");
		const source = fs.readFileSync(abs, "utf8");
		const luau = compileLuauSource(source, relFromCode.split(path.sep).join("/"));
		const dest = path.join(STAGING_ROOT, mappedRel);
		ensureDir(path.dirname(dest));
		fs.writeFileSync(dest, luau);
		compiled.push({ from: relFromCode, to: mappedRel });
		console.log(`[luau] ${relFromCode} -> ${mappedRel}`);
	}

	const result = mergeIntoOutput(STAGING_ROOT, OUTPUT_ROOT, "luau");
	printMergeResult(result);
	return { compiled, result };
}

module.exports = {
	compileLuauSource,
	compileAll,
	CODE_ROOT,
	STAGING_ROOT,
	OUTPUT_ROOT,
};

if (require.main === module) {
	try {
		compileAll();
	} catch (err) {
		console.error(`[luau] compile failed: ${err.message}`);
		process.exit(1);
	}
}
