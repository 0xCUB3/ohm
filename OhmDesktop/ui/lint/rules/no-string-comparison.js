const EQUALITY_OPERATORS = new Set(["===", "!==", "==", "!="]);

/**
 * @param {any} expression
 * @returns {boolean}
 */
function isStringLiteral(expression) {
    if (expression.type === "Literal" && typeof expression.value === "string") {
        return true;
    }
    return expression.type === "TemplateLiteral" && expression.expressions.length === 0;
}

/**
 * @param {any} expression
 * @returns {boolean}
 */
function isTypeofExpression(expression) {
    return expression.type === "UnaryExpression" && expression.operator === "typeof";
}

/** @type {import("eslint").Rule.RuleModule} */
export default {
    meta: {
        type: "problem",
        docs: {
            description: "Disallow equality comparisons against string literals except typeof checks.",
        },
        schema: [],
        messages: {
            noStringComparison:
                "Compare typed values instead of raw string literals. Use a self-describing fixed-set class or enum.",
        },
    },
    create(context) {
        return {
            BinaryExpression(node) {
                if (!EQUALITY_OPERATORS.has(node.operator)) {
                    return;
                }
                const leftIsString = isStringLiteral(node.left);
                const rightIsString = isStringLiteral(node.right);
                if (!leftIsString && !rightIsString) {
                    return;
                }
                if (
                    (leftIsString && isTypeofExpression(node.right)) ||
                    (rightIsString && isTypeofExpression(node.left))
                ) {
                    return;
                }
                context.report({ node, messageId: "noStringComparison" });
            },
        };
    },
};
