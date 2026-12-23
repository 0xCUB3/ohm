<script lang="ts">
    import { untrack } from "svelte";

    import { SettingsDestination, SetupLabel, SetupWalkStep } from "@ohm/contracts";

    import { ProviderIcon } from "../../palette/CommandPalette";
    import type { Session } from "../../Session";
    import { BlockingSection } from "../../settings/AdBlockingPane";
    import { Group, Row } from "../../settings/controls";
    import DefaultBrowserGroup from "../../settings/DefaultBrowserGroup.svelte";
    import SymbolIcon from "../../SymbolIcon.svelte";
    import { SetupHomePageModel } from "./SetupHomePageModel.svelte";

    /**
     * BrowserSetupHomePage: what makes Ohm home, each choice taking effect at
     * once, as in Settings: the default browser, the search engine and the level
     * ad blocking blocks at.
     */
    let { session }: { session: Session } = $props();

    const page = untrack(() => new SetupHomePageModel(session));
    const searchId = $props.id();
</script>

<div class="setup-page-content">
    <h2 class="setup-page-heading">{SetupWalkStep.home.title}</h2>
    <DefaultBrowserGroup {session} />
    {#if page.catalog}
        <Group title={SettingsDestination.search.title}>
            <Row title={SetupLabel.searchWith.text} htmlFor={searchId}>
                <span class="setup-search-choice" data-testid="setup-default-search">
                    <ProviderIcon provider={page.catalog.default} size={20} />
                    <span class="settings-select">
                        <select
                            id={searchId}
                            value={page.catalog.default.name}
                            onchange={(event) => page.chooseSearch(event.currentTarget.value)}
                        >
                            {#each page.choices as provider (provider.name)}
                                <option value={provider.name}>{provider.title}</option>
                            {/each}
                        </select>
                        <SymbolIcon name="chevron.up.chevron.down" size={11} class="settings-select-glyph" />
                    </span>
                </span>
            </Row>
        </Group>
    {/if}
    {#if page.lists}
        <BlockingSection {session} lists={page.lists} title={SettingsDestination.adBlocking.title} />
    {/if}
</div>
