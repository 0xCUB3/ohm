import { describe, it } from "node:test";
import { RuleTester } from "eslint";
import tseslint from "typescript-eslint";

import rule from "./no-string-comparison.js";

RuleTester.describe = describe;
RuleTester.it = it;
RuleTester.itOnly = it.only;

const tester = new RuleTester({
    languageOptions: {
        parser: tseslint.parser,
    },
});

tester.run("ohm/no-string-comparison", rule, {
    valid: [
        {
            code: `const ok = typeof value === "string";`,
        },
        {
            code: `const missing = "undefined" !== typeof value;`,
        },
        {
            code: `const same = currentMode === Mode.dark;`,
        },
        {
            code: `const dynamic = label === \`prefix-\${id}\`;`,
        },
        {
            code: `const zero = count === 0;`,
        },
    ],
    invalid: [
        {
            code: `const match = mode === "dark";`,
            errors: [{ messageId: "noStringComparison" }],
        },
        {
            code: `const diff = "light" !== mode;`,
            errors: [{ messageId: "noStringComparison" }],
        },
        {
            code: `const loose = status == "ready";`,
            errors: [{ messageId: "noStringComparison" }],
        },
        {
            code: `const looseDiff = status != "ready";`,
            errors: [{ messageId: "noStringComparison" }],
        },
        {
            code: "const template = mode === `dark`;",
            errors: [{ messageId: "noStringComparison" }],
        },
    ],
});
