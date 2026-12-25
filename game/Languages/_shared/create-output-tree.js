"use strict";

const fs = require("fs");
const path = require("path");
const { OUTPUT_TREE } = require("./path-map");
const merge = require("./merge-output");

function createOutputTree(rootDir) {
	for (const rel of OUTPUT_TREE) {
		const abs = path.join(rootDir, rel);
		merge.ensureDir(abs);
		const keep = path.join(abs, ".gitkeep");
		if (!fs.existsSync(keep) && fs.readdirSync(abs).length === 0) {
			fs.writeFileSync(keep, "");
		}
	}
}

function mirrorOutputTree(targetRoot) {
	createOutputTree(targetRoot);
}

module.exports = {
	createOutputTree,
	mirrorOutputTree,
	ensureDir: merge.ensureDir,
};
