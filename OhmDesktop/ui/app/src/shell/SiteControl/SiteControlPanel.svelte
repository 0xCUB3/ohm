<script lang="ts">
    import { untrack } from "svelte";

    import { ShortcutCommand, SiteControlLabel, type SiteControlPageLink } from "@ohm/contracts";
    import { glyphs } from "@ohm/design";

    import { Presence } from "../../animation/Presence";
    import { Button } from "../../settings/controls";
    import SymbolIcon from "../../SymbolIcon.svelte";
    import MenuIconView from "../ContextMenu/MenuIconView.svelte";
    import { SiteExtensionsSection } from "../ExtensionActions";
    import TabIcon from "../Sidebar/TabIcon.svelte";
    import { SurfaceFocus } from "../SurfaceFocus";
    import Permissions from "./Permissions.svelte";
    import SiteBlocking from "./SiteBlocking.svelte";
    import SiteControlActionsPage from "./SiteControlActionsPage.svelte";
    import SiteControlActionTiles from "./SiteControlActionTiles.svelte";
    import { SiteControlPanelModel, type SiteControlPanelSource } from "./SiteControlPanelModel.svelte";
    import SiteControlQrPage from "./SiteControlQrPage.svelte";
    import SiteControlRow from "./SiteControlRow.svelte";
    import SitePermissionRequest from "./SitePermissionRequest.svelte";

    let source: SiteControlPanelSource = $props();
    const model = untrack(() => new SiteControlPanelModel(source));
    const reader = $derived(source.reader?.state);
</script>

{#if model.content}
    {@const content = model.content}
    {@const waiting = model.waiting}
    {@const arrow = model.arrow}
    {@const qrLink = source.popover.qrLink}
    {@const nav = content.navigation}
    {@const page = model.page}
    {@const link = model.pageLink}
    <div
        bind:this={model.element}
        class="site-control-panel"
        role={waiting ? "alertdialog" : "dialog"}
        aria-label={waiting?.title ?? SiteControlLabel.controls.text}
        {@attach SurfaceFocus.hold(false)}
        tabindex="-1"
        style:--site-control-left={model.leftOffset}
        style:--site-control-top={model.topOffset}
        style:--site-control-width="{model.preferredWidth}px"
        style:transform-origin={arrow?.origin}
        transition:Presence.surface|global={model.presence}
    >
        {#if arrow}
            <svg
                class="site-control-arrow"
                width="28"
                height="11"
                viewBox="0 0 28 11"
                style:left={arrow.left}
                style:top={arrow.top}
                style:bottom={arrow.bottom}
                style:transform={arrow.transform}
                aria-hidden="true"
            >
                <path
                    d="M0 11c4 0 6.5-1.6 8.6-3.7l3.6-3.6a2.5 2.5 0 0 1 3.6 0l3.6 3.6C21.5 9.4 24 11 28 11z"
                    fill="currentColor"
                />
            </svg>
        {/if}
        <div class="site-control-frame" style:height={model.pageHeight}>
            {#if qrLink}
                <div class="site-control-content subpage" transition:Presence.surface={model.subpagePresence}>
                    <SiteControlQrPage
                        link={qrLink}
                        host={content.host}
                        onBack={() => model.back()}
                        onCopy={() => model.actions.copyLink(qrLink)}
                    />
                </div>
            {:else if page && link}
                {@const view = page.view({
                    moreActions,
                    connection,
                    extensions: extensionsPage,
                    blocking: blockingPage,
                    permissions,
                    siteData,
                    downloads,
                })}
                <div class="site-control-content" transition:Presence.surface={model.subpagePresence}>
                    <div class="page-header">
                        <button
                            type="button"
                            class="quiet-button"
                            data-site-back
                            aria-label={SiteControlLabel.back.text}
                            onclick={() => model.back()}
                        >
                            <SymbolIcon name="chevron.left" role={glyphs.compactControl} />
                        </button>
                        <div class="page-title">
                            <h2>{model.pageTitle(link)}</h2>
                            {#if link.host}<span class="site-control-host">{link.host}</span>{/if}
                        </div>
                        {#if page.canEdit}
                            <button
                                type="button"
                                class="quiet-button edit"
                                aria-label={model.editLabel}
                                onclick={() => model.toggleEditing()}
                            >
                                <SymbolIcon name={model.editSymbol} role={glyphs.compactControl} />
                            </button>
                        {/if}
                    </div>
                    {#if page.scrolls}
                        <div class="site-control-scroll">{@render view()}</div>
                    {:else}
                        {@render view()}
                    {/if}
                </div>
            {:else}
                <div
                    class="site-control-content"
                    bind:offsetHeight={model.rootHeight}
                    transition:Presence.surface={model.rootPresence}
                >
                    <div class="identity">
                        <span class="identity-icon">
                            {#if source.tab}
                                <TabIcon
                                    session={source.session}
                                    pageId={content.target.pageId}
                                    tab={source.tab}
                                    size={glyphs.row.size}
                                />
                            {:else}
                                <SymbolIcon name="globe" role={glyphs.row} />
                            {/if}
                        </span>
                        <div class="site-control-header">
                            <span class="site-control-title">{content.heading}</span>
                            {#if nav.connection}
                                {@const link = nav.connection}
                                <button
                                    type="button"
                                    class="connection-link"
                                    aria-label={model.connectionName}
                                    data-site-page={link.title.name}
                                    onclick={() => model.open(link)}
                                >
                                    <SymbolIcon name={content.connection.addressSymbol} role={glyphs.badge} />
                                    <span class="site-control-host">{content.host ?? content.connection.title}</span>
                                    <SymbolIcon name="chevron.right" role={glyphs.badge} />
                                </button>
                            {/if}
                        </div>
                        {#if nav.space}
                            {@const space = nav.space}
                            {#if space.menu}
                                {@const menu = space.menu}
                                <button
                                    type="button"
                                    class="space-chip"
                                    aria-haspopup="menu"
                                    aria-label={SiteControlLabel.spaceChip.text.replace("%@", space.name)}
                                    title={SiteControlLabel.openInAnotherSpace.text}
                                    onclick={(event) => model.openSpaceMenu(event.currentTarget, menu)}
                                >
                                    <MenuIconView icon={space.icon} />
                                    <span>{space.name}</span>
                                    <SymbolIcon name="chevron.down" role={glyphs.badge} />
                                </button>
                            {:else}
                                <span class="space-chip">
                                    <MenuIconView icon={space.icon} /><span>{space.name}</span>
                                </span>
                            {/if}
                        {/if}
                    </div>
                    <div class="site-control-scroll">
                        {#if content.actions.length}
                            <div class="section-heading">
                                <span>{SiteControlLabel.actions.text}</span>
                                <button
                                    type="button"
                                    class="quiet-button edit"
                                    aria-label={SiteControlLabel.editTopActions.text}
                                    data-site-page={SiteControlLabel.editActions.name}
                                    onclick={() => model.editActions()}
                                >
                                    {SiteControlLabel.edit.text}
                                </button>
                            </div>
                            <SiteControlActionTiles {model} target={content.target} />
                        {/if}
                        {#if waiting}
                            {#key waiting.promptId}
                                <SitePermissionRequest {waiting} />
                            {/key}
                        {/if}
                        {#if model.shownNotice}
                            {@const shownNotice = model.shownNotice}
                            {@const cue = shownNotice.presentation}
                            <div class="site-popup-notice" role="group" aria-label={cue.title}>
                                <span class="site-popup-title">
                                    <SymbolIcon name={cue.symbol} role={glyphs.row} />
                                    {cue.title}
                                </span>
                                <span class="site-popup-guidance">{cue.guidance}</span>
                                {#if cue.allowTitle}
                                    <Button
                                        classes="setup-button primary site-popup-allow"
                                        label={cue.allowAccessibilityTitle ?? undefined}
                                        title={cue.allowHint ?? undefined}
                                        onClick={() => model.actions.allow(shownNotice)}
                                    >
                                        {cue.allowTitle}
                                    </Button>
                                {/if}
                            </div>
                        {/if}
                        {#if model.showsExtensions}
                            {@render extensions(false)}
                        {/if}
                        {#if content.blocking && nav.blocking}
                            {@render blocking(nav.blocking.link)}
                            <div class="badges">
                                {#each nav.blocking.badges as badge (badge.symbol)}
                                    <span class:active={badge.isActive}>
                                        <SymbolIcon name={badge.symbol} role={glyphs.badge} />
                                        {badge.title}
                                    </span>
                                {/each}
                            </div>
                        {/if}
                        {#if reader?.canToggle}
                            <div class="site-control-actions">
                                <button
                                    type="button"
                                    class="site-control-action labelled"
                                    aria-pressed={reader.isActive}
                                    onclick={() => source.reader?.toggle()}
                                >
                                    <SymbolIcon name={reader.symbol} role={glyphs.row} />
                                    <span>{reader.siteControlsTitle}</span>
                                    <span class="site-reader-status">{reader.siteControlsStatus}</span>
                                </button>
                            </div>
                        {/if}
                        {#if nav.zoom}
                            <SiteControlRow title={SiteControlLabel.zoom.text} symbol="textformat.size">
                                {#snippet trailing()}
                                    <div class="zoom" role="group" aria-label={SiteControlLabel.pageZoom.text}>
                                        <button
                                            type="button"
                                            class="quiet-button"
                                            disabled={!nav.zoom?.canZoomOut}
                                            aria-label={ShortcutCommand.zoomOut.title}
                                            onclick={() =>
                                                model.actions.command(ShortcutCommand.zoomOut, content.target)}
                                        >
                                            <SymbolIcon name="minus" role={glyphs.compactControl} />
                                        </button>
                                        <button
                                            type="button"
                                            class="quiet-button zoom-value"
                                            disabled={!nav.zoom?.canReset}
                                            title={ShortcutCommand.actualSize.title}
                                            aria-label={ShortcutCommand.actualSize.title}
                                            {...{ "aria-description": `${nav.zoom?.percentage}%` }}
                                            onclick={() =>
                                                model.actions.command(ShortcutCommand.actualSize, content.target)}
                                        >
                                            {nav.zoom?.percentage}%
                                        </button>
                                        <button
                                            type="button"
                                            class="quiet-button"
                                            disabled={!nav.zoom?.canZoomIn}
                                            aria-label={ShortcutCommand.zoomIn.title}
                                            onclick={() =>
                                                model.actions.command(ShortcutCommand.zoomIn, content.target)}
                                        >
                                            <SymbolIcon name="plus" role={glyphs.compactControl} />
                                        </button>
                                    </div>
                                {/snippet}
                            </SiteControlRow>
                        {/if}
                        <div class="site-control-divider"></div>
                        <div>
                            {#each nav.rootPages as link (link.title)}
                                <SiteControlRow
                                    title={link.title.text}
                                    symbol={link.symbol}
                                    value={link.value}
                                    page={link.title.name}
                                    onClick={() => model.open(link)}
                                />
                            {/each}
                        </div>
                    </div>
                </div>
            {/if}
        </div>
    </div>

    {#snippet moreActions()}
        <SiteControlActionsPage {model} {content} />
    {/snippet}

    {#snippet connection()}
        {@const connection = content.connection}
        <div class="site-security">
            <span class={["site-security-label", connection.tone?.name ?? "quiet"]}>
                <SymbolIcon name={connection.symbol} role={glyphs.row} />
                {connection.title}
            </span>
            {#if connection.originName}
                <span class="site-security-origin">{connection.originName}</span>
            {/if}
            {#if connection.reviewTitle}
                <SiteControlRow
                    title={connection.reviewTitle}
                    symbol="checkmark.seal"
                    onClick={() => model.actions.review()}
                />
            {/if}
            {#if connection.detail}<span class="site-security-detail">
                    {connection.detail}
                </span>{/if}
        </div>
    {/snippet}

    {#snippet extensionsPage()}
        {@render extensions(true)}
    {/snippet}

    {#snippet blockingPage()}
        {#if nav.blocking}
            {@render blocking()}
            {#each nav.blocking.actions as action (action.action)}
                <SiteControlRow
                    title={action.title}
                    symbol={action.symbol}
                    inactive={!action.isAvailable}
                    onClick={() => model.actions.press(action, content.target)}
                />
            {/each}
            <SiteControlRow
                title={SiteControlLabel.blockingLevel.text}
                symbol="shield"
                value={nav.blocking.level}
                onClick={() => model.actions.blockingSettings()}
            />
            {#if nav.space}<p class="detail">
                    {SiteControlLabel.blockingInSpace.text.replace("%@", nav.space.name)}
                </p>{/if}
        {/if}
    {/snippet}

    {#snippet permissions()}
        <Permissions panel={model} rows={content.permissions} />
    {/snippet}

    {#snippet siteData()}
        {#each content.dataActions as row (row.request.category.name)}
            <SiteControlRow
                title={row.title}
                symbol={row.symbol ?? "externaldrive"}
                subtitle={row.subtitle?.text}
                onClick={() => void model.actions.clear(row)}
            />
        {/each}
    {/snippet}

    {#snippet downloads()}
        {#if nav.downloads.recent.length}
            <h3 class="section-name">
                {SiteControlLabel.inSpace.text.replace("%@", nav.downloads.spaceName)}
            </h3>
        {/if}
        {#each nav.downloads.recent as download (download.id)}
            <SiteControlRow
                title={download.filename}
                symbol={download.phase.symbol ?? "doc"}
                subtitle={download.phase.title}
                value={download.percentage === null ? null : `${download.percentage}%`}
            />
        {/each}
        <SiteControlRow
            title={SiteControlLabel.showAllDownloads.text}
            symbol="arrow.down.circle"
            onClick={() => model.actions.command(ShortcutCommand.showDownloads, content.target, true)}
        />
    {/snippet}

    {#snippet extensions(expanded: boolean)}
        <SiteExtensionsSection
            session={source.session}
            menus={source.menus}
            space={source.space}
            pageId={content.target.pageId}
            pageKey={model.extensionPageKey}
            prepared={source.popover.preparedExtensions}
            hasInstall={!!content.install}
            {expanded}
            onRun={(run) => model.actions.runExtension(run)}
            onManage={() => model.manageExtensions(expanded)}
        />
        {#if content.install}
            {@const offer = content.install}
            <SiteControlRow title={offer.title} symbol="plus.app" onClick={() => model.actions.install(offer)} />
        {/if}
    {/snippet}

    {#snippet blocking(link?: SiteControlPageLink)}
        {#if content.blocking}
            {@const reading = content.blocking}
            <SiteBlocking
                detail={nav.blocking?.detail}
                {reading}
                {link}
                panel={model}
                onToggle={() => void model.actions.block(reading, content.target)}
            />
        {/if}
    {/snippet}
{/if}

<style>
    .identity,
    .page-header,
    .section-heading,
    .connection-link,
    .space-chip,
    .zoom {
        display: flex;
        align-items: center;
        gap: var(--ohm-space-extraSmall);
    }

    .identity-icon,
    .quiet-button {
        display: grid;
        place-items: center;
        min-width: var(--ohm-layout-site-controls-chip-height);
        min-height: var(--ohm-layout-site-controls-chip-height);
        border-radius: var(--ohm-radius-compact);
        background: var(--site-tile);
    }

    .site-control-header,
    .page-title {
        display: grid;
        flex: 1;
        min-width: 0;
    }

    .page-title h2 {
        margin: 0;
        text-align: center;
        font: var(--ohm-type-label);
    }

    .page-title .site-control-host {
        text-align: center;
    }

    .section-heading {
        justify-content: space-between;
    }

    .section-heading span,
    .section-name,
    .detail {
        margin: 0;
        color: var(--prompt-ink-secondary);
        font: var(--ohm-type-metadata);
    }

    .section-heading span {
        text-transform: uppercase;
    }

    .connection-link {
        min-width: 0;
        align-self: flex-start;
        max-width: 100%;
        border-radius: var(--ohm-radius-compact);
    }

    .space-chip {
        flex-shrink: 0;
        max-width: 42%;
        min-height: var(--ohm-layout-site-controls-chip-height);
        padding-inline: var(--ohm-space-extraSmall);
        border-radius: var(--ohm-radius-compact);
        background: var(--site-tile);
        font: var(--ohm-type-metadata);
    }

    .badges {
        display: flex;
        flex-wrap: wrap;
        gap: var(--ohm-space-extraSmall);
    }

    .badges > span {
        display: inline-flex;
        align-items: center;
        gap: var(--ohm-space-extraExtraSmall);
        padding: var(--ohm-space-extraExtraSmall) var(--ohm-space-extraSmall);
        border-radius: var(--ohm-radius-compact);
        background: var(--site-tile);
        color: var(--prompt-ink-secondary);
        font: var(--ohm-type-metadata);
    }

    .badges .active {
        color: var(--site-accent);
    }

    .space-chip > span {
        overflow: hidden;
        text-overflow: ellipsis;
        white-space: nowrap;
    }

    .edit,
    .zoom-value {
        padding-inline: var(--ohm-space-extraSmall);
        font: var(--ohm-type-note);
    }

    button.quiet-button:hover:enabled,
    button.space-chip:hover,
    .connection-link:hover {
        background: var(--site-tile-hover);
    }

    button.quiet-button:disabled {
        opacity: var(--ohm-opacity-disabled);
    }
</style>
