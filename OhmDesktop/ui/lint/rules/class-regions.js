/** @type {ReadonlyMap<string, number>} */
const FIXED_REGION_RANKS = new Map([
    ["Static Variables", 0],
    ["Variables", 1],
    ["Constructors", 2],
    ["Abstract Methods", 3],
    ["Mutators", 5],
]);

const ACTIONS_REGION_RANK = 4;
const ACTIONS_PATTERN = /^Actions - \S.*$/;
const REGION_OPEN_PATTERN = /^#region(?:\s+(.*))?$/;
const REGION_CLOSE_PATTERN = /^#endregion(?:\s.*)?$/;

/**
 * @param {string} name
 * @returns {number | null}
 */
function regionRank(name) {
    const fixed = FIXED_REGION_RANKS.get(name);
    if (fixed !== undefined) {
        return fixed;
    }
    if (ACTIONS_PATTERN.test(name)) {
        return ACTIONS_REGION_RANK;
    }
    return null;
}

/**
 * @param {import("estree").Node} member
 * @returns {{ label: string, matches: (rank: number) => boolean } | null}
 */
function expectedRegionForMember(member) {
    /** @type {any} */
    const node = member;
    if (node.type === "StaticBlock") {
        return { label: "Constructors", matches: (rank) => rank === 2 };
    }
    if (
        node.type === "TSAbstractMethodDefinition" ||
        node.type === "TSAbstractPropertyDefinition" ||
        node.type === "TSAbstractAccessorProperty"
    ) {
        return { label: "Abstract Methods", matches: (rank) => rank === 3 };
    }
    if (node.type === "MethodDefinition") {
        if (node.kind === "constructor") {
            return { label: "Constructors", matches: (rank) => rank === 2 };
        }
        if (node.static) {
            if (node.kind === "get" || node.kind === "set") {
                return { label: "Static Variables", matches: (rank) => rank === 0 };
            }
            return { label: "Actions - <purpose>", matches: (rank) => rank === ACTIONS_REGION_RANK };
        }
        if (node.kind === "get" || node.kind === "set") {
            return { label: "Variables", matches: (rank) => rank === 1 };
        }
        return {
            label: "Actions - <purpose> or Mutators",
            matches: (rank) => rank === ACTIONS_REGION_RANK || rank === 5,
        };
    }
    if (node.type === "PropertyDefinition" || node.type === "AccessorProperty") {
        if (node.static) {
            return { label: "Static Variables", matches: (rank) => rank === 0 };
        }
        return { label: "Variables", matches: (rank) => rank === 1 };
    }
    if (node.type === "TSIndexSignature") {
        return { label: "Variables", matches: (rank) => rank === 1 };
    }
    return null;
}

/**
 * @param {any} statement
 * @returns {boolean}
 */
function isTypeOnlyStatement(statement) {
    const target =
        statement.type === "ExportNamedDeclaration" && statement.declaration ? statement.declaration : statement;
    return (
        target.type === "TSInterfaceDeclaration" ||
        target.type === "TSTypeAliasDeclaration" ||
        target.type === "TSEnumDeclaration"
    );
}

/**
 * @param {any} statement
 * @returns {boolean}
 */
function isClassStatement(statement) {
    if (statement.type === "ClassDeclaration") {
        return true;
    }
    if (
        (statement.type === "ExportNamedDeclaration" || statement.type === "ExportDefaultDeclaration") &&
        statement.declaration?.type === "ClassDeclaration"
    ) {
        return true;
    }
    return false;
}

/**
 * @param {import("eslint").Rule.RuleContext} context
 * @param {import("eslint").SourceCode} sourceCode
 * @param {any} openComment
 * @param {string} name
 */
function checkBlankAfterOpen(context, sourceCode, openComment, name) {
    const nextLine = sourceCode.lines[openComment.loc.start.line];
    if (nextLine === undefined || nextLine.trim() !== "") {
        context.report({
            loc: openComment.loc,
            messageId: "missingBlankAfterRegion",
            data: { name },
        });
    }
}

/**
 * @param {import("eslint").Rule.RuleContext} context
 * @param {import("eslint").SourceCode} sourceCode
 * @param {any} closeComment
 */
function checkBlankBeforeClose(context, sourceCode, closeComment) {
    const prevLine = sourceCode.lines[closeComment.loc.start.line - 2];
    if (prevLine === undefined || prevLine.trim() !== "") {
        context.report({
            loc: closeComment.loc,
            messageId: "missingBlankBeforeEndRegion",
        });
    }
}

/**
 * @param {import("eslint").Rule.RuleContext} context
 * @param {import("eslint").SourceCode} sourceCode
 * @param {any[]} comments
 * @param {number} containerEnd
 * @returns {Array<{ name: string, openComment: any, closeComment: any | null, start: number, end: number }>}
 */
function collectRegions(context, sourceCode, comments, containerEnd) {
    /** @type {Array<{ name: string, openComment: any, closeComment: any | null, start: number, end: number }>} */
    const regions = [];
    /** @type {{ name: string, openComment: any } | null} */
    let current = null;

    for (const comment of comments) {
        const trimmed = comment.value.trim();
        const openMatch = REGION_OPEN_PATTERN.exec(trimmed);
        if (openMatch) {
            const name = (openMatch[1] ?? "").trim();
            if (current !== null) {
                context.report({
                    loc: comment.loc,
                    messageId: "nestedRegion",
                    data: { current: current.name, next: name },
                });
                regions.push({
                    name: current.name,
                    openComment: current.openComment,
                    closeComment: null,
                    start: current.openComment.range[1],
                    end: comment.range[0],
                });
            }
            checkBlankAfterOpen(context, sourceCode, comment, name);
            current = { name, openComment: comment };
            continue;
        }
        if (REGION_CLOSE_PATTERN.test(trimmed)) {
            if (current === null) {
                context.report({
                    loc: comment.loc,
                    messageId: "unmatchedEndRegion",
                });
                continue;
            }
            checkBlankBeforeClose(context, sourceCode, comment);
            regions.push({
                name: current.name,
                openComment: current.openComment,
                closeComment: comment,
                start: current.openComment.range[1],
                end: comment.range[0],
            });
            current = null;
        }
    }

    if (current !== null) {
        context.report({
            loc: current.openComment.loc,
            messageId: "unclosedRegion",
            data: { name: current.name },
        });
        regions.push({
            name: current.name,
            openComment: current.openComment,
            closeComment: null,
            start: current.openComment.range[1],
            end: containerEnd,
        });
    }

    return regions;
}

/**
 * @param {any} comment
 * @param {any[]} items
 * @returns {boolean}
 */
function isInsideAnyRange(comment, items) {
    for (const item of items) {
        if (comment.range[0] >= item.range[0] && comment.range[1] <= item.range[1]) {
            return true;
        }
    }
    return false;
}

/** @type {import("eslint").Rule.RuleModule} */
export default {
    meta: {
        type: "suggestion",
        docs: {
            description:
                "Enforce ordered // #region sections in classes and an optional file-level // #region Types block.",
        },
        schema: [],
        messages: {
            memberOutsideRegion:
                "Place every class member inside a // #region … section (Static Variables, Variables, Constructors, Abstract Methods, Actions - <purpose>, or Mutators).",
            invalidRegionName:
                "Use an allowed class region name instead of '{{name}}': Static Variables, Variables, Constructors, Abstract Methods, Actions - <purpose>, or Mutators.",
            regionOrder:
                "Move // #region {{name}} before // #region {{previous}}. Required order: Static Variables, Variables, Constructors, Abstract Methods, Actions - <purpose>, Mutators.",
            duplicateRegion: "Combine duplicate // #region {{name}} sections into a single region.",
            emptyRegion: "Remove empty // #region {{name}} section.",
            unclosedRegion: "Close // #region {{name}} with // #endregion.",
            unmatchedEndRegion: "Remove // #endregion that has no matching // #region.",
            nestedRegion: "Close // #region {{current}} with // #endregion before opening // #region {{next}}.",
            wrongRegion: "Move this member to // #region {{expected}} (currently in // #region {{actual}}).",
            missingBlankAfterRegion: "Add a blank line after // #region {{name}}.",
            missingBlankBeforeEndRegion: "Add a blank line before // #endregion.",
            invalidTopLevelRegion: "Use // #region Types for a file-level region (found '{{name}}').",
            typesRegionAfterClass: "Move // #region Types before the first class in the file.",
            invalidTypesRegionMember: "Keep only interfaces, type aliases, and enums inside // #region Types.",
            functionField:
                "Declare '{{name}}' as a method. A field that holds a function is behavior kept among the variables.",
        },
    },
    create(context) {
        const sourceCode = context.sourceCode;
        const allLineComments = sourceCode.getAllComments().filter((comment) => comment.type === "Line");

        /**
         * @param {any[]} statements
         * @param {number} rangeStart
         * @param {number} rangeEnd
         */
        function checkTopLevelRegions(statements, rangeStart, rangeEnd) {
            const topComments = allLineComments.filter(
                (comment) =>
                    comment.range[0] >= rangeStart &&
                    comment.range[1] <= rangeEnd &&
                    !isInsideAnyRange(comment, statements),
            );
            const regions = collectRegions(context, sourceCode, topComments, rangeEnd);
            if (regions.length === 0) {
                return;
            }

            let firstClassStart = Infinity;
            for (const statement of statements) {
                if (isClassStatement(statement)) {
                    firstClassStart = statement.range[0];
                    break;
                }
            }

            let seenTypes = false;
            for (const region of regions) {
                if (region.name !== "Types") {
                    context.report({
                        loc: region.openComment.loc,
                        messageId: "invalidTopLevelRegion",
                        data: { name: region.name },
                    });
                    continue;
                }
                if (seenTypes) {
                    context.report({
                        loc: region.openComment.loc,
                        messageId: "duplicateRegion",
                        data: { name: region.name },
                    });
                }
                seenTypes = true;

                if (region.openComment.range[0] > firstClassStart) {
                    context.report({
                        loc: region.openComment.loc,
                        messageId: "typesRegionAfterClass",
                    });
                }

                const contained = statements.filter(
                    (statement) => statement.range[0] >= region.start && statement.range[1] <= region.end,
                );
                if (contained.length === 0) {
                    context.report({
                        loc: region.openComment.loc,
                        messageId: "emptyRegion",
                        data: { name: region.name },
                    });
                }
                for (const statement of contained) {
                    if (!isTypeOnlyStatement(statement)) {
                        context.report({
                            node: statement,
                            messageId: "invalidTypesRegionMember",
                        });
                    }
                }
            }
        }

        return {
            Program(node) {
                if (node.body.some((item) => item.type.startsWith("Svelte"))) {
                    return;
                }
                checkTopLevelRegions(node.body, 0, sourceCode.text.length);
            },
            SvelteScriptElement(node) {
                /** @type {any} */
                const script = node;
                const start = script.startTag.range[1];
                const end = script.endTag ? script.endTag.range[0] : script.range[1];
                checkTopLevelRegions(script.body, start, end);
            },
            ClassBody(node) {
                if (node.body.length === 0) {
                    return;
                }

                const bodyComments = allLineComments.filter(
                    (comment) =>
                        comment.range[0] > node.range[0] &&
                        comment.range[1] < node.range[1] &&
                        !isInsideAnyRange(comment, node.body),
                );
                const regions = collectRegions(context, sourceCode, bodyComments, node.range[1]);

                /** @type {Set<string>} */
                const seenNames = new Set();
                /** @type {{ name: string, rank: number } | null} */
                let highestRegion = null;

                const analyzed = regions.map((region) => {
                    const rank = regionRank(region.name);
                    if (rank === null) {
                        context.report({
                            loc: region.openComment.loc,
                            messageId: "invalidRegionName",
                            data: { name: region.name },
                        });
                    } else if (seenNames.has(region.name)) {
                        context.report({
                            loc: region.openComment.loc,
                            messageId: "duplicateRegion",
                            data: { name: region.name },
                        });
                    } else {
                        seenNames.add(region.name);
                        if (highestRegion !== null && rank < highestRegion.rank) {
                            context.report({
                                loc: region.openComment.loc,
                                messageId: "regionOrder",
                                data: { name: region.name, previous: highestRegion.name },
                            });
                        }
                        if (highestRegion === null || rank >= highestRegion.rank) {
                            highestRegion = { name: region.name, rank };
                        }
                    }
                    return { ...region, rank, memberCount: 0 };
                });

                for (const member of node.body) {
                    if (
                        member.type === "PropertyDefinition" &&
                        member.value &&
                        (member.value.type === "ArrowFunctionExpression" || member.value.type === "FunctionExpression")
                    ) {
                        context.report({
                            node: member,
                            messageId: "functionField",
                            data: { name: sourceCode.getText(member.key) },
                        });
                    }
                    const owner = analyzed.find(
                        (region) => member.range[0] >= region.start && member.range[1] <= region.end,
                    );
                    if (!owner) {
                        context.report({
                            node: member,
                            messageId: "memberOutsideRegion",
                        });
                        continue;
                    }
                    owner.memberCount += 1;
                    if (owner.rank !== null) {
                        const expected = expectedRegionForMember(member);
                        if (expected && !expected.matches(owner.rank)) {
                            context.report({
                                node: member,
                                messageId: "wrongRegion",
                                data: { expected: expected.label, actual: owner.name },
                            });
                        }
                    }
                }

                for (const region of analyzed) {
                    if (region.memberCount === 0) {
                        context.report({
                            loc: region.openComment.loc,
                            messageId: "emptyRegion",
                            data: { name: region.name },
                        });
                    }
                }
            },
        };
    },
};
