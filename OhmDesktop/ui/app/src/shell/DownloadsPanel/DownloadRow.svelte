<script lang="ts">
    import type { DownloadRowPresentation } from "@ohm/contracts";

    import SymbolIcon from "../../SymbolIcon.svelte";
    import type { DownloadRowMenus } from "./DownloadRowMenus";
    import { DownloadRowModel } from "./DownloadRowModel.svelte";
    import { DownloadRowWidth } from "./DownloadRowWidth.svelte";
    import ProgressRing from "./ProgressRing.svelte";

    /**
     * One download as the sidebar's Downloads list shows it, matching the Mac's
     * BrowserUtilityDownloadRow: renders the core's DownloadRowPresentation.
     */
    let { presentation, menus }: { presentation: DownloadRowPresentation; menus: DownloadRowMenus } = $props();

    const width = new DownloadRowWidth();
    const model = $derived(new DownloadRowModel(presentation, menus, width));
</script>

{#snippet rowButton(
    symbol: string,
    title: string,
    onClick: (event: MouseEvent & { currentTarget: HTMLButtonElement }) => void,
    destructive: boolean,
)}
    <button
        class={["chrome-button download-action", destructive && "destructive"]}
        aria-label={title}
        {title}
        onclick={onClick}
    >
        <SymbolIcon name={symbol} size={14} />
    </button>
{/snippet}

{#snippet downloadIcon()}
    {#if model.presentation.phaseSymbol}
        <span class="download-icon" style:color={model.phaseToneColor}>
            <SymbolIcon name={model.presentation.phaseSymbol} size={18} />
        </span>
    {/if}
    {#if model.showsProgressRing}
        <span class="download-icon">
            <ProgressRing value={model.progress} size={26} />
            <SymbolIcon name={model.presentation.fileKind.symbol} size={11} class="download-ring-kind" />
        </span>
    {/if}
    {#if model.showsFileIcon}
        <span class="download-icon">
            <SymbolIcon name={model.presentation.fileKind.symbol} size={18} />
        </span>
    {/if}
{/snippet}

<!-- svelte-ignore a11y_no_static_element_interactions -->
<div
    class={["download-row", model.needsAttention && "attention"]}
    {@attach (element) => width.observe(element)}
    oncontextmenu={(event) => model.openContextMenu(event)}
>
    <button
        class="download-label"
        disabled={!model.canOpenPrimary}
        aria-label={model.presentation.accessibilityLabel}
        {...{ "aria-description": model.presentation.accessibilitySummary }}
        onclick={() => model.openPrimary()}
    >
        {@render downloadIcon()}
        <span class="download-text">
            <span class="download-name">{model.download.filename}</span>
            <span class={model.detailsClass}>
                <span class={model.primaryTextClass}>{model.presentation.primaryText}</span>
                {#if model.isInline}<span class="download-dot" aria-hidden="true">·</span>{/if}
                {#if model.presentation.secondaryText}
                    <span class={model.secondaryTextClass}>{model.presentation.secondaryText}</span>
                {/if}
            </span>
        </span>
    </button>
    {#if model.presentation.secondaryAction}
        {@render rowButton(
            model.presentation.secondaryAction.symbol,
            model.presentation.secondaryAction.title,
            () => model.runSecondaryAction(),
            model.presentation.secondaryAction.isDestructive,
        )}
    {/if}
    {#if model.presentation.directFinishedDestination}
        {@render rowButton(
            model.presentation.directFinishedDestination.symbol,
            model.presentation.directFinishedDestination.title,
            () => model.openDirectDestination(),
            false,
        )}
    {:else if model.showsFinishedMenuButton}
        {@render rowButton(
            model.presentation.primaryAction.symbol,
            model.presentation.primaryAction.title,
            (event) => model.openFinishedMenu(event),
            false,
        )}
    {/if}
    {#if model.showsPrimaryActionButton}
        {@render rowButton(
            model.presentation.primaryAction.symbol,
            model.presentation.primaryAction.title,
            () => model.runPrimaryAction(),
            model.presentation.primaryAction.isDestructive,
        )}
    {/if}
</div>
