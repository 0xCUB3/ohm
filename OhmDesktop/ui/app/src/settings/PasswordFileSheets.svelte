<script lang="ts">
    import type { PasswordFilesModel } from "./PasswordFilesModel.svelte";

    let { files }: { files: PasswordFilesModel } = $props();
</script>

{#if files.warning}
    <dialog
        class="sheet password-file-sheet"
        aria-labelledby="password-export-title"
        {@attach files.modal()}
        onclose={() => files.cancelExport()}
    >
        <div class="sheet-body">
            <h2 class="sheet-title" id="password-export-title">Export Passwords as Plaintext?</h2>
            <p class="sheet-message">
                The CSV file will contain readable usernames, passwords and notes from only the selected Space. Anyone
                with the file can read them. Ohm will authenticate you before opening the Save dialog.
            </p>
        </div>
        <div class="sheet-actions">
            <button type="button" class="sheet-button" onclick={() => files.cancelExport()}>Cancel</button>
            <button type="button" class="sheet-button primary" onclick={() => void files.export()}>Export…</button>
        </div>
    </dialog>
{/if}

{#if files.review}
    {@const review = files.review}
    <dialog
        class="sheet password-file-sheet"
        aria-labelledby="password-import-title"
        {@attach files.modal()}
        oncancel={(event) => files.cancelReview(event)}
    >
        <div class="sheet-body password-review-body">
            <h2 class="sheet-title" id="password-import-title">Review Password Import</h2>
            <div class="settings-row">
                <span>Destination</span>
                <strong>{review.preview.destination}</strong>
            </div>
            <p class="sheet-message">
                {review.preview.format} · {review.preview.accounts.length} accounts · {review.conflicts} conflicts
            </p>
            {#if review.preview.accounts.length}
                <h3>Accounts</h3>
                <p class="sheet-message">
                    Review every valid account. Choose which password to keep, or skip any account.
                </p>
                <label class="settings-search">
                    <input
                        bind:value={review.search}
                        aria-label="Search imported passwords"
                        placeholder="Search imported passwords"
                    />
                </label>
                {#if !review.accounts.length}
                    <p class="sheet-message">No matches</p>
                {/if}
                {#each review.accounts as account (account.candidates[0]?.row)}
                    <div class="settings-row password-review-account">
                        <span>
                            <strong>{account.website}</strong>
                            <span>{account.username}</span>
                            {#if account.repeatedRows}
                                <small>{account.repeatedRows} duplicate rows</small>
                            {/if}
                        </span>
                        <div class="password-review-controls">
                            <select
                                aria-label="Password to keep"
                                value={review.selection(account)}
                                disabled={files.busy}
                                onchange={(event) => review.select(account, event.currentTarget.value)}
                            >
                                {#if account.hasSavedPassword}
                                    <option value={review.keep}>Keep current password</option>
                                {/if}
                                {#each account.candidates as candidate (candidate.row)}
                                    <option value={candidate.row}>{candidate.choice}</option>
                                {/each}
                                <option value={review.skip}>Skip this account</option>
                            </select>
                            <button
                                type="button"
                                class="settings-button"
                                disabled={files.busy}
                                onclick={() => void files.compare(account)}
                            >
                                View Passwords
                            </button>
                        </div>
                    </div>
                {/each}
            {/if}
            {#if review.preview.warnings.length}
                <details>
                    <summary>Warnings ({review.preview.warnings.length})</summary>
                    <ul>
                        {#each review.preview.warnings as warning (warning.row)}
                            <li>Row {warning.row} · {warning.message}</li>
                        {/each}
                    </ul>
                </details>
            {/if}
            {#if review.preview.rejections.length}
                <details>
                    <summary>Rejected Rows ({review.preview.rejections.length})</summary>
                    <ul>
                        {#each review.preview.rejections as rejection (rejection.row)}
                            <li>Row {rejection.row} · {rejection.message}</li>
                        {/each}
                    </ul>
                </details>
            {/if}
        </div>
        <p class="sheet-message password-review-summary" aria-live="polite">
            {review.accepted} to import, {review.skipped} to keep or skip, {review.preview.warnings.length} warnings,
            {review.preview.rejections.length} rejected.
        </p>
        <div class="sheet-actions">
            <button type="button" class="sheet-button" disabled={files.busy} onclick={() => files.stop()}>
                Cancel
            </button>
            <button
                type="button"
                class="sheet-button primary"
                disabled={files.busy}
                onclick={() => void files.commit()}
            >
                {files.importing ? "Importing…" : "Import"}
            </button>
        </div>
    </dialog>
{/if}

<style>
    .password-file-sheet {
        --prompt-surface: var(--settings-card);
        --prompt-ink: var(--settings-ink);
        --prompt-ink-secondary: var(--settings-secondary);
        --alert-ink: var(--settings-ink);
        --alert-button: var(--settings-hairline);
        border: 0;
        padding: 0;
        background: var(--prompt-surface);
        color: var(--prompt-ink);
        -webkit-app-region: initial;
    }

    .password-review-body {
        max-height: 60vh;
        overflow: auto;
    }

    .password-review-account {
        gap: var(--ohm-space-small);
        margin-block: var(--ohm-space-small);
    }

    .password-review-account span span,
    .password-review-account small {
        display: block;
        overflow-wrap: anywhere;
    }

    .password-review-controls {
        display: grid;
        justify-items: end;
        gap: var(--ohm-space-small);
        max-width: 55%;
    }

    .password-review-controls select {
        max-width: 100%;
    }

    .password-review-summary {
        padding-inline: var(--ohm-space-medium);
    }

    .password-file-sheet .sheet-message {
        color: var(--prompt-ink-secondary);
    }
</style>
