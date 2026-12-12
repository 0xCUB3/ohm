<script lang="ts">
    import type { Snippet } from "svelte";

    import {
        LockedSpaceMenu,
        PromptLabel,
        SettingsLabel,
        SpaceAccessLabel,
        type SpaceState,
        TextFormat,
    } from "@ohm/contracts";

    import { BrandColorStyle } from "../appearance/BrandColorStyle";
    import type { Session } from "../Session";
    import type { CoreMenuPresenter } from "../shell/ContextMenu/CoreMenuPresenter";
    import PageCard from "../shell/PageCard.svelte";
    import SymbolIcon from "../SymbolIcon.svelte";
    import { SpaceAccess } from "./SpaceAccess";
    import { SpaceIdentityIcon } from "./SpaceIdentity";

    /**
     * BrowserSpaceAccessView as the page area's overlay: a locked Space's card
     * holds its ohm with a lock, its name, "Space Locked", and Unlock, which
     * asks Windows Hello, with why the last try failed under it, and Switch
     * Space, the core's menu of the others (`LockedSpaceMenu`), while there is
     * another. None of the Space's pages show. `children` layer over the row,
     * as the window's notices do over its cards.
     */
    let {
        session,
        menus,
        space,
        spaces,
        passive,
        children,
    }: {
        session: Session;
        /** The window's menus, which Switch Space opens on. */
        menus: CoreMenuPresenter;
        space: SpaceState;
        spaces: readonly SpaceState[];
        passive: boolean;
        children?: Snippet;
    } = $props();

    const failure = $derived(SpaceAccess.shared.useAccessFailure(session, space.id));
    const authenticating = $derived(SpaceAccess.shared.useIsVerifying(session, space.id));
    const anyAuthenticating = $derived((session.coreVersion, SpaceAccess.shared.isAuthenticating(session.core)));
    const unlockLabel = $derived(
        authenticating
            ? SettingsLabel.authenticating.text
            : TextFormat.shared.format(SettingsLabel.unlockSpaceNamed.text, [space.settings.name]),
    );
    const others = $derived(spaces.filter((candidate) => candidate.id !== space.id));
</script>

{#snippet content()}
    <div
        class="space-access"
        data-testid="private-space-lock"
        style:--access-tint={BrandColorStyle.css(space.settings.paint.primary, 0.1)}
    >
        <div class="space-access-content">
            <span class="space-access-icon">
                <SpaceIdentityIcon
                    symbol={space.settings.symbol}
                    branding={space.settings.look}
                    paint={space.settings.paint}
                    size={64}
                />
                <span class="space-access-badge"><SymbolIcon name="lock.fill" size={16} /></span>
            </span>
            <div class="space-access-heading">
                <h1>{space.settings.name}</h1>
                <span class="space-access-status">
                    <SymbolIcon name="lock.fill" size={11} />{SpaceAccessLabel.locked.text}
                </span>
            </div>
            <p>{SpaceAccessLabel.unlockToViewTabs.text}</p>
            <button
                type="button"
                class="space-access-unlock"
                data-testid="unlock-private-space"
                disabled={passive || authenticating || anyAuthenticating}
                aria-label={unlockLabel}
                onclick={() => void SpaceAccess.shared.unlockSpace(session, space)}
            >
                {#if authenticating}
                    <span class="space-access-spinner" aria-hidden="true"></span>
                {:else}
                    <SymbolIcon name="lock.open.fill" size={13} />{SettingsLabel.unlockSpace.text}
                {/if}
            </button>
            {#if authenticating}
                <button
                    type="button"
                    class="space-access-switch"
                    data-testid="cancel-space-verification"
                    disabled={passive}
                    onclick={() => SpaceAccess.shared.cancelVerification(session)}
                >
                    {PromptLabel.cancel.text}
                </button>
            {/if}
            <!-- The message keeps its room, so a failure never moves the button. -->
            <p class={["space-access-failure", !failure && "reserved"]} aria-live="polite">
                {failure ?? SpaceAccessLabel.authenticationUnavailable.text}
            </p>
            {#if others.length > 0}
                <button
                    type="button"
                    class="space-access-switch"
                    data-testid="switch-private-space"
                    disabled={passive}
                    onclick={(event) =>
                        menus.openBelow(
                            event.currentTarget,
                            LockedSpaceMenu({
                                workspaceId: session.workspaceId,
                                windowId: session.windowId,
                                spaceId: space.id,
                            }),
                            4,
                        )}
                >
                    <SymbolIcon name="square.grid.2x2" size={13} />{SpaceAccessLabel.switchSpace.text}
                </button>
            {/if}
        </div>
    </div>
{/snippet}

<div class="page-columns">
    <div class="page-column focused">
        <PageCard {session} pageId={null} {passive} startPage={content} />
    </div>
    {@render children?.()}
</div>
