<script lang="ts">
    import { untrack } from "svelte";

    import type { SettingsRow, SpaceState } from "@ohm/contracts";

    import type { Session } from "../Session";
    import { EngineFeatureFlagsModel } from "./EngineFeatureFlagsModel.svelte";

    /** The engine's embedded feature flags surface (`SettingsSurface.engineFeatureFlags`), as BrowserChromiumFeatureFlagSettingsPane. */
    let { session, spaceOf }: { row: SettingsRow; session: Session; spaceOf: () => SpaceState } = $props();

    const flags = new EngineFeatureFlagsModel(
        untrack(() => session),
        untrack(() => spaceOf),
    );
</script>

{#if flags.contentId}
    <embed
        class="settings-engine-page"
        type="application/x-chromium-surface-embed"
        data-content-id={flags.contentId}
        title={flags.embedTitle}
    />
{:else}
    <p class="settings-secondary-text">{flags.unavailableText}</p>
{/if}
