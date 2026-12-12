import classRegions from "./rules/class-regions.js";
import fileNames from "./rules/file-names.js";
import noClosureTables from "./rules/no-closure-tables.js";
import noModuleFunctions from "./rules/no-module-functions.js";
import noStringComparison from "./rules/no-string-comparison.js";
import noStringUnion from "./rules/no-string-union.js";
import thinComponent from "./rules/thin-component.js";

export { default as tseslint } from "typescript-eslint";

/** @type {import("eslint").ESLint.Plugin} */
export default {
    meta: {
        name: "ohm",
    },
    rules: {
        "class-regions": classRegions,
        "no-module-functions": noModuleFunctions,
        "thin-component": thinComponent,
        "no-string-union": noStringUnion,
        "no-string-comparison": noStringComparison,
        "file-names": fileNames,
        "no-closure-tables": noClosureTables,
    },
};
