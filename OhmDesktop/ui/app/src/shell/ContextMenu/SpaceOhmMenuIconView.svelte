<script lang="ts">
    import type { SpaceOhmMenuIcon } from "@ohm/contracts";

    import { SpaceIdentityIcon } from "../../spaces/SpaceIdentity";

    /** A Space's row in a menu, under its ohm, as the Mac's BrowserSpaceIdentityLabel. */
    let { icon }: { icon: SpaceOhmMenuIcon } = $props();
</script>

<SpaceIdentityIcon symbol={icon.symbol} branding={icon.branding} paint={icon.paint} size={16} />
