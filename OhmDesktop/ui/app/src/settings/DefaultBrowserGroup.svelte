<script lang="ts">
    import { DefaultBrowserLabel } from "@ohm/contracts";

    import type { Session } from "../Session";
    import { Group } from "./controls";
    import { DefaultBrowserCheck } from "./DefaultBrowserCheck.svelte";
    import DefaultBrowserRow from "./DefaultBrowserRow.svelte";

    /**
     * BrowserDefaultBrowserSection, as Windows offers it: whether Ohm is the
     * default browser, and why the system could not say beneath it. Setup's
     * last step shows it under its heading.
     */
    let { session, title }: { session: Session; title?: string } = $props();

    const check = $derived(DefaultBrowserCheck.of(session));
</script>

<Group {title} footer={check.detail ?? undefined}>
    <DefaultBrowserRow {check} title={DefaultBrowserLabel.defaultBrowser.text} />
</Group>
