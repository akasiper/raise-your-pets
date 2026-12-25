"use strict";

const path = require("path");
const { createOutputTree } = require("./create-output-tree");

const roots = [
	path.resolve(__dirname, "../Java/code"),
	path.resolve(__dirname, "../Luau/code"),
	path.resolve(__dirname, "../../output"),
];

for (const root of roots) {
	createOutputTree(root);
	console.log("mirrored output folders at", root);
}
