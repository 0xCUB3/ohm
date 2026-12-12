<script lang="ts">
    import { DesignLayout } from "@ohm/contracts";

    let {
        value,
        size,
        lineWidth = DesignLayout.pinnedAccentBorderWidth.points,
    }: {
        value: number | null;
        size: number;
        lineWidth?: number;
    } = $props();

    const radius = $derived((size - lineWidth) / 2);
    const shown = $derived(value === null ? 0.25 : Math.min(Math.max(value, 0.03), 1));
</script>

<svg
    class="progress-ring"
    width={size}
    height={size}
    viewBox="0 0 {size} {size}"
    stroke-width={lineWidth}
    aria-hidden="true"
>
    <circle cx={size / 2} cy={size / 2} r={radius} class="progress-ring-track" />
    <g class:progress-ring-spinning={value === null}>
        <circle
            cx={size / 2}
            cy={size / 2}
            r={radius}
            pathLength={1}
            class="progress-ring-value"
            stroke-dasharray="{shown} 1"
            transform="rotate(-90 {size / 2} {size / 2})"
        />
    </g>
</svg>
