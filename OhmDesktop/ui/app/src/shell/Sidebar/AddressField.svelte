<script lang="ts">
    import { type AddressLines, SidebarChromeLabel, SidebarLabel } from "@ohm/contracts";
    import { glyphs } from "@ohm/design";

    import { GlyphReplacement } from "../../palette/CommandPalette/GlyphReplacement";
    import SymbolIcon from "../../SymbolIcon.svelte";
    import ChromeButton from "../ChromeButton.svelte";
    import type { ReaderModeControl } from "../ReaderMode/ReaderModeControl";
    import { AddressSecurityButton, SiteControlTrigger } from "../SiteControl";
    import { AddressFieldCopy } from "./AddressFieldCopy.svelte";
    import AddressSwap from "./AddressSwap.svelte";
    import type { AddressSiteSummary } from "./PageAddressModel.svelte";

    /**
     * The shown tab's address, which opens the command palette to edit it, as
     * the Mac's sidebar address field does; typing an address happens there.
     * The site shows centred over the rest of its address. A live site puts its
     * lock in the leading slot and Site Controls in the trailing one; a tab
     * holding a page without one shows the lock or the search glyph instead.
     * While the page loads, the Space's accent fills the field from its leading
     * edge, the window's only loading indicator. Showing another Space, its
     * parts pop out and the new Space's pop in, as the Mac's BrowserAddressSwap.
     */
    let {
        space,
        address,
        displayAddress,
        route,
        oneLine,
        site,
        reader = null,
        savePassword = null,
        reofferPassword,
        copyUrl,
        secure,
        resident,
        loading,
        accent,
        progress,
        activate,
    }: {
        /** The Space the field shows, whose change swaps its parts. */
        space: string;
        address: string;
        displayAddress: AddressLines | null;
        /** The address's path as the device's address display shows it, or null. */
        route: string | null;
        /** Whether the path stands beside the site rather than under it. */
        oneLine: boolean;
        site: AddressSiteSummary | null;
        reader?: ReaderModeControl | null;
        savePassword?: string | null;
        reofferPassword?: () => void;
        copyUrl?: () => void;
        secure: boolean;
        /** Whether the shown tab holds a page, which an address alone does not make it. */
        resident: boolean;
        loading: boolean;
        accent: string;
        progress: number;
        activate?: () => void;
    } = $props();

    // A Space showing only the prompt swaps nothing with another that does.
    const swap = $derived(address ? space : null);
    const readerState = $derived(reader?.state);
    const copy = new AddressFieldCopy();
    const showsCopyUrl = $derived(!!copyUrl && copy.revealed);
</script>

<!-- The field fades out while the palette that grew out of it is open, keeping its place. -->
<div
    role="group"
    class={`address-field${oneLine ? " one-line" : ""}`}
    data-address-space={space}
    style:--field-accent={accent}
    bind:clientWidth={copy.width}
    onpointerenter={(event) => copy.pointerEntered(event)}
    onpointerleave={() => copy.pointerLeft()}
    onfocusin={() => copy.focusEntered()}
    onfocusout={(event) => copy.focusLeft(event)}
>
    <span class="address-progress" style:--load-fill={progress} class:filling={progress > 0} aria-hidden="true"></span>
    <AddressSwap {swap} shows={!!site || (resident && !!address)}>
        {#if site?.connection}
            <AddressSecurityButton connection={site.connection} onReview={site.reviewCertificate} />
        {:else}
            <span class="address-glyph" aria-hidden="true">
                {#key secure}
                    <span transition:GlyphReplacement.show>
                        <SymbolIcon name={secure ? "lock.fill" : "magnifyingglass"} size={glyphs.badge.size} />
                    </span>
                {/key}
            </span>
        {/if}
    </AddressSwap>
    <button
        type="button"
        class="address-summary"
        aria-label={SidebarChromeLabel.addressAndSearch.text}
        {...{ "aria-description": address ?? undefined }}
        aria-haspopup="dialog"
        aria-busy={loading || undefined}
        onclick={activate}
    >
        <AddressSwap {swap} shows>
            <span class={`address-domain${address ? "" : " placeholder"}`}>
                {displayAddress?.domain ?? SidebarLabel.addressPrompt.text}
            </span>
            {#if route}
                <span class="address-route">{route}</span>
            {/if}
        </AddressSwap>
    </button>
    <AddressSwap {swap} shows={readerState?.canToggle ?? false}>
        {#if reader && readerState}
            <button
                type="button"
                class="address-reader"
                aria-label={readerState.actionTitle}
                aria-pressed={readerState.isActive}
                title={readerState.actionTitle}
                onclick={() => reader.toggle()}
            >
                <SymbolIcon name={readerState.symbol} size={glyphs.menu.size} />
            </button>
        {/if}
    </AddressSwap>
    <AddressSwap {swap} shows={!!savePassword}>
        {#if savePassword}
            <button
                type="button"
                class="address-reader"
                aria-label={savePassword}
                title={savePassword}
                onclick={reofferPassword}
            >
                <SymbolIcon name="key.fill" size={glyphs.menu.size} />
            </button>
        {/if}
    </AddressSwap>
    <AddressSwap {swap} shows={showsCopyUrl}>
        {#snippet children(owner)}
            <!-- An outgoing control keeps its slot during the fade and cannot copy the incoming Space. -->
            <ChromeButton
                symbol="link"
                label="Copy URL"
                className="address-copy-url"
                onClick={() => owner === swap && showsCopyUrl && copyUrl?.()}
            />
        {/snippet}
    </AddressSwap>
    <AddressSwap {swap} shows={!!site}>
        {#if site}
            <SiteControlTrigger open={site.open} notice={site.notice} waiting={site.waiting} controls={site.controls} />
        {/if}
    </AddressSwap>
</div>
