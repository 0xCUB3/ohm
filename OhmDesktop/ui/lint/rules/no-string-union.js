/**
 * @param {any} node
 * @returns {boolean}
 */
function isStringLiteralType(node) {
    if (node.type !== "TSLiteralType") {
        return false;
    }
    if (node.literal.type === "Literal" && typeof node.literal.value === "string") {
        return true;
    }
    return node.literal.type === "TemplateLiteral" && node.literal.expressions.length === 0;
}

/**
 * @param {any} node
 * @returns {boolean}
 */
function isNullishType(node) {
    return node.type === "TSNullKeyword" || node.type === "TSUndefinedKeyword";
}

/**
 * @param {any} unionNode
 * @returns {any[]}
 */
function flattenUnion(unionNode) {
    /** @type {any[]} */
    const members = [];
    for (const member of unionNode.types) {
        if (member.type === "TSUnionType") {
            members.push(...flattenUnion(member));
        } else {
            members.push(member);
        }
    }
    return members;
}

/**
 * @param {any} typeNode
 * @returns {boolean}
 */
function isStringLiteralUnion(typeNode) {
    if (!typeNode || typeNode.type !== "TSUnionType") {
        return false;
    }
    const members = flattenUnion(typeNode);
    let stringCount = 0;
    let nullishCount = 0;
    for (const member of members) {
        if (isStringLiteralType(member)) {
            stringCount += 1;
        } else if (isNullishType(member)) {
            nullishCount += 1;
        } else {
            return false;
        }
    }
    return stringCount >= 2 && stringCount + nullishCount === members.length;
}

/** @type {import("eslint").Rule.RuleModule} */
export default {
    meta: {
        type: "problem",
        docs: {
            description:
                "Disallow unions of string literal types in type aliases, properties, parameters, and return types.",
        },
        schema: [],
        messages: {
            noStringUnion: "Replace this string literal union with a self-describing fixed-set class or an enum.",
        },
    },
    create(context) {
        /**
         * @param {any} typeNode
         */
        function checkType(typeNode) {
            if (isStringLiteralUnion(typeNode)) {
                context.report({ node: typeNode, messageId: "noStringUnion" });
            }
        }

        /**
         * @param {any} node
         */
        function checkCallable(node) {
            checkType(node.returnType?.typeAnnotation);
            for (const param of node.params ?? []) {
                let target = param;
                if (target.type === "TSParameterProperty") {
                    target = target.parameter;
                }
                if (target.type === "AssignmentPattern") {
                    target = target.left;
                }
                checkType(target.typeAnnotation?.typeAnnotation);
            }
        }

        /**
         * @param {any} node
         */
        function checkProperty(node) {
            checkType(node.typeAnnotation?.typeAnnotation);
        }

        return {
            TSTypeAliasDeclaration(node) {
                checkType(/** @type {any} */ (node).typeAnnotation);
            },
            TSPropertySignature: checkProperty,
            PropertyDefinition: checkProperty,
            TSAbstractPropertyDefinition: checkProperty,
            AccessorProperty: checkProperty,
            TSAbstractAccessorProperty: checkProperty,
            FunctionDeclaration: checkCallable,
            FunctionExpression: checkCallable,
            ArrowFunctionExpression: checkCallable,
            TSEmptyBodyFunctionExpression: checkCallable,
            TSDeclareFunction: checkCallable,
            TSFunctionType: checkCallable,
            TSConstructorType: checkCallable,
            TSMethodSignature: checkCallable,
            TSCallSignatureDeclaration: checkCallable,
            TSConstructSignatureDeclaration: checkCallable,
        };
    },
};
