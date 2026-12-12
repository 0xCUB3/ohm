/**
 * @param {any} scriptNode
 * @returns {boolean}
 */
function isModuleScript(scriptNode) {
    const attributes = scriptNode.startTag?.attributes ?? [];
    for (const attribute of attributes) {
        if (attribute.type !== "SvelteAttribute") {
            continue;
        }
        const name = attribute.key?.name;
        if (name === "module") {
            return true;
        }
        if (
            name === "context" &&
            attribute.value?.length === 1 &&
            attribute.value[0].type === "SvelteLiteral" &&
            attribute.value[0].value === "module"
        ) {
            return true;
        }
    }
    return false;
}

/**
 * @param {any} statement
 * @returns {boolean}
 */
function isAllowedInModuleScript(statement) {
    if (
        statement.type === "ImportDeclaration" ||
        statement.type === "TSInterfaceDeclaration" ||
        statement.type === "TSTypeAliasDeclaration" ||
        statement.type === "TSEnumDeclaration"
    ) {
        return true;
    }
    if (statement.type === "ExportAllDeclaration") {
        return statement.exportKind === "type";
    }
    if (statement.type === "ExportNamedDeclaration") {
        if (statement.exportKind === "type") {
            return true;
        }
        if (statement.declaration) {
            return (
                statement.declaration.type === "TSInterfaceDeclaration" ||
                statement.declaration.type === "TSTypeAliasDeclaration" ||
                statement.declaration.type === "TSEnumDeclaration"
            );
        }
        return (
            statement.specifiers.length > 0 &&
            statement.specifiers.every((/** @type {any} */ specifier) => specifier.exportKind === "type")
        );
    }
    return false;
}

/**
 * @param {any} callee
 * @returns {string | null}
 */
function effectCallName(callee) {
    if (callee.type === "Identifier" && callee.name === "$effect") {
        return "$effect";
    }
    if (
        callee.type === "MemberExpression" &&
        !callee.computed &&
        callee.object.type === "Identifier" &&
        callee.object.name === "$effect" &&
        callee.property.type === "Identifier" &&
        (callee.property.name === "pre" || callee.property.name === "root")
    ) {
        return `$effect.${callee.property.name}`;
    }
    return null;
}

/** @type {import("eslint").Rule.RuleModule} */
export default {
    meta: {
        type: "problem",
        docs: {
            description:
                "Keep Svelte components thin: no functions, effects, multi-statement callbacks, or block handlers.",
        },
        schema: [],
        messages: {
            noFunctionDeclaration: "Do not declare functions in a Svelte component. Move behavior onto a class.",
            noEffect: "Do not call {{name}} in a Svelte component. Move effects onto a class.",
            noMultiStatementCallback:
                "Keep callbacks in a Svelte component to a single statement or expression. Move multi-step logic onto a class.",
            noBlockHandler:
                "Use an expression body in markup handlers (for example, () => target.handle()), not a block.",
            moduleScriptOnlyTypes:
                "<script module> may contain only imports, type declarations, and type exports. Move runtime logic to a class.",
        },
    },
    create(context) {
        let scriptDepth = 0;

        /**
         * @param {any} node
         */
        function checkScriptFunctionExpression(node) {
            if (scriptDepth > 0 && node.body.type === "BlockStatement" && node.body.body.length > 1) {
                context.report({ node, messageId: "noMultiStatementCallback" });
            }
        }

        return {
            SvelteScriptElement(node) {
                scriptDepth += 1;
                if (isModuleScript(node)) {
                    for (const statement of node.body) {
                        if (!isAllowedInModuleScript(statement)) {
                            context.report({ node: statement, messageId: "moduleScriptOnlyTypes" });
                        }
                    }
                }
            },
            "SvelteScriptElement:exit"() {
                scriptDepth -= 1;
            },
            FunctionDeclaration(node) {
                if (scriptDepth > 0) {
                    context.report({ node, messageId: "noFunctionDeclaration" });
                }
            },
            CallExpression(node) {
                if (scriptDepth === 0) {
                    return;
                }
                const name = effectCallName(node.callee);
                if (name !== null) {
                    context.report({ node, messageId: "noEffect", data: { name } });
                }
            },
            ArrowFunctionExpression: checkScriptFunctionExpression,
            FunctionExpression: checkScriptFunctionExpression,
            'SvelteAttribute ArrowFunctionExpression[body.type="BlockStatement"], SvelteDirective ArrowFunctionExpression[body.type="BlockStatement"]'(
                node,
            ) {
                if (scriptDepth === 0) {
                    context.report({ node, messageId: "noBlockHandler" });
                }
            },
        };
    },
};
