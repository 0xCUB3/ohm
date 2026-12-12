<script lang="ts">
    import { untrack } from "svelte";

    import { DesignLayout, type SettingsDestination, SettingsItem } from "@ohm/contracts";

    import AppIcon from "../shell/AppIcon.svelte";
    import { RovingFocus } from "../shell/RovingFocus";
    import { SpaceIdentityIcon } from "../spaces/SpaceIdentity";
    import SymbolIcon from "../SymbolIcon.svelte";
    import { AddressSettingsModel } from "./AddressSettingsModel.svelte";
    import PasswordSettings from "./PasswordSettings.svelte";
    import { PaymentCardSettingsModel } from "./PaymentCardSettingsModel.svelte";
    import SettingsPage from "./SettingsPage.svelte";
    import { SettingsViewModel, type SettingsViewSource } from "./SettingsViewModel.svelte";
    import SpacePage from "./SpacePage.svelte";
    import "./settings.css";

    let source: SettingsViewSource = $props();
    const model = untrack(() => new SettingsViewModel(source));
    const addresses = untrack(() => new AddressSettingsModel(source.session));
    const cards = untrack(() => new PaymentCardSettingsModel(source.session));
</script>

{#snippet pageRow(destination: SettingsDestination)}
    {@const selected = model.selectsPage(destination)}
    <div role="listitem" class="settings-nav-item">
        <button
            type="button"
            class={["settings-nav-row", selected && "selected"]}
            aria-current={selected || undefined}
            onclick={() => model.navigation.showPage(destination)}
        >
            <span class="settings-nav-symbol" style:--nav-tint={model.tint(destination)}>
                <SymbolIcon name={destination.symbol} size={18} strokeWidth={2.4} />
            </span>
            <span class="settings-nav-title">{destination.navigationTitle}</span>
        </button>
    </div>
{/snippet}

{#if model.navigation.isReady}
    <div class="settings" data-testid="settings">
        <aside class="settings-sidebar" aria-label={model.settingsTitle}>
            <div class="settings-build">
                <AppIcon size={DesignLayout.settingsBuildIcon.points} />
                <div>
                    <div class="settings-build-name">{SettingsItem.appIdentity.title}</div>
                    <div class="settings-build-detail">{model.version}</div>
                    <div class="settings-build-detail" aria-hidden={!model.credit.current}>
                        {model.credit.current ?? ""}
                    </div>
                </div>
            </div>
            <div class="settings-search">
                <SymbolIcon name="magnifyingglass" size={13} />
                <input
                    bind:value={model.search}
                    placeholder={model.labels.searchSettings.text}
                    aria-label={model.labels.searchSettings.text}
                />
                <button
                    type="button"
                    inert={!model.search}
                    class:shown={model.search}
                    aria-label={model.labels.clear.text}
                    onclick={() => model.clearSearch()}
                >
                    <SymbolIcon name="xmark.circle.fill" size={13} />
                </button>
            </div>
            <nav class="settings-nav" aria-label={model.settingsTitle} {@attach RovingFocus.settings.attach()}>
                <div class="settings-nav-list" role="list">
                    {#each model.leading as destination (destination.tag)}{@render pageRow(destination)}{/each}
                </div>
                {#if model.listedSpaces.length > 0}
                    <div class="settings-nav-heading">
                        <span role="heading" aria-level="2">{model.spacesTitle}</span>
                        {#if model.offersSpaceActions}
                            <button
                                type="button"
                                class="settings-icon-button"
                                aria-label={model.arrangeLabel}
                                aria-pressed={model.arranging}
                                onclick={() => model.toggleArrangement()}
                            >
                                <SymbolIcon name={model.arrangeSymbol} size={12} />
                            </button>
                            <button
                                type="button"
                                class="settings-icon-button"
                                aria-label={model.labels.addSpace.text}
                                onclick={() => model.addSpace()}
                            >
                                <SymbolIcon name="plus" size={12} />
                            </button>
                        {/if}
                    </div>
                    <div class="settings-nav-list" role="list" aria-label={model.spacesTitle}>
                        {#each model.listedSpaces as space (space.id)}
                            {@const selected = model.selectedSpace?.id === space.id}
                            {@const sub = model.isSubSpace(space)}
                            <div class="settings-space-order" role="listitem">
                                <button
                                    type="button"
                                    class={["settings-nav-row space", selected && "selected", sub && "sub"]}
                                    aria-current={selected || undefined}
                                    onclick={() => model.showSpace(space.id)}
                                >
                                    <span class="settings-nav-symbol">
                                        <SpaceIdentityIcon
                                            symbol={space.settings.symbol}
                                            branding={space.settings.look}
                                            paint={space.settings.paint}
                                            size={18}
                                        />
                                    </span>
                                    <span class="settings-nav-title">{model.spaceName(space)}</span>
                                    {#if space.settings.requiresAuthentication}<SymbolIcon
                                            name="lock.fill"
                                            size={10}
                                            class="settings-nav-lock"
                                        />{/if}
                                </button>
                                {#if model.showsOrder}
                                    <button
                                        type="button"
                                        class="settings-icon-button"
                                        aria-label={model.moveUpLabel(space)}
                                        disabled={!model.canMoveSpace(space.id, -1)}
                                        onclick={() => model.moveSpace(space.id, -1)}
                                    >
                                        <SymbolIcon name="arrow.up" size={12} />
                                    </button>
                                    <button
                                        type="button"
                                        class="settings-icon-button"
                                        aria-label={model.moveDownLabel(space)}
                                        disabled={!model.canMoveSpace(space.id, 1)}
                                        onclick={() => model.moveSpace(space.id, 1)}
                                    >
                                        <SymbolIcon name="arrow.down" size={12} />
                                    </button>
                                {/if}
                            </div>
                        {/each}
                    </div>
                {/if}
                {#if model.trailing.length > 0}<div class="settings-nav-gap"></div>{/if}
                <div class="settings-nav-list" role="list">
                    {#each model.trailing as destination (destination.tag)}{@render pageRow(destination)}{/each}
                </div>
            </nav>
        </aside>
        <div class="settings-divider"></div>
        <main class="settings-page">
            {#if model.showsPasswords}
                <header class="settings-page-header"><h2>{model.destination?.title}</h2></header>
                <div class="settings-scroll" {...model.pageScroll}>
                    {#if source.acceptsPasswordActions}
                        <PasswordSettings session={source.session} space={source.shownSpace.id} />
                    {/if}
                    {#if addresses.available}
                        <div class="settings-column">
                            <section class="settings-form" aria-label={addresses.title}>
                                <div class="settings-row">
                                    <button
                                        class="sheet-button"
                                        type="button"
                                        disabled={!source.acceptsPasswordActions}
                                        onclick={() => addresses.open()}
                                    >
                                        <SymbolIcon name={addresses.symbol} />{addresses.title}
                                    </button>
                                    <small>{addresses.caption}</small>
                                </div>
                            </section>
                        </div>
                    {/if}
                    {#if cards.available}
                        <div class="settings-column">
                            <section class="settings-form" aria-label={cards.title}>
                                <div class="settings-row">
                                    <button
                                        class="sheet-button"
                                        type="button"
                                        disabled={!source.acceptsPasswordActions}
                                        onclick={() => cards.open()}
                                    >
                                        <SymbolIcon name={cards.symbol} />{cards.title}
                                    </button>
                                </div>
                            </section>
                        </div>
                    {/if}
                </div>
            {:else if model.destination && model.question}
                {@const parent = model.destination.parent}
                <header class="settings-page-header">
                    {#if parent}
                        <button
                            class="settings-icon-button"
                            aria-label={model.backLabel(parent)}
                            onclick={() => model.navigation.showPage(parent)}
                        >
                            <SymbolIcon name="chevron.left" size={16} />
                        </button>
                    {/if}
                    <h2>{model.destination.title}</h2>
                </header>
                {#key model.destination}
                    <div class="settings-scroll" {...model.pageScroll}>
                        <div class="settings-column">
                            <SettingsPage
                                session={source.session}
                                menus={source.menus}
                                navigation={model.navigation}
                                space={source.shownSpace}
                                question={model.question}
                                prepared={model.navigation.preparedPage}
                            />
                        </div>
                    </div>
                {/key}
            {:else}
                {#if model.selectedSpace}
                    <SpacePage settings={model} space={model.selectedSpace} />
                {/if}
            {/if}
        </main>
    </div>
{/if}
