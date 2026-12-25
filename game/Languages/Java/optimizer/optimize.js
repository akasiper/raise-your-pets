"use strict";

function fold(node) {
	if (!node || typeof node !== "object") {
		return node;
	}
	if (Array.isArray(node)) {
		return node.map(fold);
	}

	const next = { ...node };
	for (const key of Object.keys(next)) {
		if (key === "kind") continue;
		next[key] = fold(next[key]);
	}

	if (next.kind === "binary" && next.left && next.right) {
		if (next.left.kind === "number" && next.right.kind === "number") {
			const a = Number(next.left.value);
			const b = Number(next.right.value);
			const ops = {
				"+": a + b,
				"-": a - b,
				"*": a * b,
				"/": b === 0 ? null : a / b,
				"%": b === 0 ? null : a % b,
			};
			if (ops[next.op] !== null && ops[next.op] !== undefined && Number.isFinite(ops[next.op])) {
				return { kind: "number", value: String(ops[next.op]) };
			}
		}
		if (next.op === "+" && (next.left.kind === "string" || next.right.kind === "string")) {
			if ((next.left.kind === "string" || next.left.kind === "number") && (next.right.kind === "string" || next.right.kind === "number")) {
				return { kind: "string", value: String(next.left.value) + String(next.right.value) };
			}
		}
	}

	if (next.kind === "unary" && next.argument && next.argument.kind === "number") {
		const value = Number(next.argument.value);
		if (next.op === "-") {
			return { kind: "number", value: String(-value) };
		}
		if (next.op === "+") {
			return { kind: "number", value: String(value) };
		}
	}

	return next;
}

function optimize(ast) {
	return fold(ast);
}

module.exports = { optimize };
