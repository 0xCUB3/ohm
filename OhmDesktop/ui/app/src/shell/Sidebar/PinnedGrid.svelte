<script lang="ts">
    import type { Snippet } from "svelte";

    import { SidebarChromeLabel } from "@ohm/contracts";

    import type { WindowAppearance } from "../../appearance/WindowAppearance.svelte";
    import { RovingFocus } from "../RovingFocus";
    import { SidebarLayout } from "../SidebarLayout";

    /**
     * The pinned tiles in the Mac's PinnedTabGridLayout: at most four to a row,
     * fewer where the sidebar has no room for four tiles of the Mac's narrowest,
     * and the rows balanced, so one tile spans the sidebar, five sit three over
     * two, and every tile shares its row's width.
     */
    let {
        appearance,
        count,
        children,
        className,
        ...rest
    }: {
        appearance: WindowAppearance;
        count: number;
        children?: Snippet;
        className: string;
        "data-list-section": string;
        "data-list-folder": string;
    } = $props();

    let width = $state(0);
    const columns = $derived(
        SidebarLayout.pinColumns(
            count,
            width,
            appearance.current.tabSize,
            appearance.current.pinSpacing,
            appearance.current.pinLayout.preferredColumns,
        ),
    );
</script>

<div
    bind:clientWidth={width}
    role="listbox"
    aria-label={SidebarChromeLabel.pinnedTabs.text}
    aria-multiselectable="true"
    {@attach RovingFocus.pins.attach()}
    class={className}
    class:stretch={appearance.current.pinsFillRow}
    {...rest}
    style:--pin-columns={columns}
>
    {@render children?.()}
</div>
