/**
 * @param {string} filename
 * @returns {boolean}
 */
function isExemptFile(filename) {
    const normalized = filename.replaceAll("\\", "/");
    return (
        normalized === "app/src/main.ts" || normalized.endsWith("/app/src/main.ts") || normalized.endsWith(".svelte")
    );
}

/**
 * @param {any} expression
 * @returns {any}
 */
function unwrapTypeExpressions(expression) {
    let current = expression;
    while (
        current &&
        (current.type === "TSAsExpression" ||
            current.type === "TSSatisfiesExpression" ||
            current.type === "TSTypeAssertion" ||
            current.type === "TSNonNullExpression")
    ) {
        current = current.expression;
    }
    return current;
}

/**
 * @param {any} expression
 * @returns {boolean}
 */
function isFunctionInitializer(expression) {
    const unwrapped = unwrapTypeExpressions(expression);
    return (
        unwrapped !== null &&
        unwrapped !== undefined &&
        (unwrapped.type === "ArrowFunctionExpression" || unwrapped.type === "FunctionExpression")
    );
}

/**
 * Whether an object or array literal holds a function anywhere inside it: a
 * table of closures, which is a set of cases that should each be an object.
 *
 * @param {any} expression
 * @returns {boolean}
 */
function holdsFunction(expression) {
    const unwrapped = unwrapTypeExpressions(expression);
    if (unwrapped === null || unwrapped === undefined) {
        return false;
    }
    if (unwrapped.type === "ObjectExpression") {
        return unwrapped.properties.some(
            (property) =>
                property.type === "Property" &&
                (property.method || isFunctionInitializer(property.value) || holdsFunction(property.value)),
        );
    }
    if (unwrapped.type === "ArrayExpression") {
        return unwrapped.elements.some((element) => isFunctionInitializer(element) || holdsFunction(element));
    }
    return false;
}

/** The statements a module may hold: what it imports, exports and declares. */
const DECLARATION_TYPES = new Set([
    "ImportDeclaration",
    "ExportNamedDeclaration",
    "ExportDefaultDeclaration",
    "ExportAllDeclaration",
    "VariableDeclaration",
    "ClassDeclaration",
    "FunctionDeclaration",
    "TSDeclareFunction",
    "TSTypeAliasDeclaration",
    "TSInterfaceDeclaration",
    "TSEnumDeclaration",
    "TSModuleDeclaration",
    "TSImportEqualsDeclaration",
    "EmptyStatement",
]);

/** @type {import("eslint").Rule.RuleModule} */
export default {
    meta: {
        type: "problem",
        docs: {
            description: "Disallow module-scope functions and mutable module-scope state in TypeScript files.",
        },
        schema: [],
        messages: {
            noModuleFunction:
                "Move module-level functions onto a class. Behavior belongs on an object, not a standalone function.",
            noModuleMutableState: "Do not keep mutable state at module scope ({{kind}}); move state onto a class.",
            noModuleClosureTable:
                "Do not keep functions in a module-level object or array. Make each entry an object with a method.",
            noModuleStatement:
                "Only main.ts runs statements at module scope. Move this into a method of the object that owns it.",
        },
    },
    create(context) {
        if (isExemptFile(context.filename)) {
            return {};
        }

        return {
            Program(node) {
                for (const statement of node.body) {
                    if (!DECLARATION_TYPES.has(statement.type)) {
                        context.report({ node: statement, messageId: "noModuleStatement" });
                        continue;
                    }

                    if (statement.type === "FunctionDeclaration") {
                        context.report({ node: statement, messageId: "noModuleFunction" });
                        continue;
                    }

                    if (statement.type === "ExportDefaultDeclaration") {
                        const declaration = statement.declaration;
                        if (declaration.type === "FunctionDeclaration" || isFunctionInitializer(declaration)) {
                            context.report({ node: statement, messageId: "noModuleFunction" });
                        }
                        continue;
                    }

                    const target =
                        statement.type === "ExportNamedDeclaration" && statement.declaration
                            ? statement.declaration
                            : statement;

                    if (target.type === "FunctionDeclaration") {
                        context.report({ node: statement, messageId: "noModuleFunction" });
                        continue;
                    }

                    if (target.type === "VariableDeclaration") {
                        if (target.kind === "let" || target.kind === "var") {
                            context.report({
                                node: target,
                                messageId: "noModuleMutableState",
                                data: { kind: target.kind },
                            });
                        }
                        for (const declarator of target.declarations) {
                            if (declarator.init && isFunctionInitializer(declarator.init)) {
                                context.report({ node: declarator, messageId: "noModuleFunction" });
                            }
                            if (declarator.init && holdsFunction(declarator.init)) {
                                context.report({ node: declarator, messageId: "noModuleClosureTable" });
                            }
                        }
                    }
                }
            },
        };
    },
};
