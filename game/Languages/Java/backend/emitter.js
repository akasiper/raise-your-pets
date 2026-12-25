"use strict";

const INDENT_UNIT = "    "; // stylua.toml indent_type = Spaces, indent_width = 4

function luauString(value) {
	return `"${String(value)
		.replace(/\\/g, "\\\\")
		.replace(/"/g, '\\"')
		.replace(/\n/g, "\\n")
		.replace(/\r/g, "\\r")
		.replace(/\t/g, "\\t")}"`;
}

function ident(name) {
	if (name === "this") return "self";
	return name.replace(/[^\w]/g, "_");
}

function isStringy(node) {
	return node && (node.kind === "string" || node._stringy);
}

function padOf(indent) {
	return INDENT_UNIT.repeat(indent);
}

let currentClassName = "";
let currentStaticMethods = new Set();
let currentStaticFields = new Set();
let currentInstanceMethods = new Set();
let externalClassRefs = new Set();

const BUILTIN_TYPES = new Set([
	"String",
	"Integer",
	"Boolean",
	"Double",
	"Float",
	"Long",
	"Object",
	"System",
	"Math",
	"List",
	"ArrayList",
	"Map",
	"HashMap",
]);

function noteExternalClass(name) {
	if (!name) return;
	const simple = String(name).split(".").pop();
	if (!simple || !/^[A-Z]/.test(simple)) return;
	if (BUILTIN_TYPES.has(simple)) return;
	if (simple === currentClassName) return;
	externalClassRefs.add(simple);
}

function walkCollectRefs(node) {
	if (!node || typeof node !== "object") return;
	if (Array.isArray(node)) {
		for (const item of node) walkCollectRefs(item);
		return;
	}
	if (node.kind === "new" && node.typeName) {
		noteExternalClass(node.typeName);
	}
	if (node.kind === "member" && node.object?.kind === "ident") {
		const objName = node.object.name;
		if (/^[A-Z]/.test(objName) && !BUILTIN_TYPES.has(objName)) {
			noteExternalClass(objName);
		}
	}
	for (const key of Object.keys(node)) {
		if (key === "kind") continue;
		walkCollectRefs(node[key]);
	}
}

function requireExprFor(className, sourceRel) {
	const fromServices = /ServerScriptService[\\/]Services/i.test(sourceRel || "");
	const fromStarter = /StarterPlayer/i.test(sourceRel || "");
	const fromLibs = /ReplicatedStorage[\\/]Shared[\\/]Libs/i.test(sourceRel || "");
	if (fromLibs) {
		return `require(script.Parent:WaitForChild(${luauString(className)}))`;
	}
	if (fromServices || fromStarter) {
		return `require(game:GetService("ReplicatedStorage"):WaitForChild("Shared"):WaitForChild("Libs"):WaitForChild(${luauString(className)}))`;
	}
	// Default: Shared libs via ReplicatedStorage (safe for unknown tree positions).
	return `require(game:GetService("ReplicatedStorage"):WaitForChild("Shared"):WaitForChild("Libs"):WaitForChild(${luauString(className)}))`;
}

function emitRequires(sourceRel) {
	if (externalClassRefs.size === 0) return [];
	const names = [...externalClassRefs].sort();
	return names.map((n) => `local ${ident(n)} = ${requireExprFor(n, sourceRel)}`);
}

function emitIdentExpr(node) {
	if (node.name === "this") return "self";
	if (node.name === "System") return "System";
	// Qualify static fields of the enclosing class (DEV_CLOSE → EnvironmentGate.DEV_CLOSE)
	if (currentClassName && currentStaticFields.has(node.name)) {
		return `${ident(currentClassName)}.${ident(node.name)}`;
	}
	return ident(node.name);
}

function emitMemberCallExpr(node) {
	if (emitExpr(node.callee.object) === "System.out" && node.callee.name === "println") {
		const args = node.args.map(emitExpr).join(", ");
		return `print(${args})`;
	}
	if (node.callee.object.kind === "ident" && node.callee.object.name === "Math") {
		const mathMap = {
			max: "math.max",
			min: "math.min",
			abs: "math.abs",
			floor: "math.floor",
			ceil: "math.ceil",
			sqrt: "math.sqrt",
			pow: "math.pow",
		};
		const mapped = mathMap[node.callee.name] || `math.${node.callee.name}`;
		return `${mapped}(${node.args.map(emitExpr).join(", ")})`;
	}
	const obj = emitExpr(node.callee.object);
	const argExprs = node.args.map(emitExpr);
	const args = argExprs.join(", ");
	const name = ident(node.callee.name);
	// Java String.equals(x) → Luau == ; String.length() → #
	if (name === "equals" && argExprs.length === 1) {
		return `(${obj} == ${argExprs[0]})`;
	}
	if (name === "length" && argExprs.length === 0) {
		return `#(${obj})`;
	}
	if (node.callee.object.kind === "ident" && /^[A-Z]/.test(node.callee.object.name)) {
		return `${obj}.${name}(${args})`;
	}
	return `${obj}:${name}(${args})`;
}

function emitCallExpr(node) {
	if (node.callee.kind === "member") {
		return emitMemberCallExpr(node);
	}
	if (node.callee.kind === "ident") {
		const args = node.args.map(emitExpr).join(", ");
		const calleeName = node.callee.name;
		if (currentStaticMethods.has(calleeName) && currentClassName) {
			return `${ident(currentClassName)}.${ident(calleeName)}(${args})`;
		}
		// Bare instance method call (Java allows omitting this.) → self:method(...)
		if (currentInstanceMethods.has(calleeName)) {
			return `self:${ident(calleeName)}(${args})`;
		}
		return `${ident(calleeName)}(${args})`;
	}
	return `${emitExpr(node.callee)}(${node.args.map(emitExpr).join(", ")})`;
}

function emitBinaryExpr(node) {
	const left = emitExpr(node.left);
	const right = emitExpr(node.right);
	if (node.op === "+") {
		if (isStringy(node.left) || isStringy(node.right) || node.left.kind === "string" || node.right.kind === "string") {
			const wrapped = (n, s) => (n.kind === "string" || n.kind === "number" ? s : `tostring(${s})`);
			return `(${wrapped(node.left, left)} .. ${wrapped(node.right, right)})`;
		}
	}
	const opMap = { "==": "==", "!=": "~=", "&&": "and", "||": "or" };
	const op = opMap[node.op] || node.op;
	if (op === "and" || op === "or") {
		return `(${left} ${op} ${right})`;
	}
	return `(${left} ${op} ${right})`;
}

function emitExpr(node) {
	if (!node) return "nil";
	switch (node.kind) {
		case "number":
			return node.value;
		case "string":
			return luauString(node.value);
		case "boolean":
			return node.value ? "true" : "false";
		case "null":
			return "nil";
		case "this":
			return "self";
		case "ident":
			return emitIdentExpr(node);
		case "member": {
			const object = emitExpr(node.object);
			if (object === "System" && node.name === "out") {
				return "System.out";
			}
			return `${object}.${ident(node.name)}`;
		}
		case "call":
			return emitCallExpr(node);
		case "new": {
			const args = node.args.map(emitExpr).join(", ");
			const typeName = ident(node.typeName.split(".").pop());
			noteExternalClass(node.typeName);
			return `${typeName}.new(${args})`;
		}
		case "newArray": {
			return "{}";
		}
		case "index":
			return `${emitExpr(node.object)}[${emitExpr(node.index)} + 1]`;
		case "unary":
			if (node.op === "!") return `(not ${emitExpr(node.argument)})`;
			return `(${node.op}${emitExpr(node.argument)})`;
		case "binary":
			return emitBinaryExpr(node);
		case "assign": {
			const left = emitExpr(node.left);
			const right = emitExpr(node.right);
			if (node.op === "=") return `${left} = ${right}`;
			return `${left} ${node.op} ${right}`;
		}
		case "update": {
			const arg = emitExpr(node.argument);
			const delta = node.op === "++" ? "+ 1" : "- 1";
			return `(function() ${arg} = ${arg} ${delta}; return ${arg} end)()`;
		}
		default:
			return "nil";
	}
}

function emitBlock(nodes, indent) {
	const pad = padOf(indent);
	const lines = [];
	for (const stmt of nodes || []) {
		const emitted = emitStmt(stmt, indent);
		if (emitted) {
			for (const line of emitted.split("\n")) {
				if (line.length > 0) lines.push(line);
			}
		}
	}
	if (lines.length === 0) {
		return `${pad}-- empty`;
	}
	return lines.join("\n");
}

function emitExprStmt(expr, pad) {
	if (expr.kind === "assign") {
		return `${pad}${emitExpr(expr)}`;
	}
	if (expr.kind === "update") {
		const arg = emitExpr(expr.argument);
		const delta = expr.op === "++" ? "+ 1" : "- 1";
		return `${pad}${arg} = ${arg} ${delta}`;
	}
	return `${pad}${emitExpr(expr)}`;
}

function emitForStmt(node, indent) {
	const pad = padOf(indent);
	const parts = [];
	if (node.init) {
		if (node.init.kind === "var") {
			parts.push(
				`${pad}local ${ident(node.init.name)} = ${node.init.value ? emitExpr(node.init.value) : "nil"}`,
			);
		} else {
			parts.push(`${pad}${emitExpr(node.init)}`);
		}
	}
	parts.push(`${pad}while ${node.test ? emitExpr(node.test) : "true"} do`);
	parts.push(emitStmt(node.body, indent + 1));
	if (node.update) {
		if (node.update.kind === "update") {
			const arg = emitExpr(node.update.argument);
			const delta = node.update.op === "++" ? "+ 1" : "- 1";
			parts.push(`${padOf(indent + 1)}${arg} = ${arg} ${delta}`);
		} else {
			parts.push(`${padOf(indent + 1)}${emitExpr(node.update)}`);
		}
	}
	parts.push(`${pad}end`);
	return parts.join("\n");
}

function emitStmt(node, indent) {
	const pad = padOf(indent);
	if (!node) return "";
	switch (node.kind) {
		case "empty":
			return "";
		case "block":
			return emitBlock(node.body, indent);
		case "var": {
			const value = node.value ? emitExpr(node.value) : "nil";
			return `${pad}local ${ident(node.name)} = ${value}`;
		}
		case "expr":
			return emitExprStmt(node.expr, pad);
		case "if": {
			let out = `${pad}if ${emitExpr(node.test)} then\n${emitStmt(node.consequent, indent + 1)}`;
			if (node.alternate) {
				out += `\n${pad}else\n${emitStmt(node.alternate, indent + 1)}`;
			}
			out += `\n${pad}end`;
			return out;
		}
		case "while":
			return `${pad}while ${emitExpr(node.test)} do\n${emitStmt(node.body, indent + 1)}\n${pad}end`;
		case "for":
			return emitForStmt(node, indent);
		case "forEach":
			return `${pad}for _, ${ident(node.name || "item")} in ipairs(${emitExpr(node.iter)}) do\n${emitStmt(node.body, indent + 1)}\n${pad}end`;
		case "return":
			return node.value ? `${pad}return ${emitExpr(node.value)}` : `${pad}return`;
		case "break":
			return `${pad}break`;
		case "continue":
			return `${pad}-- continue not supported; use nested if`;
		case "throw":
			return `${pad}error(${emitExpr(node.value)})`;
		default:
			return "";
	}
}

function emitMethod(member, className, indent) {
	const pad = padOf(indent);
	const isStatic = member.static || member.kind === "constructor";
	const params = member.params.map((p) => ident(p.name));
	if (member.kind === "constructor") {
		const body = [
			`${pad}${INDENT_UNIT}local self = setmetatable({}, ${ident(className)})`,
			emitBlock(member.body, indent + 1).replace(/self\./g, "self."),
			`${pad}${INDENT_UNIT}return self`,
		].join("\n");
		return `${pad}function ${ident(className)}.new(${params.join(", ")})\n${body}\n${pad}end`;
	}
	if (isStatic) {
		return `${pad}function ${ident(className)}.${ident(member.name)}(${params.join(", ")})\n${emitBlock(member.body, indent + 1)}\n${pad}end`;
	}
	return `${pad}function ${ident(className)}:${ident(member.name)}(${params.join(", ")})\n${emitBlock(member.body, indent + 1)}\n${pad}end`;
}

function emitClass(cls) {
	const name = ident(cls.name);
	const previousClass = currentClassName;
	const previousStatics = currentStaticMethods;
	const previousFields = currentStaticFields;
	const previousInstance = currentInstanceMethods;
	currentClassName = cls.name;
	currentStaticMethods = new Set(
		cls.members.filter((m) => m.kind === "method" && m.static).map((m) => m.name),
	);
	currentStaticFields = new Set(
		cls.members.filter((m) => m.kind === "field" && m.static).map((m) => m.name),
	);
	currentInstanceMethods = new Set(
		cls.members.filter((m) => m.kind === "method" && !m.static).map((m) => m.name),
	);
	const lines = [];
	lines.push(`local ${name} = {}`);
	lines.push(`${name}.__index = ${name}`);
	lines.push("");

	for (const member of cls.members) {
		if (member.kind === "field") {
			const value = member.value ? emitExpr(member.value) : "nil";
			if (member.static) {
				lines.push(`${name}.${ident(member.name)} = ${value}`);
			}
		}
	}

	const hasCtor = cls.members.some((m) => m.kind === "constructor");
	if (!hasCtor) {
		const ctorLines = [
			`function ${name}.new()`,
			`${INDENT_UNIT}local self = setmetatable({}, ${name})`,
		];
		for (const member of cls.members) {
			if (member.kind === "field" && !member.static) {
				const value = member.value ? emitExpr(member.value) : "nil";
				ctorLines.push(`${INDENT_UNIT}self.${ident(member.name)} = ${value}`);
			}
		}
		ctorLines.push(`${INDENT_UNIT}return self`, "end", "");
		lines.push(...ctorLines);
	}

	for (const member of cls.members) {
		if (member.kind === "method" || member.kind === "constructor") {
			lines.push(emitMethod(member, cls.name, 0));
			lines.push("");
		} else if (member.kind === "class") {
			lines.push(emitClass(member));
		}
	}

	currentClassName = previousClass;
	currentStaticMethods = previousStatics;
	currentStaticFields = previousFields;
	currentInstanceMethods = previousInstance;
	return lines.join("\n");
}

function emitFile(ast, sourceRel) {
	const classes = (ast.body || []).filter((n) => n.kind === "class");
	const header = [
		`-- Compiled from Java: ${sourceRel}`,
		"-- Generated by the Raise Your Pets Java -> Luau compiler (not hardcoded output)",
		"",
	];
	if (classes.length === 0) {
		return header.concat(["return {}"]).join("\n") + "\n";
	}

	externalClassRefs = new Set();
	walkCollectRefs(ast);
	for (const cls of classes) {
		externalClassRefs.delete(cls.name);
	}

	const requireLines = emitRequires(sourceRel);
	const parts = classes.map(emitClass);
	const last = classes[classes.length - 1];
	parts.push(`return ${ident(last.name)}`);

	const body = [];
	if (requireLines.length > 0) {
		body.push(...requireLines, "");
	}
	body.push(...parts);

	return header.join("\n") + body.join("\n") + "\n";
}

module.exports = { emitFile, emitExpr };
