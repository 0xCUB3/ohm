import { describe, it } from "node:test";
import { RuleTester } from "eslint";
import tseslint from "typescript-eslint";

import rule from "./no-module-functions.js";

RuleTester.describe = describe;
RuleTester.it = it;
RuleTester.itOnly = it.only;

const tester = new RuleTester({
    languageOptions: {
        parser: tseslint.parser,
    },
});

tester.run("ohm/no-module-functions", rule, {
    valid: [
        {
            name: "plain data tables and declarations stay",
            filename: "app/src/SidebarWidths.ts",
            code: `export const widths = { minimum: 220, maximum: 420 } as const;
export const names = ["a", "b"];
export interface Width {
    readonly value: number;
}
export class SidebarWidths {}`,
        },
        {
            filename: "app/src/SidebarResize.ts",
            code: `export class SidebarResize {
    public run(): void {
        let count = 0;
        const step = () => count + 1;
        function inner(): number {
            return step();
        }
        count = inner();
    }
}`,
        },
        {
            filename: "app/src/constants.ts",
            code: `export const LIMIT = 42;
const LABEL = "ohm";
export type Width = number;`,
        },
        {
            filename: "app/src/main.ts",
            code: `let started = false;
function boot(): void {
    started = true;
}
const finish = () => started;
boot();
finish();`,
        },
        {
            filename: "/workspace/OhmDesktop/ui/app/src/main.ts",
            code: `var flag = 1;
export const run = () => flag;`,
        },
    ],
    invalid: [
        {
            name: "an object of closures at module scope",
            filename: "app/src/commands.ts",
            code: `export const handlers = {
    open(): number {
        return 1;
    },
    close: (): number => 2,
};`,
            errors: [{ messageId: "noModuleClosureTable" }],
        },
        {
            name: "an array of closures, and closures nested in a table",
            filename: "app/src/steps.ts",
            code: `const steps = [(): number => 1, (): number => 2];
export const pages = { first: { build: (): number => 1 } } as const;`,
            errors: [{ messageId: "noModuleClosureTable" }, { messageId: "noModuleClosureTable" }],
        },
        {
            name: "statements that run at module scope",
            filename: "app/src/resize.ts",
            code: `const size = { width: 0 };
window.addEventListener("resize", () => {
    size.width = innerWidth;
});
if (size.width > 0) {
    console.log(size.width);
}`,
            errors: [{ messageId: "noModuleStatement" }, { messageId: "noModuleStatement" }],
        },
        {
            filename: "app/src/actions.ts",
            code: `export function doWork(): void {}`,
            errors: [{ messageId: "noModuleFunction" }],
        },
        {
            filename: "app/src/actions.ts",
            code: `const compute = (x: number) => x + 1;`,
            errors: [{ messageId: "noModuleFunction" }],
        },
        {
            filename: "app/src/actions.ts",
            code: `export const compute = (function (x: number) { return x; }) as (x: number) => number;`,
            errors: [{ messageId: "noModuleFunction" }],
        },
        {
            filename: "app/src/state.ts",
            code: `let currentId: string | null = null;`,
            errors: [{ messageId: "noModuleMutableState" }],
        },
        {
            filename: "app/src/state.ts",
            code: `export var legacy = 0;`,
            errors: [{ messageId: "noModuleMutableState" }],
        },
        {
            filename: "app/src/other/main.ts",
            code: `function notExempt(): void {}`,
            errors: [{ messageId: "noModuleFunction" }],
        },
    ],
});
