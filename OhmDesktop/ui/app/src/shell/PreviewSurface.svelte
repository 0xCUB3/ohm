<script lang="ts">
    import { untrack } from "svelte";

    import { Presence } from "../animation/Presence";
    import { PreviewSurfaceModel, type PreviewSurfaceProps } from "./PreviewSurfaceModel.svelte";

    const props: PreviewSurfaceProps = $props();
    const model = new PreviewSurfaceModel(untrack(() => props));
</script>

<!-- svelte-ignore a11y_no_static_element_interactions -->
<div
    bind:this={model.element}
    bind:offsetHeight={model.height}
    class="tab-preview"
    style:--preview-width="{model.preferredWidth}px"
    style:left="{model.left}px"
    style:top="{model.top}px"
    style:transform-origin={model.origin}
    in:Presence.transition|global={model.entrance}
    out:Presence.transition|global={model.exit}
    onpointerenter={() => model.enter()}
    onpointerleave={() => model.leave()}
>
    {@render props.children()}
</div>
