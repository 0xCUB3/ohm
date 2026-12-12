<script lang="ts">
    import type { Snippet } from "svelte";

    import { motion as tokens } from "@ohm/design";

    import { Presence } from "../../animation/Presence";
    import { Timed } from "../../animation/Timed";

    /**
     * BrowserAddressSwap: a part of the address field that pops out as the field
     * shows another Space, shrinking to 0.8 as it fades, with the new Space's
     * popping in from 0.8 in its place once the old is nearly out; the field
     * itself stays put. A part that comes or goes on its own, as Site Controls
     * once a page is live, pops the same way: `shows` says whether it has
     * anything to show.
     */
    let { swap, shows, children }: { swap: string | null; shows: boolean; children?: Snippet<[string]> } = $props();

    // Under Reduce Motion the parts change at once.
    const instant = { duration: 0 } as const;
</script>

<!-- Keep the slot until its control fades so the address cannot take its click. -->
<span class="address-swap-slot">
    {#each shows ? [swap ?? "prompt"] : [] as key (key)}
        <span
            class="address-swap"
            in:Presence.transition={{
                pose: { scale: 0.8, opacity: 0 },
                timing: Timed.reducesMotion() ? instant : tokens.addressSwapIn,
            }}
            out:Presence.transition={{
                pose: { scale: 0.8, opacity: 0 },
                timing: Timed.reducesMotion() ? instant : tokens.addressSwapOut,
            }}
        >
            {@render children?.(key)}
        </span>
    {/each}
</span>
