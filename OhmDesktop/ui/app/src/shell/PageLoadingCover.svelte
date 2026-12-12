<script lang="ts">
    import { untrack } from "svelte";

    import type { Session } from "../Session";
    import { PageLoadingCoverModel } from "./PageLoadingCoverModel.svelte";

    let { session, pageId, hidden = false }: { session: Session; pageId: string | null; hidden?: boolean } = $props();
    const model = new PageLoadingCoverModel(
        untrack(() => session),
        {
            get pageId() {
                return pageId;
            },
            get hidden() {
                return hidden;
            },
        },
    );
</script>

<div
    bind:this={model.element}
    class="page-loading-cover"
    class:dissolving={model.dissolving}
    hidden={!model.visible}
    style:--page-loading-space={model.accent}
    style:--page-loading-dark={model.darkPeak}
    style:--page-loading-light={model.lightPeak}
    style:--page-loading-light-tint={model.lightTint}
>
    {#if model.showsShimmer}
        <div class="shimmer" aria-hidden="true" style:animation-duration={model.shimmerDuration}></div>
    {/if}
    {#if model.showsCue}
        <div
            class="progress"
            aria-hidden="true"
            style:height={model.progressHeight}
            style:transform="scaleX({model.progress})"
            style:transition={model.progressTransition}
        ></div>
    {/if}
    {#if model.visible && !model.dissolving}
        <span class="loading-label" role="status">{model.label}</span>
    {/if}
</div>

<style>
    .page-loading-cover {
        --page-loading-accent: var(
            --page-loading-space,
            light-dark(rgb(var(--ohm-accent-light)), rgb(var(--ohm-accent-dark)))
        );
        --page-loading-peak: light-dark(
            color-mix(
                in srgb,
                color-mix(in srgb, var(--page-loading-accent) var(--page-loading-light-tint), var(--ohm-paper))
                    var(--page-loading-light),
                var(--ohm-canvas)
            ),
            color-mix(in srgb, var(--page-loading-accent) var(--page-loading-dark), var(--ohm-canvas))
        );
        position: absolute;
        inset: 0;
        background: var(--ohm-canvas);
        overflow: hidden;
        pointer-events: none;
    }

    .shimmer {
        position: absolute;
        inset: 0 auto 0 0;
        width: 200%;
        background: linear-gradient(
            to right in srgb,
            var(--ohm-canvas) 0%,
            color-mix(in srgb, var(--page-loading-peak) 10%, var(--ohm-canvas)) 12%,
            color-mix(in srgb, var(--page-loading-peak) 50%, var(--ohm-canvas)) 28%,
            color-mix(in srgb, var(--page-loading-peak) 88%, var(--ohm-canvas)) 41%,
            var(--page-loading-peak) 50%,
            color-mix(in srgb, var(--page-loading-peak) 88%, var(--ohm-canvas)) 59%,
            color-mix(in srgb, var(--page-loading-peak) 50%, var(--ohm-canvas)) 72%,
            color-mix(in srgb, var(--page-loading-peak) 10%, var(--ohm-canvas)) 88%,
            var(--ohm-canvas) 100%
        );
        animation: page-shimmer ease-in-out forwards;
    }

    .dissolving .shimmer {
        animation-play-state: paused;
    }

    .progress {
        position: absolute;
        inset: 0 0 auto;
        background: var(--page-loading-accent);
        transform-origin: left;
    }

    .loading-label {
        position: absolute;
        clip-path: inset(50%);
        white-space: nowrap;
    }

    @keyframes page-shimmer {
        from {
            transform: translateX(-100%);
        }
        to {
            transform: translateX(50%);
        }
    }

    @media (forced-colors: active) {
        .progress {
            background: Highlight;
            forced-color-adjust: none;
        }
    }
</style>
