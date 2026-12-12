<script lang="ts">
    import {
        SetupLabel,
        ShortcutCommand,
        SidebarLabel,
        SiteControlAction,
        type SpaceState,
        UtilitySurface,
    } from "@ohm/contracts";

    import type { WindowAppearance } from "../appearance/WindowAppearance.svelte";
    import ChromeButton from "../shell/ChromeButton.svelte";
    import { SpaceBanner } from "../shell/SpaceBanner";
    import StartPage from "../shell/StartPage.svelte";
    import { SpaceIdentityIcon } from "../spaces/SpaceIdentity";
    import type { SpacePaints } from "../spaces/SpacePaints.svelte";
    import SpaceSwitcher from "../spaces/SpaceSwitcher.svelte";
    import SymbolIcon from "../SymbolIcon.svelte";

    /**
     * BrowserSetupLiveWindow, as Windows can draw it: Ohm's window for the
     * Space Setup shows, at its real size, wearing that Space's look, with its
     * sidebar, its Spaces in the switcher and its Start Page. The Mac runs a
     * second core for a preview the person can use; Windows' host holds one, so
     * this one is still, and only follows the draft.
     */
    let {
        spaces,
        shownSpaceId,
        appearance,
        paints,
    }: {
        spaces: readonly SpaceState[];
        shownSpaceId: string | null;
        appearance: WindowAppearance;
        paints: SpacePaints;
    } = $props();

    const space = $derived(spaces.find((each) => each.id === shownSpaceId) ?? spaces[0]);
</script>

{#if space}
    {@const look = space.settings.look}
    <div
        aria-label={SetupLabel.preview.text}
        class="browser-window with-title-bar {paints.toneOf(space).readsLight
            ? 'reads-light'
            : 'reads-dark'} sidebar-docked setup-preview-window"
        role="img"
    >
        <SpaceBanner {spaces} spaceId={space.id} {paints} />
        <div class="sidebar-slot docked">
            <aside class="sidebar">
                <div class="address-area">
                    <div class="address-field">
                        <span class="address-progress" aria-hidden="true"></span>
                        <span class="address-summary">
                            <span class="address-domain placeholder">{SidebarLabel.addressPrompt.text}</span>
                        </span>
                    </div>
                </div>
                <div class="space-pages">
                    <div class="space-page">
                        <div class="space-header without-pins">
                            <span class="space-header-title">
                                <span class="space-header-identity">
                                    <span class="space-header-ohm">
                                        <SpaceIdentityIcon
                                            symbol={space.settings.symbol}
                                            branding={look}
                                            paint={space.settings.paint}
                                            size={20}
                                        />
                                    </span>
                                </span>
                                <span class="space-name">{space.settings.name}</span>
                            </span>
                            <ChromeButton
                                symbol="ellipsis"
                                label={SetupLabel.previewSpaceActions.text}
                                className="space-header-actions"
                            />
                        </div>
                        <div class="tab-list">
                            <section class="tab-section current-tabs">
                                <span class="sidebar-row new-tab-row">
                                    <span class="row-glyph"><SymbolIcon name="plus" size={14} /></span>
                                    <span class="row-title">{ShortcutCommand.newTab.title}</span>
                                </span>
                            </section>
                        </div>
                    </div>
                </div>
                <SpaceSwitcher {spaces} selectedId={space.id} {appearance} {paints} onSelect={() => undefined}>
                    {#snippet leading()}
                        <ChromeButton symbol="sidebar.left" label={SetupLabel.previewHideSidebar.text} />
                    {/snippet}
                    {#snippet trailing()}
                        <ChromeButton
                            symbol="archivebox"
                            label={UtilitySurface.archive.title}
                            className="common-lists-button"
                        />
                    {/snippet}
                </SpaceSwitcher>
            </aside>
        </div>
        <div class="space-content">
            <div class="space-content-page live">
                <div class="page-columns">
                    <div class="page-column focused">
                        <main class="page-card clear">
                            <StartPage
                                palette={null}
                                isPrivate={false}
                                bindings={[]}
                                tabs={[]}
                                obscured={false}
                                takesFocus={false}
                            />
                        </main>
                    </div>
                </div>
            </div>
        </div>
        <header class="title-bar">
            <div class="title-bar-navigation">
                <ChromeButton
                    symbol="chevron.left"
                    label={ShortcutCommand.back.title}
                    disabled
                    className="navigation-button"
                    size={23}
                />
                <ChromeButton
                    symbol="chevron.right"
                    label={ShortcutCommand.forward.title}
                    disabled
                    className="navigation-button"
                    size={23}
                />
                <ChromeButton
                    symbol="arrow.clockwise"
                    label={SiteControlAction.reloadPage.shortTitle}
                    disabled
                    className="navigation-button"
                    size={18}
                />
            </div>
            <span class="title-bar-drag"></span>
            <!-- Windows' own caption buttons, dimmed, where the Mac's preview dims its traffic lights. -->
            <div class="window-controls inactive" aria-hidden="true">
                <span class="window-control"></span>
                <span class="window-control"></span>
                <span class="window-control close"></span>
            </div>
        </header>
    </div>
{/if}
