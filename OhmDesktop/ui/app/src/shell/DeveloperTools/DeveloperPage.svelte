<script lang="ts">
    import { type Snippet, untrack } from "svelte";

    import type { CommandContext } from "@ohm/contracts";

    import type { Session } from "../../Session";
    import type { CoreMenuPresenter } from "../ContextMenu/CoreMenuPresenter";
    import type { PageFailureSubject } from "../PageFailure/PageFailureSubject";
    import PageFailureView from "../PageFailure/PageFailureView.svelte";
    import { DeveloperInspector } from "./DeveloperInspector.svelte";
    import { DeveloperPageModel } from "./DeveloperPageModel.svelte";
    import DeveloperToolbar from "./DeveloperToolbar.svelte";
    import RegionCaptureOverlay from "./RegionCaptureOverlay.svelte";

    let {
        session,
        pageId,
        active,
        showsFailure = false,
        failure = null,
        commands,
        menus,
        surface,
    }: {
        session: Session;
        pageId: string;
        active: boolean;
        showsFailure?: boolean;
        failure?: PageFailureSubject | null;
        commands: { forPage(pageId: string): CommandContext };
        menus: CoreMenuPresenter;
        surface: Snippet<[boolean]>;
    } = $props();

    const model = untrack(
        () =>
            new DeveloperPageModel(
                session,
                pageId,
                {
                    get active() {
                        return active;
                    },
                    get showsFailure() {
                        return showsFailure || failure !== null;
                    },
                },
                commands,
                menus,
            ),
    );
</script>

<div class="developer-page">
    {#if model.visible}
        <DeveloperToolbar {model} />
    {/if}
    <div class="developer-available" bind:clientWidth={model.availableWidth} bind:clientHeight={model.availableHeight}>
        <div class="developer-surface" style={model.surfaceStyle}>
            {#if model.inspector.contentId}
                <embed
                    class="developer-inspector"
                    type="application/x-chromium-surface-embed"
                    data-content-id={model.inspector.contentId}
                    data-fixed-viewport={model.viewport ? "" : undefined}
                    aria-label={DeveloperInspector.label}
                    tabindex="0"
                />
            {/if}
            <div class="developer-inspected-page" style={model.inspector.pageStyle}>
                {@render surface(!!model.viewport)}
                {#if failure}
                    <PageFailureView subject={failure} passive={false} bind:element={model.failureElement} />
                {/if}
                {#if model.commandSelection}
                    <RegionCaptureOverlay page={model} />
                {/if}
            </div>
        </div>
    </div>
</div>

<style>
    .developer-page {
        position: absolute;
        inset: 0;
        display: flex;
        flex-direction: column;
        -webkit-app-region: initial;
    }

    .developer-available {
        position: relative;
        flex: 1;
        min-height: 0;
        overflow: hidden;
    }

    .developer-inspector,
    .developer-inspected-page,
    .developer-surface {
        position: absolute;
        inset: 0;
        overflow: hidden;
    }

    .developer-inspector {
        width: 100%;
        height: 100%;
        border: 0;
    }
</style>
