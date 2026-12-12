<script lang="ts">
    import { untrack } from "svelte";

    import { type LookChoices, type SpaceState, SpaceTextColorMode } from "@ohm/contracts";
    import { motion } from "@ohm/design";

    import { Presence } from "../../animation/Presence";
    import { Timed } from "../../animation/Timed";
    import type { PreparedAnswer } from "../../core/PreparedAnswer";
    import type { Session } from "../../Session";
    import { Popover } from "../../shell/pickers";
    import { BannerLayers } from "../../shell/SpaceBanner";
    import SymbolIcon from "../../SymbolIcon.svelte";
    import ColorPopoverContent from "../ColorPopover.svelte";
    import { Button, Group, Row, Segmented } from "../controls";
    import { ChoiceTile, OhmStudio } from "../OhmStudio";
    import ColorWell from "./ColorWell.svelte";
    import IconPicker from "./IconPicker.svelte";
    import PalettePicker from "./PalettePicker.svelte";
    import SliderRow from "./SliderRow.svelte";
    import { SpaceAppearanceModel } from "./SpaceAppearanceModel.svelte";
    import Stage from "./Stage.svelte";

    /**
     * A Space's Appearance page, as the Mac's BrowserSpaceEditorView draws its
     * BrowserOhmForge: the Space's ohm on its own sidebar field beside its
     * colors, with Undo; its palettes; its icon, a starter ohm, a symbol or an
     * emoji; and More Customization, the sidebar's pattern, strength, fade,
     * folder colors, texture and text. Every color edit goes to the core, which
     * applies it to the Space (`SpaceAppearanceModel`). The page is keyed by its
     * Space, so its undo history is the Space's own. It starts from what the
     * core answered for its look before it showed (`prepared`), so it is whole
     * from its first frame.
     */
    let {
        session,
        space,
        prepared,
    }: { session: Session; space: SpaceState; prepared: PreparedAnswer<LookChoices> | null } = $props();

    const editor = new SpaceAppearanceModel(
        untrack(() => session),
        untrack(() => space),
        untrack(() => prepared),
    );
    const surface = $derived(Timed.reducesMotion() ? { duration: 0 } : motion.surface);
    const look = $derived(editor.look);
    const defaults = $derived(editor.defaults);
    const textModes = SpaceTextColorMode.all.map((mode) => ({ value: mode, label: mode.title }));
</script>

<div class="space-appearance" data-testid="space-customization-controls">
    {#if !editor.showsMore}
        <div class="forge-page" transition:Presence.transition={{ pose: { opacity: 0 }, timing: surface }}>
            <section class="space-appearance-section">
                <Stage {editor} symbol={space.settings.symbol} />
                <PalettePicker className="settings-card" {editor} />
            </section>

            <section class="space-appearance-section">
                <h3 class="forge-heading">Icon</h3>
                <IconPicker {editor} identity={editor} symbol={space.settings.symbol} />
            </section>

            <section class="space-appearance-section">
                <button
                    type="button"
                    class="settings-card forge-more"
                    aria-expanded={editor.showsMore}
                    data-testid="more-customization"
                    onclick={(event) => editor.toggleMore(event.currentTarget)}
                >
                    <span>More Customization</span>
                    <SymbolIcon name="chevron.right" size={11} strokeWidth={2.5} class="forge-more-chevron" />
                </button>
            </section>
        </div>
    {:else}
        <div class="forge-page" transition:Presence.transition={{ pose: { opacity: 0 }, timing: surface }}>
            <button
                type="button"
                class="settings-button forge-back"
                onclick={(event) => editor.toggleMore(event.currentTarget)}
            >
                <SymbolIcon name="chevron.left" size={11} />
                Appearance
            </button>
            <Stage {editor} symbol={space.settings.symbol} />
            <Group title="Sidebar">
                <div class="forge-gallery" data-testid="space-sidebar-patterns">
                    {#each editor.patternTiles as tile (tile.pattern.name)}
                        <!-- A sidebar pattern's tile: the Space's field wearing it, at 56 by 48. -->
                        <ChoiceTile title={tile.pattern.title} selected={tile.isWorn} onChoose={() => tile.choose()}>
                            <span class="forge-pattern-art">
                                {#if tile.drawing}
                                    <BannerLayers
                                        branding={tile.drawing.look}
                                        paint={tile.drawing.paint}
                                        width={56}
                                        height={48}
                                    />
                                {/if}
                            </span>
                        </ChoiceTile>
                    {/each}
                </div>
            </Group>
            <Group>
                <div
                    class="forge-pattern-color"
                    class:shown={editor.choices?.showsPattern}
                    inert={!editor.choices?.showsPattern}
                    style:transition={Timed.transitionStyle("opacity", surface)}
                >
                    <Row title="Pattern color">
                        <ColorWell
                            title="Pattern color"
                            fill={editor.patternRow.drawn}
                            selected={editor.isOpen(editor.patternRow)}
                            onToggle={(element) => editor.toggleWell(editor.patternRow, element)}
                        />
                    </Row>
                </div>
                <SliderRow
                    title="Intensity"
                    value={look.bannerStrength}
                    defaultValue={defaults.bannerStrength}
                    onDrag={(bannerStrength) => editor.drag({ bannerStrength })}
                    onEnd={() => editor.endDrag()}
                    onReset={(bannerStrength) => editor.revise({ bannerStrength })}
                />
                <SliderRow
                    title="Readability fade"
                    value={look.readabilityFade}
                    defaultValue={defaults.readabilityFade}
                    onDrag={(readabilityFade) => editor.drag({ readabilityFade })}
                    onEnd={() => editor.endDrag()}
                    onReset={(readabilityFade) => editor.revise({ readabilityFade })}
                />
                <SliderRow
                    title="Folder colors"
                    value={look.folderColorIntensity}
                    defaultValue={defaults.folderColorIntensity}
                    onDrag={(folderColorIntensity) => editor.drag({ folderColorIntensity })}
                    onEnd={() => editor.endDrag()}
                    onReset={(folderColorIntensity) => editor.revise({ folderColorIntensity })}
                />
                <SliderRow
                    title="Texture"
                    value={look.textureStrength}
                    defaultValue={defaults.textureStrength}
                    readout={(value) => editor.textureReadout(value)}
                    onDrag={(textureStrength) => editor.drag({ textureStrength })}
                    onEnd={() => editor.endDrag()}
                    onReset={(textureStrength) => editor.revise({ textureStrength })}
                />
                <Row
                    title="Text"
                    onReset={editor.resetsText ? () => editor.revise({ textColorMode: defaults.textColorMode }) : null}
                >
                    <Segmented
                        label="Text"
                        value={look.textColorMode}
                        choices={textModes}
                        onChange={(textColorMode) => editor.revise({ textColorMode })}
                    />
                </Row>
            </Group>
            {#if editor.showsOhm}
                <OhmStudio {editor} />
                {#if editor.choices && !editor.choices.ohmFollowsSpace}
                    <Group>
                        <Row title="The ohm has colors of its own.">
                            <Button onClick={() => editor.followSpaceColors()}>Use Space Colors</Button>
                        </Row>
                    </Group>
                {/if}
            {/if}
        </div>
    {/if}
    {#each editor.openWell ? [editor.openWell] : [] as shown (shown.element)}
        {#if shown.fill.drawn}
            <Popover
                anchor={shown.anchor}
                label={shown.fill.title}
                edge="bottom"
                ignore={shown.element}
                className="color-popover"
                onClose={() => editor.closeWell()}
            >
                <ColorPopoverContent {session} well={shown.fill} flush={editor.flushWell} />
            </Popover>
        {/if}
    {/each}
</div>
