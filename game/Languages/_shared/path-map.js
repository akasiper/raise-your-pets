"use strict";

const path = require("path");

const ROBLOX_SERVICES = [
	"ReplicatedStorage",
	"ServerScriptService",
	"ServerStorage",
	"StarterPlayer",
	"Workspace",
];

const LEGACY_CODE_MAP = {
	client: "StarterPlayer/StarterPlayerScripts",
	server: "ServerScriptService",
	shared: "ReplicatedStorage/Shared",
};

const OUTPUT_TREE = [
	"ReplicatedStorage/Events",
	"ReplicatedStorage/Shared",
	"ServerScriptService/Services",
	"ServerStorage/Modules",
	"StarterPlayer/StarterCharacterScripts",
	"StarterPlayer/StarterPlayerScripts/Controllers",
	"Workspace/UI",
];

function normalizeRel(relPath) {
	return relPath.split(path.sep).join("/");
}

function mapSourceToOutputRel(relFromCodeRoot) {
	const normalized = normalizeRel(relFromCodeRoot);
	const parts = normalized.split("/").filter(Boolean);
	if (parts.length === 0) {
		return normalized;
	}

	const root = parts[0];
	const restParts = parts.slice(1);
	const rest = restParts.join("/");

	if (ROBLOX_SERVICES.includes(root)) {
		return normalized;
	}

	if (root === "server") {
		if (restParts[0] && ROBLOX_SERVICES.includes(restParts[0])) {
			return rest;
		}
		return rest ? `ServerScriptService/${rest}` : "ServerScriptService";
	}

	if (root === "client") {
		if (restParts[0] === "StarterPlayer") {
			return rest;
		}
		if (restParts[0] === "StarterPlayerScripts" || restParts[0] === "StarterCharacterScripts") {
			return rest ? `StarterPlayer/${rest}` : "StarterPlayer";
		}
		return rest ? `StarterPlayer/StarterPlayerScripts/${rest}` : "StarterPlayer/StarterPlayerScripts";
	}

	if (root === "shared") {
		if (restParts[0] === "ReplicatedStorage") {
			return rest;
		}
		return rest ? `ReplicatedStorage/Shared/${rest}` : "ReplicatedStorage/Shared";
	}

	return normalized;
}

function isRobloxServicePath(relPath) {
	const root = normalizeRel(relPath).split("/")[0];
	return ROBLOX_SERVICES.includes(root) || Object.prototype.hasOwnProperty.call(LEGACY_CODE_MAP, root);
}

module.exports = {
	ROBLOX_SERVICES,
	LEGACY_CODE_MAP,
	OUTPUT_TREE,
	mapSourceToOutputRel,
	isRobloxServicePath,
	normalizeRel,
};
