<script lang="ts">
    import { untrack } from "svelte";

    import type { Session } from "../Session";
    import SymbolIcon from "../SymbolIcon.svelte";
    import PasswordFileSheets from "./PasswordFileSheets.svelte";
    import { PasswordSettingsModel } from "./PasswordSettingsModel.svelte";

    let { session, space }: { session: Session; space: string } = $props();
    const model = new PasswordSettingsModel(
        untrack(() => session),
        {
            get space() {
                return space;
            },
        },
    );
</script>

<div class="settings-column password-settings" data-testid="password-settings">
    <div class="settings-form">
        <h3>Ohm Passwords</h3>
        <div class="settings-row">
            <label for="password-space">Space</label>
            <select
                id="password-space"
                value={model.space}
                disabled={model.busy}
                onchange={(event) => model.changeSpace(event.currentTarget.value)}
            >
                {#each model.list?.spaces ?? [] as space (space.id)}
                    <option value={space.id}>{space.name}{space.isLocked ? " (Locked)" : ""}</option>
                {/each}
            </select>
        </div>
        {#if model.available}
            <label class="settings-row">
                Use Ohm Passwords
                <input
                    type="checkbox"
                    checked={model.isEnabled}
                    onchange={(event) => model.setEnabled(event.currentTarget.checked)}
                />
            </label>
            {#if !model.isEnabled}
                <p>Saved passwords stay here until you delete them.</p>
            {/if}
        {/if}
    </div>

    <section class="settings-form" aria-label="Saved passwords">
        <h3>Saved passwords</h3>
        {#if model.failed}
            <p role="status">Ohm couldn’t read this Space’s saved passwords.</p>
        {:else if !model.list}
            <p role="status">Loading saved passwords…</p>
        {:else if model.locked}
            <p role="status">{model.unlockFailure ?? "This Space is locked."}</p>
            <button type="button" class="sheet-button" disabled={model.verifying} onclick={() => model.unlock()}>
                <SymbolIcon name="lock.open.fill" size={13} />{model.unlockLabel}
            </button>
        {:else if !model.available}
            <p role="status">Ohm couldn’t read this Space’s saved passwords.</p>
        {:else}
            <div class="password-controls">
                <label class="settings-search">
                    <SymbolIcon name="magnifyingglass" size={13} />
                    <input bind:value={model.search} aria-label="Search passwords" placeholder="Search passwords" />
                </label>
                <label>
                    Sort By
                    <select bind:value={model.sort}>
                        {#each model.sorts as sort (sort.id)}
                            <option value={sort.id}>{sort.title}</option>
                        {/each}
                    </select>
                </label>
                <label>
                    Filter
                    <select bind:value={model.concern}>
                        <option value="">All passwords</option>
                        {#each model.concerns as concern (concern.name)}
                            <option value={concern.name}>{concern.title}</option>
                        {/each}
                    </select>
                </label>
            </div>
            {#if model.records.length}
                <ul class="password-records">
                    {#each model.records as record (record.id)}
                        <li>
                            <label class="settings-row">
                                <input
                                    type="checkbox"
                                    checked={model.selects(record)}
                                    onchange={() => model.pick(record)}
                                />
                                <span class="settings-row-text">
                                    <span class="settings-row-title">{record.name || record.website}</span>
                                    <span class="settings-row-subtitle">{record.username}</span>
                                    {#each record.additionalSites as website (website)}
                                        <span class="settings-row-subtitle">{website}</span>
                                    {/each}
                                </span>
                                {#if model.ownerName(record)}
                                    <small>{model.ownerName(record)}</small>
                                {/if}
                                {#each record.concerns as concern (concern)}
                                    <small title={model.concernMessage(concern)}>{model.concernTitle(concern)}</small>
                                {/each}
                            </label>
                        </li>
                    {/each}
                </ul>
                <div class="password-controls">
                    <button type="button" class="sheet-button" onclick={() => model.selectAll()}>Select All</button>
                    <button
                        type="button"
                        class="sheet-button"
                        disabled={!model.single || model.busy}
                        onclick={() => model.perform(model.actions.edit)}
                    >
                        Edit
                    </button>
                    <button
                        type="button"
                        class="sheet-button"
                        disabled={!model.single || model.busy}
                        onclick={() => model.perform(model.actions.reveal)}
                    >
                        Reveal Password
                    </button>
                    <button
                        type="button"
                        class="sheet-button"
                        disabled={!model.single || model.busy}
                        onclick={() => model.perform(model.actions.copy)}
                    >
                        Copy Password
                    </button>
                    {#if model.canShowCode}
                        <button
                            type="button"
                            class="sheet-button"
                            disabled={model.busy}
                            onclick={() => model.perform(model.actions.showCode)}
                        >
                            Show Code
                        </button>
                    {/if}
                    {#if model.canShowNotes}
                        <button
                            type="button"
                            class="sheet-button"
                            disabled={model.busy}
                            onclick={() => model.perform(model.actions.notes)}
                        >
                            Show Notes
                        </button>
                    {/if}
                    <button
                        type="button"
                        class="sheet-button"
                        disabled={!model.selected.length || model.busy}
                        onclick={() => model.perform(model.actions.remove)}
                    >
                        Delete
                    </button>
                    {#if model.files.supported}
                        <button
                            type="button"
                            class="sheet-button"
                            disabled={!model.canExportSelection || model.busy}
                            onclick={() => model.files.warnBeforeExport(true)}
                        >
                            Export…
                        </button>
                    {/if}
                    <select
                        aria-label="Move to Space"
                        value=""
                        disabled={!model.selected.length || model.busy}
                        onchange={(event) => model.perform(model.actions.move, event.currentTarget.value)}
                    >
                        <option value="" disabled>Move to Space</option>
                        {#each model.destinations as destination (destination.id)}
                            <option value={destination.id}>{destination.name}</option>
                        {/each}
                    </select>
                </div>
            {:else}
                <p>{model.search || model.concern ? "No matches" : "No saved passwords"}</p>
            {/if}

            {#if model.list.unreadable > 0}
                <div class="settings-row" role="status">
                    <span>Ohm couldn’t read {model.list.unreadable} saved password(s).</span>
                    <button
                        type="button"
                        class="sheet-button"
                        disabled={model.busy}
                        onclick={() => model.perform(model.actions.removeUnreadable)}
                    >
                        Remove…
                    </button>
                </div>
            {/if}
            <button
                type="button"
                class="sheet-button"
                data-testid="add-password"
                disabled={!model.isEnabled || model.busy}
                onclick={() => model.perform(model.actions.add)}
            >
                <SymbolIcon name="plus" size={12} />Add Password
            </button>
            {#if model.files.supported}
                <button
                    type="button"
                    class="sheet-button"
                    disabled={!model.isEnabled || model.busy}
                    onclick={() => void model.files.import()}
                >
                    <SymbolIcon name="square.and.arrow.down" size={12} />Import Passwords…
                </button>
                <button
                    type="button"
                    class="sheet-button"
                    disabled={!model.ownedCount || model.busy}
                    onclick={() => model.files.warnBeforeExport(false)}
                >
                    <SymbolIcon name="square.and.arrow.up" size={12} />Export Passwords…
                </button>
                <PasswordFileSheets files={model.files} />
            {/if}
        {/if}
    </section>
</div>

<style>
    .password-controls {
        display: flex;
        flex-wrap: wrap;
        gap: var(--ohm-space-small);
        align-items: center;
        margin-block: var(--ohm-space-small);
    }

    .password-records {
        list-style: none;
        margin: 0;
        padding: 0;
    }

    .password-settings .settings-row {
        gap: var(--ohm-space-small);
    }
</style>
