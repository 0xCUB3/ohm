import { describe, it } from "node:test";
import { RuleTester } from "eslint";
import tseslint from "typescript-eslint";

import rule from "./no-string-union.js";

RuleTester.describe = describe;
RuleTester.it = it;
RuleTester.itOnly = it.only;

const tester = new RuleTester({
    languageOptions: {
        parser: tseslint.parser,
    },
});

tester.run("ohm/no-string-union", rule, {
    valid: [
        {
            code: `type Single = "only";`,
        },
        {
            code: `type OptionalSingle = "only" | null;`,
        },
        {
            code: `type OpenString = "default" | string;`,
        },
        {
            code: `type Numbers = 1 | 2 | 3;`,
        },
        {
            code: `interface Item { readonly a: number; readonly b: string; }
type Subset = Pick<Item, "a" | "b">;`,
        },
    ],
    invalid: [
        {
            code: `type Mode = "light" | "dark";`,
            errors: [{ messageId: "noStringUnion" }],
        },
        {
            code: `type MaybeMode = "light" | "dark" | null | undefined;`,
            errors: [{ messageId: "noStringUnion" }],
        },
        {
            code: `interface Config {
    readonly side: "left" | "right";
}`,
            errors: [{ messageId: "noStringUnion" }],
        },
        {
            code: `class Panel {
    public readonly alignment: "start" | "end" | undefined = undefined;
    public move(direction: "up" | "down"): "moved" | "blocked" {
        return direction === "up" ? "moved" : "blocked";
    }
}`,
            errors: [{ messageId: "noStringUnion" }, { messageId: "noStringUnion" }, { messageId: "noStringUnion" }],
        },
        {
            code: `type Handler = (kind: "a" | "b" | null) => "ok" | "err";`,
            errors: [{ messageId: "noStringUnion" }, { messageId: "noStringUnion" }],
        },
    ],
});
