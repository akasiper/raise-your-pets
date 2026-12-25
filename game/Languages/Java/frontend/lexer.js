"use strict";

const KEYWORDS = new Set([
	"abstract",
	"assert",
	"boolean",
	"break",
	"byte",
	"case",
	"catch",
	"char",
	"class",
	"const",
	"continue",
	"default",
	"do",
	"double",
	"else",
	"enum",
	"extends",
	"false",
	"final",
	"finally",
	"float",
	"for",
	"if",
	"implements",
	"import",
	"instanceof",
	"int",
	"interface",
	"long",
	"native",
	"new",
	"null",
	"package",
	"private",
	"protected",
	"public",
	"return",
	"short",
	"static",
	"strictfp",
	"super",
	"switch",
	"synchronized",
	"this",
	"throw",
	"throws",
	"transient",
	"true",
	"try",
	"void",
	"volatile",
	"while",
]);

const TWO_CHAR = new Set(["==", "!=", "<=", ">=", "&&", "||", "++", "--", "+=", "-=", "*=", "/=", "%=", "<<", ">>"]);

function isIdentStart(ch) {
	return /[A-Za-z_$]/.test(ch);
}

function isIdentPart(ch) {
	return /[A-Za-z0-9_$]/.test(ch);
}

function tokenize(source, fileName) {
	const tokens = [];
	let i = 0;
	const src = source.replace(/^\uFEFF/, "");
	let line = 1;
	let col = 1;

	const push = (type, value, startLine, startCol) => {
		tokens.push({ type, value, line: startLine, col: startCol, fileName });
	};

	while (i < src.length) {
		const ch = src[i];
		if (ch === "\n") {
			i += 1;
			line += 1;
			col = 1;
			continue;
		}
		if (ch === " " || ch === "\t" || ch === "\r") {
			i += 1;
			col += 1;
			continue;
		}
		if (ch === "/" && src[i + 1] === "/") {
			while (i < src.length && src[i] !== "\n") {
				i += 1;
			}
			continue;
		}
		if (ch === "/" && src[i + 1] === "*") {
			i += 2;
			col += 2;
			while (i < src.length && !(src[i] === "*" && src[i + 1] === "/")) {
				if (src[i] === "\n") {
					line += 1;
					col = 1;
				} else {
					col += 1;
				}
				i += 1;
			}
			i += 2;
			col += 2;
			continue;
		}

		const startLine = line;
		const startCol = col;

		if (ch === '"' || ch === "'") {
			const quote = ch;
			let value = "";
			i += 1;
			col += 1;
			while (i < src.length && src[i] !== quote) {
				if (src[i] === "\\") {
					const next = src[i + 1];
					const map = { n: "\n", t: "\t", r: "\r", '"': '"', "'": "'", "\\": "\\" };
					value += map[next] !== undefined ? map[next] : next;
					i += 2;
					col += 2;
					continue;
				}
				value += src[i];
				i += 1;
				col += 1;
			}
			i += 1;
			col += 1;
			push("string", value, startLine, startCol);
			continue;
		}

		if (/[0-9]/.test(ch)) {
			let value = "";
			while (i < src.length && /[0-9.]/.test(src[i])) {
				value += src[i];
				i += 1;
				col += 1;
			}
			push("number", value, startLine, startCol);
			continue;
		}

		if (isIdentStart(ch)) {
			let value = "";
			while (i < src.length && isIdentPart(src[i])) {
				value += src[i];
				i += 1;
				col += 1;
			}
			if (KEYWORDS.has(value)) {
				if (value === "true" || value === "false") {
					push("boolean", value, startLine, startCol);
				} else if (value === "null") {
					push("null", value, startLine, startCol);
				} else {
					push("keyword", value, startLine, startCol);
				}
			} else {
				push("ident", value, startLine, startCol);
			}
			continue;
		}

		const two = src.slice(i, i + 2);
		if (TWO_CHAR.has(two)) {
			push("punct", two, startLine, startCol);
			i += 2;
			col += 2;
			continue;
		}

		push("punct", ch, startLine, startCol);
		i += 1;
		col += 1;
	}

	tokens.push({ type: "eof", value: "", line, col, fileName });
	return tokens;
}

module.exports = { tokenize, KEYWORDS };
