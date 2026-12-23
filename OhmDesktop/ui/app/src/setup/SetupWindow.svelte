<script lang="ts">
    import { untrack } from "svelte";

    import { DesignLayout, SetupButton, type SetupEntry, SetupLabel } from "@ohm/contracts";

    import { Timed } from "../animation/Timed";
    import type { Session } from "../Session";
    import AppIcon from "../shell/AppIcon.svelte";
    import { CoreMenuPresenter } from "../shell/ContextMenu/CoreMenuPresenter";
    import type { MenuLayer } from "../shell/ContextMenu/MenuLayer.svelte";
    import { SurfaceFocus } from "../shell/SurfaceFocus";
    import WindowControls from "../shell/WindowControls.svelte";
    import SymbolIcon from "../SymbolIcon.svelte";
    import { Paper, PaperRoom, SheetEdge } from "./paper";
    import { SetupCommandContext } from "./SetupCommandContext";
    import type { SetupLauncher } from "./SetupLauncher.svelte";
    import { SetupPageMotion } from "./SetupPageMotion.svelte";
    import { SetupPages } from "./SetupPages";
    import SetupPreview from "./SetupPreview.svelte";
    import { SetupPreviewSpaces } from "./SetupPreviewSpaces.svelte";
    import { SetupWindowModel } from "./SetupWindowModel.svelte";
    import StepChips from "./StepChips.svelte";
    import "../settings/settings.css";
    import "./setup.css";

    /** The paper room and steps, as the Mac's BrowserSetupWindowContent draws them. */
    let {
        session,
        entry,
        launcher,
        menuLayer,
    }: {
        session: Session;
        entry: SetupEntry;
        launcher: SetupLauncher;
        menuLayer: MenuLayer;
    } = $props();

    const model = untrack(() => new SetupWindowModel(session, entry, launcher));
    const menus = untrack(() => new CoreMenuPresenter(session, new SetupCommandContext(session), menuLayer));
    const pages = untrack(() => new SetupPages(session, model, menus));
    // svelte-ignore state_referenced_locally
    const previewSpaces = new SetupPreviewSpaces(session, model.importing);

    const { keepOnSheet, previewInset } = SetupWindowModel;
    const flow = $derived(model.flow);
    const page = $derived(flow ? pages.of(flow.place) : null);
    const landing = $derived(page?.landing ?? true);
    const stack = new SetupPageMotion(
        () => page,
        () => flow?.cameBack ?? false,
        model,
    );
    const previewMotion = model.movePreview(() => landing);
    const sheetMotion = model.moveSheet(() => landing);
    const paperMotion = model.moveSheet(() => landing, true);
    const leading = $derived(flow?.walk.leading);
    const forward = $derived(flow?.walk.forward);
    const footerLeading = $derived(landing ? SetupButton.back : leading?.button);
</script>

<div
    bind:this={model.root}
    tabindex="-1"
    role="dialog"
    aria-modal={!model.isTakingOver}
    inert={model.isTakingOver}
    aria-label={SetupLabel.welcomeTitle.text}
    {@attach model.isTakingOver ? undefined : SurfaceFocus.hold(true)}
    class={["setup-window", model.narrow && "narrow", model.isTakingOver && "taking-over"]}
    style:--steps-width="{model.stepsWidth}px"
>
    <PaperRoom {session} look={model.shownLook} reducesMotion={Timed.reducesMotion()} />
    {#if flow && page && forward}
        {#if !model.narrow}
            <div
                class="setup-preview"
                inert
                style:left="{model.stepsWidth + previewInset}px"
                style:top="{previewInset}px"
                style:right="{previewInset}px"
                style:bottom="{previewInset}px"
                {@attach previewMotion}
            >
                <div class="setup-preview-frame">
                    <SetupPreview
                        spaces={previewSpaces.current}
                        shownSpaceId={model.shownSpaceId}
                        appearance={session.appearance}
                        paints={session.paints}
                    />
                </div>
            </div>
        {/if}
        <div class="setup-sheet" {@attach sheetMotion}>
            <div class="setup-sheet-paper">
                <div class="setup-sheet-content" {@attach paperMotion}>
                    <Paper />
                    <div
                        class="setup-landing"
                        style:width="{model.size.width}px"
                        inert={!landing}
                        style:opacity={landing ? 1 : 0}
                        style:transition={Timed.transitionStyle("opacity", model.sheetMotion)}
                    >
                        <AppIcon size={DesignLayout.setupWelcomeMark.points} />
                        <StepChips chips={flow.walk.chips} {pages} {model} welcome />
                        <h1 class="setup-welcome-title">{SetupLabel.welcomeTitle.text}</h1>
                        <p class="setup-welcome-body">{flow.walk.opening.greeting}</p>
                        {#if model.error}
                            <p class="setup-error" role="alert">{model.error}</p>
                        {/if}
                        <div class="setup-welcome-actions">
                            {#if landing && leading}
                                <button
                                    type="button"
                                    class="setup-button secondary large"
                                    data-testid={leading.button.accessibilityIdentifier}
                                    disabled={!leading.isEnabled}
                                    onclick={() => model.press(leading)}
                                    out:keepOnSheet={model.sheetMotion}
                                >
                                    {leading.button.title}
                                </button>
                            {/if}
                            <button
                                type="button"
                                class="setup-button primary large"
                                data-testid={landing ? forward.button.accessibilityIdentifier : undefined}
                                disabled={!forward.isEnabled}
                                onclick={landing ? () => model.press(forward) : undefined}
                            >
                                {landing ? forward.button.title : SetupButton.continue.title}
                            </button>
                        </div>
                    </div>
                    <div
                        class="setup-steps"
                        style:width="{model.stepsWidth}px"
                        inert={landing}
                        style:opacity={landing ? 0 : 1}
                        style:transition={Timed.transitionStyle("opacity", model.sheetMotion)}
                    >
                        <header class="setup-header">
                            <StepChips
                                chips={flow.walk.chips}
                                underlay={landing ? flow.walk.opening : null}
                                {pages}
                                {model}
                            />
                        </header>
                        <div class="setup-page-stack" inert={model.finishing}>
                            <div class="setup-page-strip" {@attach (element) => stack.attach(element)}>
                                {#each stack.pages as { page: shown, position } (shown.key)}
                                    <div
                                        class="setup-page"
                                        inert={shown.key !== page.key}
                                        style:translate="{position * 100}%"
                                    >
                                        <shown.component {...shown.props} />
                                    </div>
                                {/each}
                            </div>
                        </div>
                        {#if model.error}
                            <p class="setup-error setup-footer-error" role="alert">{model.error}</p>
                        {/if}
                        <footer class="setup-footer">
                            {#if footerLeading}
                                <button
                                    type="button"
                                    class="setup-button secondary"
                                    data-testid={footerLeading.accessibilityIdentifier}
                                    disabled={model.holdsWalk || (!landing && leading?.isEnabled === false)}
                                    onclick={!landing && leading ? () => model.press(leading) : undefined}
                                >
                                    {#if footerLeading.symbol}
                                        <SymbolIcon name={footerLeading.symbol} size={13} strokeWidth={2.5} />
                                    {/if}
                                    <span>{footerLeading.title}</span>
                                </button>
                            {/if}
                            {#if model.finishing && !model.isTakingOver}
                                <span
                                    class="setup-progress"
                                    role="progressbar"
                                    aria-label={model.importing.applying
                                        ? SetupLabel.importApplying.text
                                        : SetupLabel.starting.text}
                                ></span>
                            {/if}
                            <span class="setup-footer-space"></span>
                            <button
                                type="button"
                                class="setup-button primary"
                                data-testid={landing ? undefined : forward.button.accessibilityIdentifier}
                                disabled={model.holdsWalk || !forward.isEnabled}
                                onclick={() => model.press(forward)}
                            >
                                {forward.button.title}
                            </button>
                        </footer>
                    </div>
                </div>
            </div>
            {#if !model.narrow}
                <span
                    class="setup-sheet-edge-place"
                    style:opacity={landing ? 0 : 1}
                    style:transition={Timed.transitionStyle("opacity", model.sheetMotion)}
                >
                    <SheetEdge />
                </span>
            {/if}
        </div>
    {:else}
        {#if model.error}
            <div class="setup-landing" style:width="{model.size.width}px">
                <p class="setup-error" role="alert">{model.error}</p>
            </div>
        {/if}
    {/if}
    <div class="setup-titlebar" aria-hidden="true"></div>
    <div class="setup-overlays"></div>
    {#if session.shell}
        <div class="setup-window-controls">
            <WindowControls shell={session.shell} onClose={() => model.close()} disablesClose={model.finishing} />
        </div>
    {/if}
</div>
