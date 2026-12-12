<script lang="ts">
    import { untrack } from "svelte";

    import { type TabIconInput, TabIconPresentation } from "../../TabIconPresentation.svelte";
    import TabStatusBadge from "../TabStatus/TabStatusBadge.svelte";
    import { TabStatusPresentation } from "../TabStatus/TabStatusPresentation.svelte";
    import TabStatusSurfaces from "../TabStatus/TabStatusSurfaces.svelte";
    import TabIconFace from "./TabIconFace.svelte";

    /**
     * A pinned tile's icon and the ring the tile wears while its window shows
     * it, in the page's distinctive theme color or its icon's own color as the
     * core answers it, matching the Mac's `PinnedTabInteractionSurface`, over
     * the fill in that color the person chooses for pins at rest. While its
     * page plays sound, its badge hangs off the tile's corner, or stands in
     * the icon's place, and bars show the sound.
     */
    let props: TabIconInput = $props();
    const icon = new TabIconPresentation(untrack(() => props));
    const status = new TabStatusPresentation({
        get session() {
            return props.session;
        },
        get pageId() {
            return props.pageId;
        },
    });
    const session = $derived(props.session);
    const tab = $derived(props.tab);
    const ring = $derived(
        session.appearance.current.tabs.usesWebsitePinColor
            ? (session.faviconColors.ringFor(tab.id, icon.current, tab.iconAccent) ?? "var(--chrome-accent)")
            : "var(--chrome-accent)",
    );
</script>

<span class="pin-fill" style:--pin-accent={ring} aria-hidden="true"></span>
<span class="pin-ring" style:--pin-accent={ring} aria-hidden="true"></span>
<TabStatusSurfaces {status} prominent />
<TabIconFace
    icon={icon.current}
    symbol={tab.symbol}
    guide={icon.isGuide}
    size={19 * session.appearance.current.tabContentScale}
    hidden={status.replacesIcon}
/>
<TabStatusBadge {status} onTile />
