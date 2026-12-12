<script lang="ts">
    import { untrack } from "svelte";

    import type { SettingsRow } from "@ohm/contracts";

    import { Presence } from "../animation/Presence";
    import type { Session } from "../Session";
    import type { CoreMenuPresenter } from "../shell/ContextMenu/CoreMenuPresenter";
    import SymbolIcon from "../SymbolIcon.svelte";
    import type { SettingsCommits } from "./SettingsCommits";
    import ShortcutRow from "./ShortcutRow.svelte";
    import { ShortcutsModel } from "./ShortcutsModel.svelte";

    /** The keyboard shortcuts editor (`SettingsSurface.shortcuts`), as the Mac's BrowserShortcutSettingsView. */
    let {
        session,
        menus,
        commits,
    }: { row: SettingsRow; session: Session; menus: CoreMenuPresenter; commits: SettingsCommits } = $props();

    const shortcuts = new ShortcutsModel(
        untrack(() => session),
        untrack(() => menus),
        untrack(() => commits),
    );
</script>

<div class="shortcuts-editor">
    <div class="shortcuts-controls">
        <span class="settings-search-field">
            <SymbolIcon name="magnifyingglass" size={13} />
            <input
                value={shortcuts.search}
                placeholder={shortcuts.searchPlaceholder}
                aria-label={shortcuts.searchPlaceholder}
                oninput={(event) => shortcuts.setSearch(event.currentTarget.value)}
            />
        </span>
        <button
            type="button"
            class="settings-button"
            disabled={!shortcuts.canResetAll}
            onclick={() => shortcuts.requestResetAll()}
        >
            {shortcuts.resetAllTitle}
        </button>
    </div>
    {#if shortcuts.warning}
        <p
            class="shortcuts-warning"
            role="alert"
            in:Presence.transition={{ pose: { opacity: 0 }, timing: ShortcutsModel.warningFade }}
            out:Presence.transition={{ pose: { opacity: 0 }, timing: ShortcutsModel.warningFade }}
        >
            <SymbolIcon name="exclamationmark.triangle.fill" size={12} />{shortcuts.warning}
        </p>
    {/if}
    {#if shortcuts.emptyNotice}<p class="shortcuts-empty">{shortcuts.emptyNotice}</p>{/if}
    {#each shortcuts.groups as group (group.section.name)}
        <section class="settings-group">
            <div class="settings-group-header"><h3>{group.section.title}</h3></div>
            <div class="settings-card">
                {#each group.bindings as binding (binding.command.name)}
                    <ShortcutRow {binding} {shortcuts} />
                {/each}
            </div>
        </section>
    {/each}
    <p class="settings-footer">{shortcuts.guidance}</p>
</div>
