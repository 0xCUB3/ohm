import path from "node:path";

const FORBIDDEN_WORDS = new Set([
    "helper",
    "helpers",
    "util",
    "utils",
    "manager",
    "codes",
    "policy",
    "rules",
    "mapping",
]);

const PASCAL_CASE_PATTERN = /^[A-Z][A-Za-z0-9]*$/;

/**
 * @param {string} baseName
 * @returns {string[]}
 */
function splitWords(baseName) {
    return baseName
        .replace(/([a-z0-9])([A-Z])/g, "$1 $2")
        .replace(/([A-Z]+)([A-Z][a-z])/g, "$1 $2")
        .split(/[-_.\s]+/)
        .filter(Boolean)
        .map((word) => word.toLowerCase());
}

/**
 * @param {string} fileName
 * @returns {string}
 */
function stripExtension(fileName) {
    if (fileName.endsWith(".svelte.ts")) {
        return fileName.slice(0, -".svelte.ts".length);
    }
    if (fileName.endsWith(".ts")) {
        return fileName.slice(0, -".ts".length);
    }
    if (fileName.endsWith(".svelte")) {
        return fileName.slice(0, -".svelte".length);
    }
    return path.parse(fileName).name;
}

/**
 * @param {any[]} statements
 * @returns {string[]}
 */
function moduleClassNames(statements) {
    /** @type {string[]} */
    const names = [];
    for (const statement of statements) {
        if (statement.type === "ClassDeclaration" && statement.id?.name) {
            names.push(statement.id.name);
        } else if (
            (statement.type === "ExportNamedDeclaration" || statement.type === "ExportDefaultDeclaration") &&
            statement.declaration?.type === "ClassDeclaration" &&
            statement.declaration.id?.name
        ) {
            names.push(statement.declaration.id.name);
        }
    }
    return names;
}

/** @type {import("eslint").Rule.RuleModule} */
export default {
    meta: {
        type: "problem",
        docs: {
            description: "Enforce Ohm file naming conventions for classes, Svelte components, and forbidden names.",
        },
        schema: [],
        messages: {
            forbiddenWord:
                "Rename '{{fileName}}' to remove '{{word}}'. Name the domain object instead of a generic bucket.",
            classFileName:
                "Rename '{{fileName}}' to '{{className}}.ts' or '{{className}}.svelte.ts' to match the class it declares.",
            sveltePascalCase: "Rename '{{fileName}}' to PascalCase.",
        },
    },
    create(context) {
        return {
            Program(node) {
                const filename = context.filename;
                if (!filename || filename === "<input>" || filename === "<text>") {
                    return;
                }

                const fileName = path.basename(filename);
                const baseName = stripExtension(fileName);

                const forbidden = splitWords(baseName).find((word) => FORBIDDEN_WORDS.has(word));
                if (forbidden !== undefined) {
                    context.report({
                        node,
                        messageId: "forbiddenWord",
                        data: { fileName, word: forbidden },
                    });
                    return;
                }

                if (fileName.endsWith(".svelte")) {
                    if (!PASCAL_CASE_PATTERN.test(baseName)) {
                        context.report({
                            node,
                            messageId: "sveltePascalCase",
                            data: { fileName },
                        });
                    }
                    return;
                }

                if (fileName.endsWith(".ts") && !fileName.endsWith(".d.ts")) {
                    const classes = moduleClassNames(node.body);
                    const mismatched = classes.find(
                        (className) => fileName !== `${className}.ts` && fileName !== `${className}.svelte.ts`,
                    );
                    if (mismatched !== undefined) {
                        context.report({
                            node,
                            messageId: "classFileName",
                            data: { fileName, className: mismatched },
                        });
                    }
                }
            },
        };
    },
};
