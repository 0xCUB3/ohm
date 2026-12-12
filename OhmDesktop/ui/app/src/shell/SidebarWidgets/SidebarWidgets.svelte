<script lang="ts">
    import { untrack } from "svelte";

    import { DesignLayout, SidebarWidgetAction as Actions, type SidebarWidgetAction } from "@ohm/contracts";
    import { glyphs } from "@ohm/design";

    import type { Session } from "../../Session";
    import SymbolIcon from "../../SymbolIcon.svelte";
    import AppIcon from "../AppIcon.svelte";
    import { SidebarWidgetsModel } from "./SidebarWidgetsModel.svelte";

    let { session }: { session: Session } = $props();
    const model = new SidebarWidgetsModel(untrack(() => session));
    const input = model.attachInput();
    const measureTransport = model.measureTransport();
    const selected = $derived(model.selected);
</script>

{#if selected}
    <div
        class="sidebar-widget-deck"
        role="group"
        aria-label={model.deckLabel}
        transition:SidebarWidgetsModel.presence
        {@attach input}
        style:--widget-artwork="{DesignLayout.sidebarWidgetArtwork.points}px"
        style:--widget-favicon="{DesignLayout.sidebarWidgetFavicon.points}px"
        style:--widget-control="{DesignLayout.sidebarWidgetControl.points}px"
        style:--widget-hit-target="{DesignLayout.sidebarPointerTarget}px"
        style:--widget-playback="{DesignLayout.sidebarWidgetPlayback.points}px"
        style:--widget-peek="{DesignLayout.sidebarWidgetPeek.points}px"
        style:--widget-dot="{DesignLayout.sidebarWidgetDot.points}px"
        style:--widget-peek-count={model.undercards.length}
    >
        {#each model.undercards as card, index (card.id)}
            <div
                class="widget-back widget-surface"
                aria-hidden="true"
                style:--widget-depth={model.undercards.length - index}
            ></div>
        {/each}
        {#key selected.id}
            <div
                class="widget-face widget-surface"
                role="group"
                aria-label={selected.label}
                in:SidebarWidgetsModel.cardTransition
            >
                {#snippet iconButton(action: SidebarWidgetAction, placement: string, label = action.accessibilityLabel)}
                    <button
                        type="button"
                        class={["widget-icon chrome-button", placement, action.isProminent && "prominent"]}
                        aria-label={label}
                        title={action.help}
                        onclick={() => model.perform(selected, action)}
                    >
                        <SymbolIcon name={action.symbol} role={glyphs.compactControl} />
                    </button>
                {/snippet}
                {#if selected.corner}
                    {@render iconButton(selected.corner, "corner")}
                {/if}
                {#if selected.media}
                    {@const media = selected.media}
                    <button
                        class="widget-title owner"
                        type="button"
                        aria-label={media.ownerLabel}
                        title={Actions.showTab.title}
                        onclick={() => model.perform(selected, Actions.showTab)}
                    >
                        {media.ownerTitle}
                    </button>
                    <button
                        class="media-identity"
                        type="button"
                        aria-label={media.mediaLabel}
                        title={Actions.showTab.title}
                        onclick={() => model.perform(selected, Actions.showTab)}
                    >
                        <span class="media-artwork" aria-hidden="true">
                            {#if model.artworkUrl}
                                <img src={model.artworkUrl} alt="" />
                            {:else}
                                <SymbolIcon name="music.note" role={glyphs.toolbar} />
                            {/if}
                        </span>
                        <span class="widget-identity">
                            <span class="media-title">{media.title}</span>
                            <span class="media-detail">{media.detail}</span>
                        </span>
                    </button>
                    <div class="media-transport" {@attach measureTransport}>
                        {#if model.showsTransportCorners}
                            <button
                                type="button"
                                class="chrome-button widget-icon favicon"
                                aria-label={media.mediaLabel}
                                title={Actions.showTab.title}
                                onclick={() => model.perform(selected, Actions.showTab)}
                            >
                                {#if model.favicon(media)}
                                    <img src={model.favicon(media)} alt="" />
                                {:else}
                                    <SymbolIcon name={Actions.showTab.symbol} role={glyphs.compactControl} />
                                {/if}
                            </button>
                        {/if}
                        <div class="media-playback">
                            {#each model.transportButtons(media) as action (action.isProminent || action.name)}
                                {@render iconButton(action, "transport")}
                            {/each}
                        </div>
                        {#if model.showsTransportCorners && media.mute}
                            {@render iconButton(media.mute, "volume")}
                        {/if}
                    </div>
                {/if}
                {#if selected.update}
                    {@const update = selected.update}
                    <div class="update-header">
                        <span class="update-badge" aria-hidden="true">
                            <AppIcon size={DesignLayout.sidebarWidgetBadge.points} />
                        </span>
                        <div class="widget-identity">
                            <span class="widget-title">{update.title}</span>
                            {#if update.versionLine}<span class="update-detail">{update.versionLine}</span>{/if}
                            {#if update.releaseNotes}
                                {@const notes = update.releaseNotes}
                                <button
                                    type="button"
                                    class="settings-link-button"
                                    aria-label={notes.accessibilityLabel}
                                    title={notes.help}
                                    onclick={() => model.perform(selected, notes)}
                                >
                                    {notes.title}
                                </button>
                            {/if}
                        </div>
                    </div>
                    {#if update.progress !== null}
                        <progress
                            class="settings-update-progress"
                            aria-label={update.status}
                            max="1"
                            value={update.progress}
                        ></progress>
                    {:else if update.isWorking}
                        <div class="update-activity">
                            <span class="settings-progress" role="progressbar" aria-label={update.status}></span>
                            <span class="update-detail" aria-hidden="true">{update.status}</span>
                        </div>
                    {/if}
                    {#if update.message}<span class="update-detail">{update.message}</span>{/if}
                    {#if update.actions.length}
                        <div class="update-actions">
                            {#each update.actions as action (action.name)}
                                <button
                                    type="button"
                                    class={["settings-button", action.isProminent && "widget-primary"]}
                                    aria-label={action.accessibilityLabel}
                                    title={action.help}
                                    onclick={() => model.perform(selected, action)}
                                >
                                    <SymbolIcon name={action.symbol} role={glyphs.compactControl} />
                                    {action.title}
                                </button>
                            {/each}
                        </div>
                    {/if}
                {/if}
            </div>
        {/key}
        {#if model.hasChoices}
            <div class="widget-stepper" role="group" aria-label={model.stepperLabel}>
                {#each model.cards as card, index (card.id)}
                    <button
                        type="button"
                        class="widget-step"
                        aria-label={model.stepLabel(card, index)}
                        aria-pressed={selected.id === card.id}
                        onclick={() => model.select(card)}
                    >
                        <span></span>
                    </button>
                {/each}
            </div>
        {/if}
    </div>
{/if}

<style>
    .sidebar-widget-deck {
        position: relative;
        flex: none;
        padding-block-end: calc(var(--widget-peek) * var(--widget-peek-count));
        margin-block-end: var(--ohm-space-extraSmall);
        isolation: isolate;
    }

    .widget-surface {
        border: var(--ohm-layout-hairline) solid var(--ohm-divider);
        border-radius: var(--sidebar-layer-radius, var(--ohm-sidebar-radius-default));
        background: var(--window-material-fill, var(--ohm-flyout));
        color: var(--ohm-display-ink);
        box-shadow: var(--ohm-elevation-control), var(--ohm-elevation-card);
    }

    .widget-face {
        --fg: var(--ohm-display-ink);
        --fg-secondary: var(--ohm-secondary-ink);
        --surface: color-mix(in srgb, var(--fg) calc(var(--ohm-opacity-hover) * 100%), transparent);
        --settings-primary: var(--primary-rgb);
        --settings-accent: light-dark(rgb(var(--ohm-accent-text-light)), rgb(var(--ohm-accent-text-dark)));
        --settings-hairline: var(--ohm-divider);
        display: flex;
        position: relative;
        flex-direction: column;
        gap: var(--ohm-space-extraSmall);
        min-inline-size: 0;
        padding: var(--ohm-space-medium);
    }

    .widget-back {
        position: absolute;
        inset: calc(var(--widget-peek) * var(--widget-depth)) calc(var(--ohm-space-extraSmall) * var(--widget-depth))
            calc(var(--widget-peek) * (var(--widget-peek-count) - var(--widget-depth)));
        pointer-events: none;
    }

    .widget-icon.chrome-button {
        inline-size: var(--widget-hit-target);
        block-size: var(--widget-hit-target);
        min-inline-size: var(--widget-hit-target);
        padding: 0;
    }

    .widget-icon.prominent {
        inline-size: var(--widget-playback);
        block-size: var(--widget-playback);
        border-radius: 50%;
        background: color-mix(in srgb, currentColor calc(var(--ohm-opacity-chrome-surface) * 100%), transparent);
    }

    .corner {
        position: absolute;
        inset-block-start: var(--ohm-space-extraSmall);
        inset-inline-end: var(--ohm-space-extraSmall);
        z-index: 1;
    }

    .owner,
    .media-identity,
    .widget-step {
        appearance: none;
        color: inherit;
        border: 0;
        background: transparent;
        min-inline-size: 0;
        text-align: start;
        cursor: pointer;
    }

    .widget-title,
    .media-title,
    .media-detail,
    .update-detail {
        overflow: hidden;
        text-overflow: ellipsis;
        white-space: nowrap;
    }

    .widget-title {
        font: var(--ohm-type-control-title);
        font-weight: 600;
    }

    .owner {
        min-block-size: var(--widget-control);
        margin-block-start: calc(-1 * var(--ohm-space-extraSmall));
        padding-inline: 0 calc(var(--widget-control) + var(--ohm-space-extraSmall));
        padding-block: 0;
    }

    .media-identity,
    .update-header {
        display: flex;
        align-items: center;
        gap: var(--ohm-space-small);
    }

    .media-identity {
        padding: 0;
        border-radius: var(--ohm-radius-compact);
    }

    .media-identity:hover,
    .owner:hover {
        background: color-mix(in srgb, currentColor calc(var(--ohm-opacity-hover) * 100%), transparent);
    }

    .media-identity:active,
    .owner:active {
        background: color-mix(in srgb, currentColor calc(var(--ohm-opacity-selection) * 100%), transparent);
    }

    .widget-identity {
        display: grid;
        gap: var(--ohm-space-extraExtraSmall);
        min-inline-size: 0;
    }

    .media-artwork {
        display: grid;
        flex: none;
        place-items: center;
        inline-size: var(--widget-artwork);
        block-size: var(--widget-artwork);
        overflow: hidden;
        border-radius: var(--ohm-radius-compact);
        background: color-mix(in srgb, currentColor calc(var(--ohm-opacity-chrome-surface) * 100%), transparent);
    }

    .media-artwork img,
    .favicon img {
        display: block;
        width: 100%;
        height: 100%;
        object-fit: contain;
    }

    .favicon img {
        inline-size: var(--widget-favicon);
        block-size: var(--widget-favicon);
        border-radius: var(--ohm-radius-compact);
    }

    .media-title {
        display: -webkit-box;
        -webkit-box-orient: vertical;
        -webkit-line-clamp: 2;
        line-clamp: 2;
        white-space: normal;
        overflow-wrap: anywhere;
        font: var(--ohm-type-metadata);
        font-weight: 600;
    }

    .media-detail {
        color: var(--ohm-secondary-ink);
        font: var(--ohm-type-compact-metadata);
    }

    .media-transport {
        display: grid;
        grid-template-columns: 1fr auto 1fr;
        align-items: center;
    }

    .media-playback {
        grid-column: 2;
        display: flex;
        align-items: center;
        gap: var(--ohm-space-small);
    }

    .volume {
        grid-column: 3;
        justify-self: end;
    }

    .update-header {
        align-items: start;
        padding-inline-end: var(--widget-control);
    }

    .update-badge {
        flex: none;
    }

    .update-detail {
        font: var(--ohm-type-metadata);
        color: var(--ohm-secondary-ink);
    }

    .update-header button {
        justify-self: start;
        padding: 0;
        text-align: start;
    }

    .update-activity,
    .update-actions {
        display: flex;
        flex-wrap: wrap;
        align-items: center;
        gap: var(--ohm-space-small);
    }

    .update-actions > button {
        display: inline-flex;
        flex: auto;
        align-items: center;
        justify-content: center;
        gap: var(--ohm-space-extraSmall);
    }

    .settings-button.widget-primary {
        background: light-dark(rgb(var(--ohm-accent-light)), rgb(var(--ohm-accent-dark)));
        color: light-dark(var(--ohm-paper), var(--ohm-ink));
    }

    .widget-stepper {
        position: absolute;
        inset-inline-end: calc(-1 * var(--ohm-space-small));
        inset-block: 0;
        display: flex;
        flex-direction: column;
        justify-content: safe center;
        max-block-size: 100%;
        overflow: auto;
    }

    .widget-step {
        display: grid;
        place-items: center;
        inline-size: var(--widget-control);
        min-block-size: calc(var(--widget-control) / 2);
        padding: 0;
    }

    .widget-step > span {
        inline-size: var(--widget-dot);
        block-size: var(--widget-dot);
        border-radius: 50%;
        background: currentColor;
        opacity: var(--ohm-opacity-disabled);
    }

    .widget-step[aria-pressed="true"] > span,
    .widget-step:hover > span {
        opacity: 1;
    }

    @media (forced-colors: active) {
        .widget-surface,
        .media-artwork {
            border-color: ButtonText;
        }

        .widget-step > span {
            border: var(--ohm-layout-hairline) solid ButtonText;
        }

        .widget-step[aria-pressed="true"] > span {
            background: Highlight;
            border-color: Highlight;
            forced-color-adjust: none;
        }
    }
</style>
