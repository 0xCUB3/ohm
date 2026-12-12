import { describe, it } from "node:test";
import { RuleTester } from "eslint";
import svelteParser from "svelte-eslint-parser";
import tseslint from "typescript-eslint";

import rule from "./file-names.js";

RuleTester.describe = describe;
RuleTester.it = it;
RuleTester.itOnly = it.only;

const tsTester = new RuleTester({
    languageOptions: {
        parser: tseslint.parser,
    },
});

const svelteTester = new RuleTester({
    languageOptions: {
        parser: svelteParser,
        parserOptions: {
            parser: tseslint.parser,
        },
    },
});

tsTester.run("ohm/file-names (TypeScript)", rule, {
    valid: [
        {
            filename: "app/src/SidebarResize.ts",
            code: `export class SidebarResize {}`,
        },
        {
            filename: "app/src/SidebarDrag.svelte.ts",
            code: `export class SidebarDrag {}`,
        },
        {
            filename: "app/src/UtilityList.ts",
            code: `export interface UtilityEntry { readonly id: string; }`,
        },
        {
            filename: "app/src/SidebarModels.ts",
            code: `export interface SidebarRow { readonly id: string; }`,
        },
    ],
    invalid: [
        {
            filename: "app/src/sidebar-helper.ts",
            code: `export interface Entry {}`,
            errors: [{ messageId: "forbiddenWord" }],
        },
        {
            filename: "app/src/TabUtils.ts",
            code: `export class TabUtils {}`,
            errors: [{ messageId: "forbiddenWord" }],
        },
        {
            filename: "app/src/error_codes.ts",
            code: `export const count = 1;`,
            errors: [{ messageId: "forbiddenWord" }],
        },
        {
            filename: "app/src/key.mapping.ts",
            code: `export const count = 1;`,
            errors: [{ messageId: "forbiddenWord" }],
        },
        {
            filename: "app/src/HTTPManager.ts",
            code: `export class HTTPManager {}`,
            errors: [{ messageId: "forbiddenWord" }],
        },
        {
            filename: "app/src/NavigationPolicy.ts",
            code: `export class NavigationPolicy {}`,
            errors: [{ messageId: "forbiddenWord" }],
        },
        {
            filename: "app/src/sidebar-resize.ts",
            code: `export class SidebarResize {}`,
            errors: [{ messageId: "classFileName" }],
        },
    ],
});

svelteTester.run("ohm/file-names (Svelte)", rule, {
    valid: [
        {
            filename: "app/src/SidebarRow.svelte",
            code: `<div />`,
        },
        {
            filename: "app/src/UtilityList.svelte",
            code: `<div />`,
        },
    ],
    invalid: [
        {
            filename: "app/src/__ProbeHelper.svelte",
            code: `<div />`,
            errors: [{ messageId: "forbiddenWord" }],
        },
        {
            filename: "app/src/sidebarRow.svelte",
            code: `<div />`,
            errors: [{ messageId: "sveltePascalCase" }],
        },
        {
            filename: "app/src/sidebar-row.svelte",
            code: `<div />`,
            errors: [{ messageId: "sveltePascalCase" }],
        },
    ],
});
