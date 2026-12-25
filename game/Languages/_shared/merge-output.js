"use strict";

const fs = require("fs");
const path = require("path");

const MANIFEST_DIR_NAME = ".compiler-manifests";
const SKIP_NAMES = new Set([".compiler-manifests", "Games", "Languages", "node_modules", ".git", ".gitkeep", "README.txt", "README.md"]);
const SKIP_ROOTS = new Set(["client", "server", "shared"]);

function ensureDir(dirPath) {
	fs.mkdirSync(dirPath, { recursive: true });
}

function readManifest(outputRoot, language) {
	const manifestPath = path.join(outputRoot, MANIFEST_DIR_NAME, `${language}.json`);
	if (!fs.existsSync(manifestPath)) {
		return { language, files: [] };
	}
	try {
		const parsed = JSON.parse(fs.readFileSync(manifestPath, "utf8"));
		return {
			language,
			files: Array.isArray(parsed.files) ? parsed.files : [],
		};
	} catch {
		return { language, files: [] };
	}
}

function writeManifest(outputRoot, language, files) {
	const dir = path.join(outputRoot, MANIFEST_DIR_NAME);
	ensureDir(dir);
	const manifestPath = path.join(dir, `${language}.json`);
	fs.writeFileSync(
		manifestPath,
		JSON.stringify(
			{
				language,
				updatedAt: new Date().toISOString(),
				files: [...files].sort(),
			},
			null,
			2,
		) + "\n",
	);
}

function loadOwnership(outputRoot) {
	const dir = path.join(outputRoot, MANIFEST_DIR_NAME);
	const ownership = new Map();
	if (!fs.existsSync(dir)) {
		return ownership;
	}
	for (const entry of fs.readdirSync(dir)) {
		if (!entry.endsWith(".json")) {
			continue;
		}
		const language = entry.replace(/\.json$/, "");
		const manifest = readManifest(outputRoot, language);
		for (const rel of manifest.files) {
			ownership.set(rel.replace(/\\/g, "/"), language);
		}
	}
	return ownership;
}

function walkFiles(rootDir) {
	const files = [];
	if (!fs.existsSync(rootDir)) {
		return files;
	}
	const stack = [rootDir];
	while (stack.length > 0) {
		const current = stack.pop();
		const stats = fs.statSync(current);
		if (stats.isDirectory()) {
			for (const name of fs.readdirSync(current)) {
				if (SKIP_NAMES.has(name) || name === "tsconfig.tsbuildinfo" || name.startsWith("._") || name === ".DS_Store") {
					continue;
				}
				stack.push(path.join(current, name));
			}
			continue;
		}
		files.push(current);
	}
	return files;
}

function removeFileAndEmptyParents(filePath, stopAt) {
	if (fs.existsSync(filePath)) {
		fs.unlinkSync(filePath);
	}
	let dir = path.dirname(filePath);
	while (dir.startsWith(stopAt) && dir !== stopAt) {
		if (!fs.existsSync(dir)) {
			dir = path.dirname(dir);
			continue;
		}
		const remaining = fs.readdirSync(dir).filter((name) => name !== ".gitkeep");
		if (remaining.length > 0) {
			break;
		}
		fs.rmSync(dir, { recursive: true, force: true });
		dir = path.dirname(dir);
	}
}

/**
 * Git-style directory merge into the shared game output folder.
 *
 * Directories are unioned. Files this language previously emitted are replaced.
 * Files owned by another language are never overwritten (same-name conflict is skipped).
 */
function mergeIntoOutput(sourceDir, outputRoot, language) {
	if (!language) {
		throw new Error("mergeIntoOutput requires a language id");
	}
	if (!fs.existsSync(sourceDir)) {
		throw new Error(`Compile staging folder does not exist: ${sourceDir}`);
	}

	ensureDir(outputRoot);
	const ownership = loadOwnership(outputRoot);
	const previous = new Set(readManifest(outputRoot, language).files);
	const nextFiles = [];
	const skipped = [];
	const written = [];

	const sourceFiles = walkFiles(sourceDir);
	for (const abs of sourceFiles) {
		const rel = path.relative(sourceDir, abs).split(path.sep).join("/");
		if (!rel || rel.endsWith(".tsbuildinfo") || rel.split("/").some((part) => part.startsWith("._") || part === ".DS_Store")) {
			continue;
		}
		const root = rel.split("/")[0];
		if (SKIP_ROOTS.has(root)) {
			continue;
		}
		const dest = path.join(outputRoot, rel);
		const owner = ownership.get(rel);
		if (owner && owner !== language) {
			skipped.push({ rel, owner });
			continue;
		}
		ensureDir(path.dirname(dest));
		fs.copyFileSync(abs, dest);
		nextFiles.push(rel);
		written.push(rel);
		ownership.set(rel, language);
	}

	for (const rel of previous) {
		if (!nextFiles.includes(rel)) {
			removeFileAndEmptyParents(path.join(outputRoot, rel), outputRoot);
		}
	}

	writeManifest(outputRoot, language, nextFiles);

	return {
		language,
		written,
		removed: [...previous].filter((rel) => !nextFiles.includes(rel)),
		skipped,
	};
}

function printMergeResult(result) {
	console.log(`[merge] ${result.language}: wrote ${result.written.length} file(s)`);
	if (result.removed.length > 0) {
		console.log(`[merge] ${result.language}: removed ${result.removed.length} stale file(s)`);
	}
	for (const conflict of result.skipped) {
		console.warn(
			`[merge] skipped ${conflict.rel} (owned by ${conflict.owner}; directories merge, same-name files do not)`,
		);
	}
}

module.exports = {
	MANIFEST_DIR_NAME,
	ensureDir,
	mergeIntoOutput,
	printMergeResult,
	readManifest,
	walkFiles,
};
