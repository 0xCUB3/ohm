<script lang="ts">
    import { untrack } from "svelte";

    import type { PageState, SpaceState, TabState } from "@ohm/contracts";

    import type { Browsing } from "../../core/Browsing";
    import type { Session } from "../../Session";
    import type { CoreMenuPresenter } from "../ContextMenu/CoreMenuPresenter";
    import { SiteControlPanel } from "../SiteControl";
    import AddressField from "./AddressField.svelte";
    import { PageAddressModel } from "./PageAddressModel.svelte";

    let {
        session,
        menus,
        space,
        page,
        tab,
        focused = true,
        activate,
    }: {
        session: Session;
        /** The window's menus, which Site Controls' open on. */
        menus: CoreMenuPresenter;
        browsing: Browsing;
        space: SpaceState;
        page: PageState | null;
        tab: TabState | undefined;
        focused?: boolean;
        activate?: () => void;
    } = $props();

    const model = new PageAddressModel(
        untrack(() => session),
        {
            get space() {
                return space;
            },
            get page() {
                return page;
            },
            get tab() {
                return tab;
            },
            get focused() {
                return focused;
            },
            get activate() {
                return activate;
            },
        },
    );
</script>

<AddressField
    space={space.id}
    activate={() => model.activateAddress()}
    displayAddress={model.displayAddress}
    route={model.displayRoute}
    oneLine={model.inlinesRoute}
    address={model.address}
    site={model.addressSite}
    reader={model.reader}
    savePassword={model.savePassword?.label ?? null}
    reofferPassword={() => model.reofferPassword()}
    copyUrl={model.offersCopyUrl ? () => void model.copyUrl().catch(() => undefined) : undefined}
    secure={model.secure}
    resident={!!page}
    loading={model.loading}
    progress={model.progress}
    accent="var(--chrome-accent)"
/>
{#if model.showsSiteControlPanel && model.siteControlPage}
    <SiteControlPanel
        {session}
        {menus}
        {space}
        {tab}
        popover={model.popover}
        page={model.siteControlPage}
        reader={model.reader}
        notice={model.popupNotice}
    />
{/if}
