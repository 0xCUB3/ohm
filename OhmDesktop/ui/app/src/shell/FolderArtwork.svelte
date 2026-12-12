<script lang="ts">
    import type { BrandColor, SpaceTextTone } from "@ohm/contracts";

    import SymbolIcon from "../SymbolIcon.svelte";
    import { FolderArtworkModel } from "./FolderArtworkModel.svelte";

    /**
     * The Mac's BrowserFolderFaces: a folder drawn as two flat faces in its own
     * colour, the back a shade darker with its tab, the front lit a little and
     * wearing the folder's emoji or symbol; opening the folder swings the faces
     * apart about their foot, as a folder opens. Its glyph reads in `tone`,
     * the core's tone over the folder's color (`FolderState.inkTone`). A
     * folder with an icon of its own also has that icon alone beside the
     * faces, which the window shows instead where the person chooses Icon
     * Only Folders, as the Mac's BrowserFolderArtworkContent draws it.
     */
    let {
        symbol,
        color,
        tone,
        expanded,
    }: { symbol: string; color: BrandColor; tone: SpaceTextTone; expanded: boolean } = $props();

    const model = new FolderArtworkModel({
        get symbol() {
            return symbol;
        },
        get color() {
            return color;
        },
        get tone() {
            return tone;
        },
        get expanded() {
            return expanded;
        },
    });
</script>

<span
    class={["folder-artwork", model.glyph && "has-glyph"]}
    style:width="{FolderArtworkModel.width}px"
    style:height="{FolderArtworkModel.height}px"
    aria-hidden="true"
>
    <svg
        class="folder-face"
        width={FolderArtworkModel.width}
        height={FolderArtworkModel.height}
        viewBox={FolderArtworkModel.backViewBox}
        {@attach (face: SVGSVGElement) => model.attach(face, false)}
        style:transform-origin="0 100%"
    >
        <path d={FolderArtworkModel.backPath} fill={model.fill} />
        <path d={FolderArtworkModel.backPath} fill="black" fill-opacity={0.22} />
    </svg>
    <span
        class="folder-face front"
        style:height="{FolderArtworkModel.frontHeight}px"
        {@attach (face) => model.attach(face, true)}
        style:transform-origin="0 100%"
        style:color={model.ink}
    >
        <svg
            width={FolderArtworkModel.width}
            height={FolderArtworkModel.frontHeight}
            viewBox={FolderArtworkModel.frontViewBox}
        >
            <rect
                x={FolderArtworkModel.inset}
                y={FolderArtworkModel.inset}
                width={FolderArtworkModel.frontInnerWidth}
                height={FolderArtworkModel.frontInnerHeight}
                rx={FolderArtworkModel.frontRadius}
                fill={model.fill}
            />
            <rect
                x={FolderArtworkModel.inset}
                y={FolderArtworkModel.inset}
                width={FolderArtworkModel.frontInnerWidth}
                height={FolderArtworkModel.frontInnerHeight}
                rx={FolderArtworkModel.frontRadius}
                fill="white"
                fill-opacity={0.12}
            />
        </svg>
        {#if model.glyph}
            <span class="folder-glyph" style:font-size="{FolderArtworkModel.frontHeight * 0.5}px">
                {#if model.emoji}
                    {model.emoji}
                {:else}
                    <SymbolIcon
                        name={model.glyph}
                        size={Math.round(FolderArtworkModel.frontHeight * 0.55)}
                        strokeWidth={2.5}
                    />
                {/if}
            </span>
        {/if}
    </span>
</span>
{#if model.glyph}
    <span class="folder-plain-glyph" aria-hidden="true">
        {#if model.emoji}
            {model.emoji}
        {:else}
            <SymbolIcon name={model.glyph} size={15} />
        {/if}
    </span>
{/if}
