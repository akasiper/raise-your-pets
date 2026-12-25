"use strict";

const { spawn } = require("child_process");
const fs = require("fs");
const path = require("path");
const { mergeIntoOutput, printMergeResult } = require("./merge-output");

function debounce(fn, ms) {
	let timer = null;
	return (...args) => {
		clearTimeout(timer);
		timer = setTimeout(() => fn(...args), ms);
	};
}

function watchStaging(stagingDir, outputRoot, language) {
	const runMerge = debounce(() => {
		if (!fs.existsSync(stagingDir)) {
			return;
		}
		try {
			const result = mergeIntoOutput(stagingDir, outputRoot, language);
			printMergeResult(result);
		} catch (err) {
			console.error(`[watch-merge] ${language} merge failed:`, err.message);
		}
	}, 250);

	fs.mkdirSync(stagingDir, { recursive: true });
	fs.watch(stagingDir, { recursive: true }, runMerge);
	runMerge();
	return runMerge;
}

function spawnCompiler(command, args, cwd) {
	const child = spawn(command, args, {
		cwd,
		stdio: "inherit",
		shell: process.platform === "win32",
	});
	child.on("exit", (code) => {
		if (code !== 0 && code !== null) {
			process.exitCode = code;
		}
	});
	return child;
}

module.exports = {
	debounce,
	watchStaging,
	spawnCompiler,
};

if (require.main === module) {
	const language = process.argv[2];
	const stagingDir = path.resolve(process.argv[3] || "out");
	const outputRoot = path.resolve(process.argv[4] || path.join(__dirname, "../../output"));
	if (!language) {
		console.error("Usage: node watch-and-merge.js <language> [stagingDir] [outputRoot]");
		process.exit(1);
	}
	console.log(`[watch-merge] ${language}: ${stagingDir} -> ${outputRoot}`);
	watchStaging(stagingDir, outputRoot, language);
}
