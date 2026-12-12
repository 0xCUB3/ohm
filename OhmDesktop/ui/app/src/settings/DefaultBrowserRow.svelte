<script lang="ts">
    import { DefaultBrowserLabel } from "@ohm/contracts";

    import SymbolIcon from "../SymbolIcon.svelte";
    import { Button, Row } from "./controls";
    import { DefaultBrowserCheck } from "./DefaultBrowserCheck.svelte";

    /**
     * BrowserDefaultBrowserSection's row, as Windows offers it:
     * DefaultBrowserCheck's status, the way to make Ohm the default the core
     * offers while it would help, and Check Again.
     */
    let { check, title }: { check: DefaultBrowserCheck; title: string } = $props();
</script>

<Row {title}>
    <span class="settings-buttons default-browser-control">
        {#if check.isChecking}
            <span class="default-browser-status quiet" data-testid="default-browser-status">
                <span class="settings-progress" aria-hidden="true"></span>
                {DefaultBrowserLabel.checking.text}
            </span>
        {:else}
            <span class={["default-browser-status", check.tone]} data-testid="default-browser-status">
                <SymbolIcon name={check.reading.symbol} size={14} />
                {check.reading.title}
            </span>
        {/if}
        {#if check.request}
            <Button onClick={() => check.requestDefault()} disabled={!check.canRequest}>{check.request.title}</Button>
        {/if}
        <button
            type="button"
            class="settings-icon-button"
            title={DefaultBrowserLabel.checkAgain.text}
            aria-label={DefaultBrowserLabel.checkAgain.text}
            data-testid={DefaultBrowserCheck.checkAgainIdentifier}
            disabled={check.isChecking}
            onclick={() => void check.refresh()}
        >
            <SymbolIcon name="arrow.clockwise" size={13} />
        </button>
    </span>
</Row>
