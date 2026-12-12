import js from "@eslint/js";
import simpleImportSort from "eslint-plugin-simple-import-sort";
import svelte from "eslint-plugin-svelte";
import globals from "globals";
import svelteParser from "svelte-eslint-parser";

import ohm, { tseslint } from "./lint/index.js";

const TS_SOURCE_FILES = [
    "app/src/**/*.ts",
    "packages/core-client/src/**/*.ts",
    "packages/design/src/**/*.ts",
    "packages/contracts/src/**/*.ts",
];

const SVELTE_SOURCE_FILES = ["app/src/**/*.svelte"];
const ALL_SOURCE_FILES = [...TS_SOURCE_FILES, ...SVELTE_SOURCE_FILES];

const svelteRecommendedRules = Object.fromEntries(
    Object.entries(
        svelte.configs["flat/recommended"].reduce((merged, config) => ({ ...merged, ...config.rules }), {}),
    ).map(([name, value]) => [name, value === "warn" ? "error" : value]),
);

const sharedRules = {
    "@typescript-eslint/explicit-member-accessibility": ["error", { accessibility: "explicit" }],
    "@typescript-eslint/explicit-function-return-type": ["error", { allowExpressions: true }],
    "@typescript-eslint/no-explicit-any": "error",
    "@typescript-eslint/no-non-null-assertion": "error",
    "@typescript-eslint/consistent-type-imports": "error",
    "simple-import-sort/imports": [
        "error",
        {
            groups: [
                ["^(?!@ohm/)(?!\\.)(?!\\u0000)", "^\\u0000(?!@ohm/)(?!\\.)"],
                ["^@ohm/", "^\\u0000@ohm/"],
                ["^\\.", "^\\u0000\\."],
            ],
        },
    ],
    "simple-import-sort/exports": "error",
    "max-classes-per-file": ["error", 1],
    "no-restricted-syntax": [
        "error",
        {
            selector: "SwitchStatement",
            message: "Make each case an object that carries its own answer. See library style: no switches.",
        },
        {
            selector: "IfStatement > IfStatement.alternate",
            message: "An if … else if chain is one concept broken into cases. Make each case an object.",
        },
    ],
    "ohm/class-regions": "error",
    "ohm/no-string-union": "error",
    "ohm/no-string-comparison": "error",
    "ohm/file-names": "error",
    "ohm/no-closure-tables": "error",
};

export default [
    {
        ignores: ["**/dist/**", "**/node_modules/**", "packages/contracts/src/contracts.generated.ts", "**/*.d.ts"],
    },
    {
        files: ["eslint.config.js", "app/svelte.config.js", "lint/**/*.js"],
        languageOptions: {
            ecmaVersion: "latest",
            sourceType: "module",
            globals: globals.node,
        },
        rules: {
            ...js.configs.recommended.rules,
        },
    },
    {
        files: ["app/vite.config.ts"],
        languageOptions: {
            parser: tseslint.parser,
            ecmaVersion: "latest",
            sourceType: "module",
            globals: globals.node,
        },
        rules: {
            ...js.configs.recommended.rules,
        },
    },
    {
        files: ALL_SOURCE_FILES,
        plugins: {
            "@typescript-eslint": tseslint.plugin,
            "simple-import-sort": simpleImportSort,
            ohm,
        },
        languageOptions: {
            ecmaVersion: "latest",
            sourceType: "module",
            globals: globals.browser,
        },
        rules: sharedRules,
    },
    {
        files: TS_SOURCE_FILES,
        languageOptions: {
            parser: tseslint.parser,
        },
        rules: {
            "ohm/no-module-functions": "error",
        },
    },
    ...svelte.configs["flat/recommended"].map((config) => ({
        ...config,
        files: SVELTE_SOURCE_FILES,
    })),
    {
        files: SVELTE_SOURCE_FILES,
        languageOptions: {
            parser: svelteParser,
            parserOptions: {
                parser: tseslint.parser,
            },
        },
        rules: {
            ...svelteRecommendedRules,
            ...sharedRules,
            "ohm/thin-component": "error",
        },
    },
];
