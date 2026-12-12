<script lang="ts">
    import type { SettingsRow } from "@ohm/contracts";

    import type { LinkRoutes } from "./LinkRoutes";
    import LinkRoutingSection from "./LinkRoutingSection.svelte";

    /** Links' routes, which the core leaves to the platform (`SettingsSurface.linkRoutes`), inside the Routing group. */
    let { routes }: { row: SettingsRow; routes: LinkRoutes } = $props();
</script>

<LinkRoutingSection {routes} />
