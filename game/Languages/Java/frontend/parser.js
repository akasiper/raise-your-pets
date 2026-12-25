"use strict";

class ParseError extends Error {
	constructor(token, message) {
		super(`${token.fileName || "input"}:${token.line}:${token.col}: ${message}`);
		this.name = "ParseError";
	}
}

function parse(tokens) {
	let i = 0;
	const peek = () => tokens[i];
	const consume = () => tokens[i++];
	const atKw = (value) => peek().type === "keyword" && peek().value === value;
	const atPunct = (value) => peek().type === "punct" && peek().value === value;
	const atIdent = () => peek().type === "ident";

	const expectPunct = (value) => {
		if (!atPunct(value)) {
			throw new ParseError(peek(), `expected '${value}' but got '${peek().value}'`);
		}
		return consume();
	};

	const expectIdent = () => {
		if (!atIdent()) {
			throw new ParseError(peek(), `expected identifier but got '${peek().value}'`);
		}
		return consume().value;
	};

	const skipBalanced = (open, close) => {
		expectPunct(open);
		let depth = 1;
		while (peek().type !== "eof" && depth > 0) {
			if (atPunct(open)) depth += 1;
			else if (atPunct(close)) depth -= 1;
			consume();
		}
	};

	const skipModifiers = () => {
		const mods = [];
		while (
			atKw("public") ||
			atKw("private") ||
			atKw("protected") ||
			atKw("static") ||
			atKw("final") ||
			atKw("abstract") ||
			atKw("synchronized") ||
			atKw("native") ||
			atKw("transient") ||
			atKw("volatile") ||
			atKw("strictfp")
		) {
			mods.push(consume().value);
		}
		return mods;
	};

	const skipAnnotations = () => {
		while (atPunct("@")) {
			consume();
			if (atIdent()) consume();
			if (atPunct("(")) {
				let depth = 0;
				do {
					if (atPunct("(")) depth += 1;
					if (atPunct(")")) depth -= 1;
					consume();
				} while (depth > 0 && peek().type !== "eof");
			}
		}
	};

	const parseType = () => {
		if (
			atKw("void") ||
			atKw("int") ||
			atKw("long") ||
			atKw("short") ||
			atKw("byte") ||
			atKw("boolean") ||
			atKw("double") ||
			atKw("float") ||
			atKw("char")
		) {
			let name = consume().value;
			while (atPunct("[")) {
				consume();
				expectPunct("]");
				name += "[]";
			}
			return name;
		}
		if (!atIdent()) {
			throw new ParseError(peek(), `expected type, got '${peek().value}'`);
		}
		let name = consume().value;
		while (atPunct(".")) {
			consume();
			name += "." + expectIdent();
		}
		if (atPunct("<")) {
			let depth = 0;
			do {
				if (atPunct("<")) depth += 1;
				if (atPunct(">")) depth -= 1;
				consume();
			} while (depth > 0 && peek().type !== "eof");
		}
		while (atPunct("[")) {
			consume();
			expectPunct("]");
			name += "[]";
		}
		return name;
	};

	const parseArgs = () => {
		expectPunct("(");
		const args = [];
		if (!atPunct(")")) {
			args.push(parseExpression());
			while (atPunct(",")) {
				consume();
				args.push(parseExpression());
			}
		}
		expectPunct(")");
		return args;
	};

	const parseSuffix = (expr) => {
		while (true) {
			if (atPunct(".")) {
				consume();
				const name = expectIdent();
				if (atPunct("(")) {
					expr = { kind: "call", callee: { kind: "member", object: expr, name }, args: parseArgs() };
				} else {
					expr = { kind: "member", object: expr, name };
				}
				continue;
			}
			if (atPunct("(") && (expr.kind === "ident" || expr.kind === "member")) {
				expr = { kind: "call", callee: expr, args: parseArgs() };
				continue;
			}
			if (atPunct("[")) {
				consume();
				const index = parseExpression();
				expectPunct("]");
				expr = { kind: "index", object: expr, index };
				continue;
			}
			if (atPunct("++") || atPunct("--")) {
				const op = consume().value;
				expr = { kind: "update", op, prefix: false, argument: expr };
				continue;
			}
			break;
		}
		return expr;
	};

	const parsePrimary = () => {
		const t = peek();
		if (t.type === "number") {
			consume();
			return { kind: "number", value: t.value };
		}
		if (t.type === "string") {
			consume();
			return { kind: "string", value: t.value };
		}
		if (t.type === "boolean") {
			consume();
			return { kind: "boolean", value: t.value === "true" };
		}
		if (t.type === "null") {
			consume();
			return { kind: "null" };
		}
		if (atKw("this")) {
			consume();
			return parseSuffix({ kind: "this" });
		}
		if (atKw("new")) {
			consume();
			const typeName = parseType().replace(/\[\]$/g, "");
			if (atPunct("[")) {
				const sizes = [];
				while (atPunct("[")) {
					consume();
					sizes.push(atPunct("]") ? { kind: "number", value: "0" } : parseExpression());
					expectPunct("]");
				}
				return { kind: "newArray", typeName, sizes };
			}
			const args = atPunct("(") ? parseArgs() : [];
			return parseSuffix({ kind: "new", typeName, args });
		}
		if (atPunct("(")) {
			consume();
			if (
				atKw("int") ||
				atKw("long") ||
				atKw("double") ||
				atKw("float") ||
				atKw("boolean") ||
				atKw("char") ||
				atKw("byte") ||
				atKw("short") ||
				atKw("void") ||
				(atIdent() && tokens[i + 1] && tokens[i + 1].type === "punct" && tokens[i + 1].value === ")")
			) {
				parseType();
				expectPunct(")");
				return parseUnary();
			}
			const expr = parseExpression();
			expectPunct(")");
			return parseSuffix(expr);
		}
		if (atIdent()) {
			const name = consume().value;
			return parseSuffix({ kind: "ident", name });
		}
		throw new ParseError(t, `unexpected token '${t.value}' in expression`);
	};

	const parseUnary = () => {
		if (atPunct("!") || atPunct("-") || atPunct("+") || atPunct("++") || atPunct("--")) {
			const op = consume().value;
			if (op === "++" || op === "--") {
				return { kind: "update", op, prefix: true, argument: parseUnary() };
			}
			return { kind: "unary", op, argument: parseUnary() };
		}
		return parsePrimary();
	};

	const parseBinary = (higher, ops) => {
		let left = higher();
		while (ops.includes(peek().value) && peek().type === "punct") {
			const op = consume().value;
			left = { kind: "binary", op, left, right: higher() };
		}
		return left;
	};

	const parseMul = () => parseBinary(parseUnary, ["*", "/", "%"]);
	const parseAdd = () => parseBinary(parseMul, ["+", "-"]);
	const parseShift = () => parseBinary(parseAdd, ["<<", ">>"]);
	const parseCmp = () => parseBinary(parseShift, ["<", ">", "<=", ">="]);
	const parseEq = () => parseBinary(parseCmp, ["==", "!="]);
	const parseAnd = () => parseBinary(parseEq, ["&&"]);
	const parseOr = () => parseBinary(parseAnd, ["||"]);

	const parseAssignment = () => {
		const left = parseOr();
		if (["=", "+=", "-=", "*=", "/=", "%="].includes(peek().value) && peek().type === "punct") {
			const op = consume().value;
			return { kind: "assign", op, left, right: parseAssignment() };
		}
		return left;
	};

	const parseExpression = () => parseAssignment();

	const parseBlock = () => {
		expectPunct("{");
		const body = [];
		while (!atPunct("}") && peek().type !== "eof") {
			body.push(parseStatement());
		}
		expectPunct("}");
		return { kind: "block", body };
	};

	const isTypeStart = () =>
		atKw("int") ||
		atKw("long") ||
		atKw("short") ||
		atKw("byte") ||
		atKw("boolean") ||
		atKw("double") ||
		atKw("float") ||
		atKw("char") ||
		atKw("void") ||
		atIdent();

	const parseOptionalTypeThenIdent = () => {
		const saved = i;
		try {
			skipModifiers();
			const type = parseType();
			if (atIdent()) {
				const name = consume().value;
				return { type, name };
			}
		} catch {
			// fall through to expression
		}
		i = saved;
		return null;
	};

	const parseStatement = () => {
		skipAnnotations();
		if (atPunct(";")) {
			consume();
			return { kind: "empty" };
		}
		if (atKw("if")) {
			consume();
			expectPunct("(");
			const test = parseExpression();
			expectPunct(")");
			const consequent = parseStatement();
			let alternate = null;
			if (atKw("else")) {
				consume();
				alternate = parseStatement();
			}
			return { kind: "if", test, consequent, alternate };
		}
		if (atKw("while")) {
			consume();
			expectPunct("(");
			const test = parseExpression();
			expectPunct(")");
			return { kind: "while", test, body: parseStatement() };
		}
		if (atKw("for")) {
			consume();
			expectPunct("(");
			let init = null;
			if (!atPunct(";")) {
				const decl = parseOptionalTypeThenIdent();
				if (decl) {
					let value = null;
					if (atPunct("=")) {
						consume();
						value = parseExpression();
					}
					init = { kind: "var", type: decl.type, name: decl.name, value };
				} else {
					init = parseExpression();
				}
			}
			if (atPunct(";")) {
				consume();
				const test = atPunct(";") ? { kind: "boolean", value: true } : parseExpression();
				expectPunct(";");
				const update = atPunct(")") ? null : parseExpression();
				expectPunct(")");
				return { kind: "for", init, test, update, body: parseStatement() };
			}
			if (atPunct(":")) {
				consume();
				const iter = parseExpression();
				expectPunct(")");
				return { kind: "forEach", name: init && init.name, iter, body: parseStatement() };
			}
			throw new ParseError(peek(), "invalid for-loop");
		}
		if (atKw("return")) {
			consume();
			const value = atPunct(";") ? null : parseExpression();
			expectPunct(";");
			return { kind: "return", value };
		}
		if (atKw("break")) {
			consume();
			expectPunct(";");
			return { kind: "break" };
		}
		if (atKw("continue")) {
			consume();
			expectPunct(";");
			return { kind: "continue" };
		}
		if (atKw("throw")) {
			consume();
			const value = parseExpression();
			expectPunct(";");
			return { kind: "throw", value };
		}
		if (atKw("try")) {
			const body = parseBlock();
			while (atKw("catch")) {
				consume();
				skipBalanced("(", ")");
				parseBlock();
			}
			if (atKw("finally")) {
				consume();
				parseBlock();
			}
			return body;
		}
		if (atPunct("{")) {
			return parseBlock();
		}

		const decl = parseOptionalTypeThenIdent();
		if (decl) {
			let value = null;
			if (atPunct("=")) {
				consume();
				value = parseExpression();
			}
			expectPunct(";");
			return { kind: "var", type: decl.type, name: decl.name, value };
		}

		const expr = parseExpression();
		expectPunct(";");
		return { kind: "expr", expr };
	};

	const parseParams = () => {
		expectPunct("(");
		const params = [];
		if (!atPunct(")")) {
			while (true) {
				skipModifiers();
				if (atPunct("...")) consume();
				const type = parseType();
				const name = expectIdent();
				params.push({ type, name });
				if (!atPunct(",")) break;
				consume();
			}
		}
		expectPunct(")");
		return params;
	};

	const parseClassBody = (className) => {
		expectPunct("{");
		const members = [];
		while (!atPunct("}") && peek().type !== "eof") {
			skipAnnotations();
			const mods = skipModifiers();
			if (atKw("class")) {
				members.push(parseClass());
				continue;
			}
			if (atPunct("{")) {
				members.push({ kind: "initBlock", static: mods.includes("static"), body: parseBlock().body });
				continue;
			}
			const typeOrName = parseType();
			if (atPunct("(") && typeOrName === className) {
				const params = parseParams();
				if (atKw("throws")) {
					consume();
					parseType();
					while (atPunct(",")) {
						consume();
						parseType();
					}
				}
				const body = atPunct(";") ? (consume(), []) : parseBlock().body;
				members.push({
					kind: "constructor",
					name: className,
					params,
					body,
					static: false,
				});
				continue;
			}
			const name = expectIdent();
			if (atPunct("(")) {
				i -= 1;
				const methodName = consume().value;
				const params = parseParams();
				if (atKw("throws")) {
					consume();
					parseType();
					while (atPunct(",")) {
						consume();
						parseType();
					}
				}
				const body = atPunct(";") ? (consume(), []) : parseBlock().body;
				members.push({
					kind: "method",
					name: methodName,
					returnType: typeOrName,
					params,
					body,
					static: mods.includes("static"),
				});
				continue;
			}
			let value = null;
			if (atPunct("=")) {
				consume();
				value = parseExpression();
			}
			expectPunct(";");
			members.push({
				kind: "field",
				name,
				type: typeOrName,
				value,
				static: mods.includes("static"),
			});
		}
		expectPunct("}");
		return members;
	};

	const parseClass = () => {
		skipAnnotations();
		const mods = skipModifiers();
		if (!atKw("class") && !atKw("interface") && !atKw("enum")) {
			throw new ParseError(peek(), "expected class");
		}
		const kindKw = consume().value;
		const name = expectIdent();
		if (atKw("extends")) {
			consume();
			parseType();
		}
		if (atKw("implements")) {
			consume();
			parseType();
			while (atPunct(",")) {
				consume();
				parseType();
			}
		}
		if (kindKw === "enum") {
			expectPunct("{");
			while (!atPunct("}") && peek().type !== "eof") consume();
			expectPunct("}");
			return { kind: "class", name, members: [], static: mods.includes("static") };
		}
		const members = parseClassBody(name);
		return { kind: "class", name, members, static: mods.includes("static") };
	};

	const body = [];
	while (peek().type !== "eof") {
		if (atKw("package")) {
			consume();
			while (!atPunct(";")) consume();
			expectPunct(";");
			continue;
		}
		if (atKw("import")) {
			consume();
			while (!atPunct(";")) consume();
			expectPunct(";");
			continue;
		}
		if (atPunct(";")) {
			consume();
			continue;
		}
		body.push(parseClass());
	}

	return { kind: "file", body };
}

module.exports = { parse, ParseError };
