<script lang="ts">
    import { untrack } from "svelte";

    import { SetupRoom, type SpaceBranding } from "@ohm/contracts";
    import { motion as tokens } from "@ohm/design";

    import { Presence } from "../../animation/Presence";
    import { CoreAnswer } from "../../core/CoreAnswer.svelte";
    import type { Session } from "../../Session";
    import { CssFillPaint } from "../../spaces/CssFillPaint";
    import TiledGrain from "./TiledGrain.svelte";

    /**
     * BrowserSetupPaperRoom: the room behind the preview, the shown Space's
     * Background softened toward parchment, or slate in the dark, toward its
     * angle, under a finer grain, as the core answers it (`SetupRoom`). It
     * follows the Space the preview shows, Ohm's own look before there is
     * one, each new look fading in over the last once the core has answered it.
     */
    let { session, look, reducesMotion }: { session: Session; look: SpaceBranding | null; reducesMotion: boolean } =
        $props();

    const question = $derived(SetupRoom({ look }));
    const room = new CoreAnswer(
        untrack(() => session),
        () => question,
    );
    const answer = $derived(room.current);
    const background = $derived(
        answer && new CssFillPaint(session.appearance.readsDark ? answer.overSlate : answer.overParchment).background,
    );
    // Each look takes a layer above the one it replaces, which stays until the new one has come in;
    // a look that comes back takes a new layer above too. The room shows no layer until the core has answered.
    let stacked = 0;
    const layers = $derived(background ? [{ background, layer: ++stacked }] : []);
    const transition = $derived(reducesMotion ? { duration: 0 } : tokens.onboardingBackdropChange);
</script>

<span class="setup-room" aria-hidden="true">
    {#each layers as shown (shown.layer)}
        <span
            class="setup-room-layer"
            style:background={shown.background}
            style:z-index={shown.layer}
            in:Presence.transition={{ pose: { opacity: 0 }, timing: transition }}
            out:Presence.transition={{ pose: { opacity: 1 }, timing: transition }}
        ></span>
    {/each}
    <TiledGrain density={1 / 60} opacity={0.45} />
</span>
