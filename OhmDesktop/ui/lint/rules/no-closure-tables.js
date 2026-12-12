/**
 * @param {any} expression
 * @returns {any}
 */
function withoutTypeWrappers(expression) {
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
function isFunction(expression) {
    const unwrapped = withoutTypeWrappers(expression);
    return (
        unwrapped !== null &&
        unwrapped !== undefined &&
        (unwrapped.type === "ArrowFunctionExpression" || unwrapped.type === "FunctionExpression")
    );
}

/**
 * Whether an object or array literal holds a function anywhere inside it.
 *
 * @param {any} expression
 * @returns {boolean}
 */
function holdsFunction(expression) {
    const unwrapped = withoutTypeWrappers(expression);
    if (unwrapped === null || unwrapped === undefined) {
        return false;
    }
    if (unwrapped.type === "ObjectExpression") {
        return unwrapped.properties.some(
            (property) =>
                property.type === "Property" &&
                (property.method || isFunction(property.value) || holdsFunction(property.value)),
        );
    }
    if (unwrapped.type === "ArrayExpression") {
        return unwrapped.elements.some((element) => isFunction(element) || holdsFunction(element));
    }
    return false;
}

/** @type {import("eslint").Rule.RuleModule} */
export default {
    meta: {
        type: "problem",
        docs: {
            description:
                "Disallow a class keeping a table of functions: each entry is a case that should be an object with a method.",
        },
        schema: [],
        messages: {
            closureTable:
                "Do not keep functions in a table on a class. Make each entry an object that carries its own behavior, as a fixed set's members do.",
        },
    },
    create(context) {
        return {
            PropertyDefinition(node) {
                if (node.value && holdsFunction(node.value)) {
                    context.report({ node, messageId: "closureTable" });
                }
            },
            AssignmentExpression(node) {
                const target = node.left;
                const assignsToThis = target.type === "MemberExpression" && target.object.type === "ThisExpression";
                if (assignsToThis && holdsFunction(node.right)) {
                    context.report({ node, messageId: "closureTable" });
                }
            },
        };
    },
};
