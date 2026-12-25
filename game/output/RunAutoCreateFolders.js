// createFolders.js
const path = require("path");
const { createOutputTree } = require("../Languages/_shared/create-output-tree");

createOutputTree(__dirname);
console.log("Created output Roblox service folders from default.project.json tree");
