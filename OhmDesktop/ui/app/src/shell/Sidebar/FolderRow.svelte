<script lang="ts">
    import type { FolderState } from "@ohm/contracts";
    import { glyphs } from "@ohm/design";

    import SymbolIcon from "../../SymbolIcon.svelte";
    import FolderArtwork from "../FolderArtwork.svelte";
    import { PreviewState } from "../PreviewState.svelte";
    import { FolderRowModel } from "./FolderRowModel";
    import RenameField from "./RenameField.svelte";
    import type { SidebarElements } from "./SidebarElements";
    import { SidebarItem } from "./SidebarItem";
    import { SidebarRowMotion } from "./SidebarRowMotion.svelte";

    /**
     * A folder or group header: a click opens or closes it, as the Mac's does. A
     * folder shows its artwork and a group only its name, small, semibold and
     * secondary, as a caption over its tabs (the Mac's BrowserGroupHeaderTitle).
     * Each shows at its end how many tabs it holds, and its title in its color,
     * where the person chooses that for its kind (`SidebarTreatments`).
     * While the folder holds tabs to close, hovering its header shows the
     * Mac's close-all button at its end.
     */
    let {
        folder,
        branch,
        expanded,
        elements,
        tabCount,
        hasTabsToClose,
        depth,
        renaming,
        marked,
        held,
        lifted,
        insertsBefore,
        aimedInto,
        onPress,
        onToggle,
        onCloseTabs,
        onOpenActions,
        onContextMenu,
        onRenamed,
    }: {
        folder: FolderState;
        branch: string | undefined;
        expanded: boolean;
        elements: SidebarElements;
        tabCount: number;
        /** Whether the folder holds loaded tabs to unload (saved) or tabs to archive (current). */
        hasTabsToClose: boolean;
        depth: number;
        renaming: boolean;
        /** Whether the row draws itself selected for tab actions, and whether the selection holds it. */
        marked: boolean;
        held: boolean;
        /** Whether a lift carries this folder now. */
        lifted: boolean;
        /** Whether a lift would land just above this row. */
        insertsBefore: boolean;
        /** Whether a lift aims to drop inside this collapsed folder. */
        aimedInto: boolean;
        onPress: (event: PointerEvent & { currentTarget: HTMLElement }) => void;
        onToggle: (event: MouseEvent | KeyboardEvent) => void;
        onCloseTabs: () => void;
        onOpenActions: (anchor: HTMLElement) => void;
        onContextMenu: (event: MouseEvent) => void;
        onRenamed: (title: string | null) => void;
    } = $props();

    const model = new FolderRowModel({
        get folder() {
            return folder;
        },
        get renaming() {
            return renaming;
        },
        toggle(event) {
            onToggle(event);
        },
        closeTabs() {
            onCloseTabs();
        },
        openActions(anchor) {
            onOpenActions(anchor);
        },
    });
</script>

<div
    role="treeitem"
    tabindex="-1"
    aria-label={folder.title}
    aria-expanded={expanded}
    aria-owns={branch}
    class={`sidebar-row folder-row${folder.isGroup ? " group-row" : ""}${hasTabsToClose ? " has-close-all" : ""}${marked ? " unit-selected" : ""}${lifted ? " lifted" : ""}${insertsBefore ? " drop-before" : ""}${aimedInto ? " drop-into" : ""}`}
    style={SidebarRowMotion.placement(depth, false)}
    style:--folder-tint={model.tint}
    data-row={folder.id}
    data-before-folder={folder.id}
    data-folder={folder.id}
    data-collapsed={String(!expanded)}
    data-location={folder.location.name}
    {@attach elements.mount(SidebarItem.folder(folder.id))}
    aria-selected={held}
    {...renaming ? {} : PreviewState.shared.rowEvents(folder.id, "folder")}
    onpointerdown={onPress}
    onclick={renaming ? undefined : onToggle}
    onkeydown={(event) => model.keyDown(event)}
    oncontextmenu={onContextMenu}
>
    {#if !folder.isGroup}
        <FolderArtwork
            symbol={folder.displaySymbol}
            color={folder.displayColor}
            tone={folder.inkTone}
            expanded={!!expanded}
        />
    {/if}
    {#if renaming}
        <RenameField initial={folder.title} placeholder={model.renamePlaceholder} onDone={onRenamed} />
    {:else}
        <span class="row-title">{folder.title}</span>
    {/if}
    {#if !renaming}
        <span class="folder-count">{tabCount}</span>
    {/if}
    {#if hasTabsToClose && !renaming}
        <button
            type="button"
            class="row-close folder-close-all"
            data-roving-action
            aria-label={model.closeName}
            title={model.closing.tooltip}
            onpointerdown={(event) => model.stopRowGesture(event)}
            onclick={(event) => model.closeClicked(event)}
        >
            <SymbolIcon name={model.closing.symbol} role={glyphs.rowClose} />
        </button>
    {/if}
    {#if !renaming}
        <button
            type="button"
            class="row-close folder-actions"
            data-roving-action
            aria-haspopup="menu"
            aria-label={model.actionsLabel}
            title={model.actionsLabel}
            onpointerdown={(event) => model.stopRowGesture(event)}
            onclick={(event) => model.openActions(event)}
        >
            <SymbolIcon name="ellipsis" role={glyphs.rowClose} />
        </button>
    {/if}
</div>
