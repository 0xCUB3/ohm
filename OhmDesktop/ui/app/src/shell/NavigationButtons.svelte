<script lang="ts">
    import type { PageState } from "@ohm/contracts";
    import { glyphs } from "@ohm/design";

    import type { Browsing } from "../core/Browsing";
    import { GlyphReplacement } from "../palette/CommandPalette/GlyphReplacement";
    import SymbolIcon from "../SymbolIcon.svelte";
    import ChromeButton from "./ChromeButton.svelte";
    import type { CoreMenuPresenter } from "./ContextMenu/CoreMenuPresenter";
    import { NavigationButtonsModel } from "./NavigationButtonsModel.svelte";
    import { NavigationHistoryControl } from "./NavigationHistoryControl";
    import { RovingFocus } from "./RovingFocus";
    import { PageReloadModel } from "./Sidebar/PageReloadModel.svelte";

    /**
     * Back, forward, and reload or stop, for the page the window shows, as the
     * Mac's sidebar draws them at its top trailing side: thin chevrons and the
     * circular arrow at the Mac's 15-point symbol size in 30-point targets,
     * bright while they can act. Back and Forward list their history when
     * right-clicked or held.
     */
    let {
        browsing,
        menus,
        windowId,
        page,
    }: { browsing: Browsing; menus: CoreMenuPresenter; windowId: string; page: PageState | null } = $props();

    const model = new NavigationButtonsModel({
        get browsing() {
            return browsing;
        },
        get menus() {
            return menus;
        },
        get windowId() {
            return windowId;
        },
        get page() {
            return page;
        },
    });
    const reload = new PageReloadModel(model);
</script>

<!-- The span hears the right click and the held press, which a disabled button would swallow. -->
<div class="navigation-toolbar" role="toolbar" aria-label={model.toolbarLabel} {@attach RovingFocus.toolbar.attach()}>
    {#each NavigationHistoryControl.all as control (control.direction.name)}
        <span
            class="navigation-history-control"
            role="presentation"
            onpointerdown={(event) => model.press(control, event)}
            onpointermove={(event) => model.pointerMoved(event)}
            onpointerup={() => model.releaseHold()}
            onpointercancel={() => model.releaseHold()}
            onpointerleave={() => model.releaseHold()}
            oncontextmenu={(event) => model.openMenu(control, event)}
        >
            <ChromeButton
                symbol={control.symbol}
                label={control.label}
                disabled={!model.isAvailable(control)}
                className="navigation-button"
                role={glyphs.toolbar}
                size={23}
                onClick={(_button, event) => model.navigate(control, event)}
            />
        </span>
    {/each}
    <ChromeButton
        label={model.reloadLabel}
        disabled={!model.hasPage}
        className="navigation-button"
        onClick={() => reload.activate()}
    >
        <span class="reload-glyph" bind:this={reload.icon} aria-hidden="true">
            {#key reload.symbol}
                <span transition:GlyphReplacement.control>
                    <SymbolIcon name={reload.symbol} size={glyphs.toolbar.size} />
                </span>
            {/key}
        </span>
    </ChromeButton>
</div>

<style>
    .reload-glyph {
        display: grid;
        place-items: center;
    }

    .reload-glyph > span {
        grid-area: 1 / 1;
        display: grid;
    }
</style>
