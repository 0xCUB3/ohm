<script lang="ts">
    import type { SpaceBranding, SpacePaint } from "@ohm/contracts";

    import SymbolIcon from "../../SymbolIcon.svelte";
    import FillDefinition from "../FillDefinition.svelte";
    import { OhmDrawing } from "./OhmDrawing";
    import type { PathShape } from "./UnitPathCommand";

    /**
     * BrowserSpaceOhmIcon: plate, field, band, edge, trim and charge, composed
     * from paths and colored from the ohm's own tinctures or the Space's, as
     * the core draws them (`paint`), which also names the figure it bears.
     */
    let { branding, paint, size }: { branding: SpaceBranding; paint: SpacePaint; size: number } = $props();

    const id = $props.id();
    const drawing = $derived(new OhmDrawing(branding, paint, size, id));
</script>

<svg
    class="space-ohm"
    width={size}
    height={size}
    viewBox={`0 0 ${size} ${size}`}
    style:filter={drawing.depth}
    style:overflow="visible"
    aria-hidden="true"
>
    {#snippet shape(path: PathShape)}
        <path
            d={path.d}
            fill={path.fill}
            stroke={path.stroke}
            stroke-width={path.strokeWidth}
            stroke-linecap={path.strokeLinecap}
            stroke-linejoin={path.strokeLinejoin}
            stroke-miterlimit={path.strokeMiterlimit?.toString()}
        />
    {/snippet}
    {#if drawing.definitions.length > 0}
        <defs>
            {#each drawing.definitions as definition (definition.id)}
                <FillDefinition {definition} />
            {/each}
        </defs>
    {/if}
    {#if drawing.hasPlate}
        {@const plate = drawing.plate}
        <defs>
            <clipPath id={drawing.clip}><path d={drawing.plateD} /></clipPath>
        </defs>
        <g clip-path={`url(#${drawing.clip})`}>
            <rect x={plate.x} y={plate.y} width={plate.width} height={plate.height} fill={drawing.layers.backplate} />
            <path d={drawing.division} fill={drawing.layers.secondary} />
            {#if drawing.finish}
                {@const finish = drawing.finish}
                <defs>
                    <linearGradient
                        id={finish.id}
                        gradientUnits="userSpaceOnUse"
                        x1={finish.start.x}
                        y1={finish.start.y}
                        x2={finish.end.x}
                        y2={finish.end.y}
                    >
                        {#each finish.stops as stop (stop.offset)}
                            <stop offset={stop.offset} stop-color={stop.color} stop-opacity={stop.opacity} />
                        {/each}
                    </linearGradient>
                </defs>
                <rect x={plate.x} y={plate.y} width={plate.width} height={plate.height} fill={`url(#${finish.id})`} />
            {/if}
            {#if drawing.ordinary}
                {@render shape(drawing.ordinary)}
            {/if}
            {#if drawing.showsEdge}
                <path
                    d={drawing.plateD}
                    fill="none"
                    stroke={drawing.layers.edge}
                    stroke-linejoin="round"
                    stroke-width={drawing.edgeStrokeWidth}
                />
            {/if}
        </g>
        {#if drawing.showsOutline}
            <path
                d={drawing.plateD}
                fill="none"
                stroke={drawing.layers.edge}
                stroke-width={drawing.outlineStrokeWidth}
            />
        {/if}
    {/if}
    {#each drawing.trim.paths as path, index (index)}
        {@render shape(path)}
    {/each}
    {#each drawing.trim.laurel as branch, index (index)}
        <g fill={branch.fill}>
            {@render shape(branch.stem)}
            {#each branch.leaves as leaf, leafIndex (leafIndex)}
                <ellipse cx={leaf.cx} cy={leaf.cy} rx={leaf.rx} ry={leaf.ry} transform={leaf.transform} />
            {/each}
        </g>
    {/each}
    {#each drawing.trim.beads as ring, index (index)}
        <g fill={ring.fill}>
            {#each ring.beads as bead, beadIndex (beadIndex)}
                <circle cx={bead.cx} cy={bead.cy} r={bead.r} />
            {/each}
        </g>
    {/each}
    <!-- A raised figure casts the kit's paper shadow on its flat field, as BrowserSpaceOhmFigureDepth: 1.6 down, blurred 2.2, on the 64 grid. -->
    <g style:filter={drawing.figureDepth}>
        {#each drawing.figures.drawings as figure, index (index)}
            <g>
                <defs>
                    <mask
                        id={figure.mask}
                        maskUnits="userSpaceOnUse"
                        x={figure.x}
                        y={figure.y}
                        width={figure.side}
                        height={figure.side}
                    >
                        <image
                            href={figure.url}
                            x={figure.x}
                            y={figure.y}
                            width={figure.side}
                            height={figure.side}
                            preserveAspectRatio="xMidYMid meet"
                        />
                    </mask>
                </defs>
                <rect
                    x={figure.x}
                    y={figure.y}
                    width={figure.side}
                    height={figure.side}
                    fill={figure.tint}
                    mask={`url(#${figure.mask})`}
                />
            </g>
        {/each}
        {#each drawing.figures.symbols as figure, index (index)}
            <svg
                x={figure.x}
                y={figure.y}
                width={figure.size}
                height={figure.size}
                overflow="visible"
                style:color={figure.tint}
            >
                <SymbolIcon name={figure.name} size={figure.size} strokeWidth={figure.stroke} />
            </svg>
        {/each}
        {#each drawing.figures.texts as figure, index (index)}
            <text
                x={figure.x}
                y={figure.y}
                text-anchor="middle"
                dominant-baseline="central"
                font-size={figure.fontSize}
                font-weight={figure.fontWeight}
                fill={figure.fill}
                font-family={figure.fontFamily}
            >
                {figure.text}
            </text>
        {/each}
    </g>
</svg>
