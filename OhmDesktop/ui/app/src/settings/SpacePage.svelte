<script lang="ts">
    import { untrack } from "svelte";

    import { SpaceIdentityIcon } from "../spaces/SpaceIdentity";
    import SymbolIcon from "../SymbolIcon.svelte";
    import { Group, Segmented } from "./controls";
    import SettingsPage from "./SettingsPage.svelte";
    import { SpaceAppearance } from "./SpaceAppearance";
    import { SpacePageModel, type SpacePageSource } from "./SpacePageModel.svelte";

    let source: SpacePageSource = $props();
    const model = untrack(() => new SpacePageModel(source));
</script>

<!--
  BrowserSpaceGroupOhmRow: the Spaces of the group the page edits, as a
  row of ohms between the header and the tabs. Choosing a ohm opens that
  Space's page, + starts another Sub-Space, and each ohm's menu moves it
  within the group (a Sub-Space), moves it to another group, separates it or
  deletes it. A Space on its own shows its one ohm and +, which is how its
  first Sub-Space starts, so the row never comes or goes. The Mac's ohms
  also drag; here the menu moves them.
-->
{#snippet groupOhmRow()}
    <div
        class="settings-group-ohms"
        role="group"
        aria-label={model.labels.subSpaces.text}
        data-testid="space-group-ohms"
    >
        <div class="settings-group-well">
            {#each model.members as member (member.id)}
                <button
                    type="button"
                    class={`settings-group-ohm${member.id === model.space.id ? " selected" : ""}`}
                    title={member.settings.name}
                    aria-label={member.settings.name}
                    aria-current={member.id === model.space.id || undefined}
                    data-testid={`space-group-ohm-${member.id}`}
                    onclick={() => model.openSpace(member.id)}
                    oncontextmenu={(event) => model.openGroupMenu(event, member.id)}
                >
                    <SpaceIdentityIcon
                        symbol={member.settings.symbol}
                        branding={member.settings.look}
                        paint={member.settings.paint}
                        size={20}
                    />
                </button>
            {/each}
        </div>
        <button
            type="button"
            class="settings-group-add"
            title={model.newSubSpace}
            aria-label={model.newSubSpace}
            data-testid="space-group-add-sub-space"
            disabled={!model.offersAnother}
            onclick={() => model.addSubSpace()}
        >
            <SymbolIcon name="plus" size={13} />
        </button>
    </div>
{/snippet}

<!--
  BrowserSettingsPrivateSpaceAccessSection: a locked Space's page holds only
  the Space and Unlock, under "Locked", until Windows Hello unlocks it.
-->
{#snippet lockedSpaceSection()}
    <div class="settings-scroll">
        <div class="settings-column">
            <Group title={model.labels.lockedSpace.text} footer={model.lockedFooter}>
                <div class="settings-row settings-locked-row" data-testid="settings-private-space-lock">
                    <SpaceIdentityIcon
                        symbol={model.space.settings.symbol}
                        branding={model.space.settings.look}
                        paint={model.space.settings.paint}
                        size={20}
                    />
                    <span class="settings-row-title">{model.space.settings.name}</span>
                    <span class="settings-spacer"></span>
                    <button
                        type="button"
                        class="settings-unlock"
                        disabled={model.anyAuthenticating}
                        aria-label={model.unlockLabel}
                        data-testid="settings-unlock-space"
                        onclick={() => model.unlock()}
                    >
                        <SymbolIcon name="lock.open.fill" size={12} />
                        {model.labels.unlockSpace.text}
                    </button>
                    {#if model.authenticating}
                        <button type="button" class="settings-unlock" onclick={() => model.cancelVerification()}>
                            {model.cancelText}
                        </button>
                    {/if}
                </div>
            </Group>
        </div>
    </div>
{/snippet}

<header class="settings-page-header space">
    <SpaceIdentityIcon
        symbol={model.space.settings.symbol}
        branding={model.space.settings.look}
        paint={model.space.settings.paint}
        size={26}
    />
    <input
        {@attach model.renameField}
        class="settings-space-name"
        value={model.draft}
        aria-label={model.labels.spaceName.text}
        placeholder={model.untitled}
        oninput={(event) => model.typeName(event)}
        onfocusout={() => model.commitName()}
        onkeydown={(event) => model.nameKey(event)}
    />
    <button
        type="button"
        class="settings-space-menu"
        aria-label={model.labels.spaceActions.text}
        title={model.labels.spaceActions.text}
        data-testid="space-settings-menu"
        onclick={(event) => model.openPageMenu(event)}
    >
        <SymbolIcon name="ellipsis.circle" size={16} />
    </button>
</header>
{#if !model.isPrivate}
    {@render groupOhmRow()}
{/if}
<!-- A locked Space shows its settings only once it's unlocked, as the Mac's page does. -->
{#if model.locked}
    {@render lockedSpaceSection()}
{:else}
    <div class="settings-space-tabs">
        <Segmented
            label={model.labels.spaceSettings.text}
            value={model.tab}
            onChange={(tab) => model.selectTab(tab)}
            choices={model.tabs}
        />
    </div>
    {#key model.scrollKey}
        <div class="settings-scroll" {...model.scroll}>
            <div class={model.column}>
                {#if model.showsAppearance}
                    {#key model.space.id}
                        <SpaceAppearance
                            session={model.session}
                            space={model.space}
                            prepared={model.navigation.preparedLook}
                        />
                    {/key}
                {:else}
                    <SettingsPage
                        session={model.session}
                        menus={model.menus}
                        navigation={model.navigation}
                        space={model.space}
                        question={model.question}
                        prepared={model.navigation.preparedPage}
                    />
                {/if}
            </div>
        </div>
    {/key}
{/if}
