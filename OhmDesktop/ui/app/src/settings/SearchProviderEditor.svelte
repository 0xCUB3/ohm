<script lang="ts">
    import { PromptLabel, SettingsLabel } from "@ohm/contracts";

    import { ProviderIcon } from "../palette/CommandPalette";
    import { Button } from "./controls";
    import type { SearchProviderDraft } from "./SearchProviderDraft.svelte";
    import type { SearchProviderList } from "./SearchProviderList.svelte";

    /**
     * The sheet that edits one search provider, as the Mac's BrowserSearchProviderEditor: a built-in's
     * shortcuts alone; or the kind, name, shortcuts, search and suggestion addresses and color of one the
     * person adds or added, with how the device would show it and, once added, the way to remove it.
     */
    let { providers, draft }: { providers: SearchProviderList; draft: SearchProviderDraft } = $props();
</script>

<dialog
    class="sheet settings-provider-editor"
    aria-label={draft.title}
    onclose={() => providers.dismiss()}
    oncancel={(event) => draft.cancel(event)}
    {@attach providers.present()}
>
    <div class="sheet-body" inert={draft.isSaving}>
        <h2 class="sheet-title">{draft.title}</h2>
        {#if draft.builtIn}
            <label class="settings-provider-field">
                <span>{SettingsLabel.shortcuts.text}</span>
                <span class="settings-text-field">
                    <input
                        data-testid="search-provider-shortcuts"
                        placeholder={draft.builtInShortcuts}
                        bind:value={draft.shortcuts}
                    />
                </span>
            </label>
            <div class="settings-provider-actions">
                <Button disabled={draft.usesBuiltInShortcuts} onClick={() => draft.useBuiltInShortcuts()}>
                    {SettingsLabel.useBuiltInShortcuts.text}
                </Button>
            </div>
            <p class="sheet-message">{draft.errorMessage ?? SettingsLabel.separateShortcutsWithCommas.text}</p>
        {:else}
            <label class="settings-provider-field">
                <span>{SettingsLabel.providerKind.text}</span>
                <span class="settings-select">
                    <select
                        data-testid="search-provider-kind"
                        value={draft.kind.name}
                        onchange={(event) => providers.chooseKind(draft, event.currentTarget.value)}
                    >
                        {#each providers.kindChoices as kind (kind.name)}
                            <option value={kind.name}>{kind.itemTitle}</option>
                        {/each}
                    </select>
                </span>
            </label>
            <label class="settings-provider-field">
                <span>{SettingsLabel.providerName.text}</span>
                <span class="settings-text-field">
                    <!-- svelte-ignore a11y_autofocus -->
                    <input
                        data-testid="search-provider-name"
                        autofocus={draft.isNew}
                        bind:value={draft.name}
                        oninput={() => draft.edited()}
                    />
                </span>
            </label>
            <label class="settings-provider-field">
                <span>{SettingsLabel.shortcuts.text}</span>
                <span class="settings-text-field">
                    <input
                        data-testid="search-provider-shortcuts"
                        placeholder="docs, d"
                        bind:value={draft.shortcuts}
                        oninput={() => draft.edited()}
                    />
                </span>
            </label>
            <label class="settings-provider-field">
                <span>{SettingsLabel.searchUrl.text}</span>
                <span class="settings-text-field">
                    <input
                        data-testid="search-provider-url"
                        type="url"
                        placeholder="https://example.com/search?q=%s"
                        bind:value={draft.template}
                        oninput={() => draft.edited()}
                    />
                </span>
            </label>
            <label class="settings-provider-field">
                <span>{SettingsLabel.suggestionsUrl.text}</span>
                <span class="settings-text-field">
                    <input
                        data-testid="search-provider-suggestions"
                        type="url"
                        placeholder={SettingsLabel.optional.text}
                        bind:value={draft.suggestions}
                        oninput={() => draft.edited()}
                    />
                </span>
            </label>
            <label class="settings-provider-field">
                <span>{SettingsLabel.providerColor.text}</span>
                <input
                    data-testid="search-provider-color"
                    type="color"
                    value={draft.colorHex}
                    oninput={(event) => draft.pickColor(event.currentTarget.value)}
                />
            </label>
            <p class="sheet-message">{draft.errorMessage ?? providers.placeholderHint}</p>
            {#if draft.preview}
                <span class="settings-provider-preview" aria-hidden="true">
                    <ProviderIcon provider={draft.preview} />
                    <span>{draft.preview.shortcuts[0] ?? draft.preview.title}</span>
                </span>
            {/if}
            {#if !draft.isNew}
                <div class="settings-provider-actions">
                    <Button destructive onClick={() => providers.removeEditing()}>
                        {SettingsLabel.removeProvider.text}
                    </Button>
                </div>
            {/if}
        {/if}
    </div>
    <div class="sheet-actions">
        <Button classes="sheet-button" disabled={draft.isSaving} onClick={() => providers.dismiss()}>
            {PromptLabel.cancel.text}
        </Button>
        <Button classes="sheet-button primary" disabled={draft.isSaving} onClick={() => void providers.save()}>
            {SettingsLabel.save.text}
        </Button>
    </div>
</dialog>

<style>
    .settings-provider-editor {
        --prompt-surface: var(--settings-card);
        --prompt-ink: var(--settings-ink);
        --prompt-ink-secondary: var(--settings-secondary);
        --alert-ink: var(--settings-ink);
        --alert-button: var(--settings-hairline);
        width: min(440px, 90vw);
        border: 0;
        padding: 0;
        background: var(--prompt-surface);
        color: var(--prompt-ink);
        -webkit-app-region: initial;
    }

    .settings-provider-editor::backdrop {
        background: rgb(0 0 0 / 0.55);
    }

    .settings-provider-editor .sheet-message {
        color: var(--prompt-ink-secondary);
    }

    .settings-provider-field {
        display: grid;
        grid-template-columns: 9em 1fr;
        align-items: center;
        gap: 8px;
        text-align: start;
    }

    .settings-provider-actions {
        display: flex;
        gap: 8px;
    }

    .settings-provider-preview {
        display: inline-flex;
        align-items: center;
        gap: 6px;
        justify-self: start;
    }
</style>
