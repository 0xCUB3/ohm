<script lang="ts">
    import { untrack } from "svelte";

    import { SetupLabel } from "@ohm/contracts";

    import ColorPopoverContent from "../../settings/ColorPopover.svelte";
    import { Group, Row } from "../../settings/controls";
    import { ColorWell, IconPicker, PalettePicker } from "../../settings/SpaceAppearance";
    import { Popover } from "../../shell/pickers";
    import { SetupSpacePageModel, type SetupSpacePageProps } from "./SetupSpacePageModel.svelte";

    /**
     * BrowserSetupSpacePage: a draft Space's name, its two colors and the
     * palettes, and its icon. Your Space edits the first Space; a Space's own
     * page under Spaces edits that one, titled with its name as it is typed.
     */
    let props: SetupSpacePageProps = $props();

    const page = new SetupSpacePageModel(untrack(() => props));
    const editor = page.editor;
    const nameId = $props.id();
</script>

{#if page.editing}
    <div class="setup-page-content">
        <h2 class="setup-page-heading">{page.heading}</h2>
        <div class="settings-group">
            <div class="settings-card">
                <Row title={SetupLabel.spaceName.text} htmlFor={nameId}>
                    <input
                        id={nameId}
                        class="setup-name-field"
                        data-testid="setup-space-name"
                        value={page.editing.name}
                        placeholder={SetupLabel.spaceName.text}
                        spellcheck={false}
                        oninput={(event) => page.rename(event.currentTarget.value)}
                    />
                </Row>
            </div>
        </div>
        <Group title={SetupLabel.spaceColors.text}>
            <div class="setup-wells" data-testid="space-color-wells">
                {#each editor.wells as fill (fill)}
                    <span class="setup-well">
                        <ColorWell
                            title={fill.title}
                            fill={fill.drawn}
                            selected={page.well?.fill === fill}
                            onToggle={(element: HTMLElement) => page.toggle(fill, element)}
                        />
                        <span class="setup-well-title">{fill.title}</span>
                    </span>
                {/each}
            </div>
            <PalettePicker className="setup-palettes" {editor} />
        </Group>
        <section class="settings-group">
            <div class="settings-group-header"><h3>{SetupLabel.spaceIcon.text}</h3></div>
            <IconPicker {editor} identity={page} symbol={page.editing.symbol} />
        </section>
        {#if page.draft.error}
            <p class="setup-error" role="alert">{page.draft.error}</p>
        {/if}
        {#each page.shownWells as shown (shown.key)}
            {#if shown.fill.drawn}
                <Popover
                    anchor={shown.anchor}
                    label={shown.fill.title}
                    edge="bottom"
                    ignore={shown.element}
                    className="color-popover"
                    onClose={() => page.closeWell()}
                >
                    <ColorPopoverContent session={props.session} well={shown.fill} flush={page.flush} />
                </Popover>
            {/if}
        {/each}
    </div>
{:else}
    <div class="setup-page-content"><p class="setup-unavailable">{SetupLabel.noSpaceToEdit.text}</p></div>
{/if}
