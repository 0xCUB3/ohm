<script lang="ts">
    import { untrack } from "svelte";

    import { Presence } from "../../animation/Presence";
    import type { Session } from "../../Session";
    import { DefaultMotion } from "../DefaultMotion";
    import { ExtensionReviewModel } from "./ExtensionReviewModel.svelte";
    import InstallReview from "./InstallReview.svelte";

    /**
     * The window's extension install review, over the window, as Windows has
     * always shown the Mac's BrowserChromeWebStoreInstallView: the review the
     * core lists first for the window, on a backdrop that fades in and out.
     */
    let { session }: { session: Session } = $props();

    const model = new ExtensionReviewModel(untrack(() => session));
</script>

<div class="window-dialog-layer">
    {#each model.review ? [model.review] : [] as review (review.key)}
        <div
            class="sheet-backdrop"
            in:Presence.transition|global={{ pose: { opacity: 0 }, timing: DefaultMotion.fadeTiming }}
            out:Presence.transition={{ pose: { opacity: 0 }, timing: DefaultMotion.fadeTiming }}
        >
            <InstallReview {model} {review} />
        </div>
    {/each}
</div>
