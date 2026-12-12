import { describe, it } from "node:test";
import { RuleTester } from "eslint";
import svelteParser from "svelte-eslint-parser";
import tseslint from "typescript-eslint";

import rule from "./thin-component.js";

RuleTester.describe = describe;
RuleTester.it = it;
RuleTester.itOnly = it.only;

const tester = new RuleTester({
    languageOptions: {
        parser: svelteParser,
        parserOptions: {
            parser: tseslint.parser,
        },
    },
});

tester.run("ohm/thin-component", rule, {
    valid: [
        {
            filename: "SidebarRow.svelte",
            code: `<script lang="ts" module>
    import type { TabState } from "./TabState";
    export interface RowProps {
        readonly tab: TabState;
    }
    export type RowKind = number;
</script>
<script lang="ts">
    let { tab }: RowProps = $props();
    const label = $derived(tab.title);
</script>
<button onclick={() => tab.activate()}>{label}</button>`,
        },
        {
            filename: "SingleStatementCallback.svelte",
            code: `<script lang="ts">
    let { items }: { items: { id: string }[] } = $props();
    const ids = $derived(items.map((item) => { return item.id; }));
</script>
<div>{ids.length}</div>`,
        },
        {
            filename: "ExpressionHandler.svelte",
            code: `<script lang="ts">
    let { controller }: { controller: { begin: (event: MouseEvent) => void } } = $props();
</script>
<button onclick={(event) => controller.begin(event)}>Start</button>`,
        },
        {
            filename: "ModuleReexportTypes.svelte",
            code: `<script lang="ts" module>
    export type { Foo } from "./Foo";
    export { type Bar } from "./Bar";
    export type * from "./Baz";
    interface Internal {
        readonly ok: boolean;
    }
</script>
<div />`,
        },
    ],
    invalid: [
        {
            filename: "WithFunction.svelte",
            code: `<script lang="ts">
    function handle(): void {}
</script>
<button onclick={handle}>Go</button>`,
            errors: [{ messageId: "noFunctionDeclaration" }],
        },
        {
            filename: "WithEffects.svelte",
            code: `<script lang="ts">
    $effect(() => {});
    $effect.pre(() => {});
    $effect.root(() => {});
</script>
<div />`,
            errors: [{ messageId: "noEffect" }, { messageId: "noEffect" }, { messageId: "noEffect" }],
        },
        {
            filename: "MultiStatementCallback.svelte",
            code: `<script lang="ts">
    const handler = () => {
        const a = 1;
        return a + 1;
    };
    const other = function () {
        const b = 2;
        return b;
    };
</script>
<button onclick={handler}>{other()}</button>`,
            errors: [{ messageId: "noMultiStatementCallback" }, { messageId: "noMultiStatementCallback" }],
        },
        {
            filename: "BlockMarkupHandler.svelte",
            code: `<script lang="ts">
    let { controller }: { controller: { act: () => void } } = $props();
</script>
<button onclick={() => { controller.act(); }}>Act</button>`,
            errors: [{ messageId: "noBlockHandler" }],
        },
        {
            filename: "ModuleRuntimeCode.svelte",
            code: `<script lang="ts" module>
    export const shared = 1;
</script>
<div />`,
            errors: [{ messageId: "moduleScriptOnlyTypes" }],
        },
    ],
});
