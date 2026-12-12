<script lang="ts">
    import type { MenuIcon } from "@ohm/contracts";

    import { MenuIconViews } from "./MenuIconViews";

    /** What a menu row shows before its title, drawn by the component its kind of icon takes. */
    let { icon }: { icon: MenuIcon } = $props();

    const view = $derived(MenuIconViews.shared.of(icon));
</script>

<span class="context-menu-icon" aria-hidden="true">
    <view.component {...view.props} />
</span>
