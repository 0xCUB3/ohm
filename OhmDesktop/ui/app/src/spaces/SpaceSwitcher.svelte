<script lang="ts">
    import { SidebarLabel, SpacePickerLabel } from "@ohm/contracts";

    import { Presence } from "../animation/Presence";
    import { RovingFocus } from "../shell/RovingFocus";
    import SymbolIcon from "../SymbolIcon.svelte";
    import { SpaceSymbolArtwork } from "./SpaceIdentity";
    import { SpacePager } from "./SpacePager";
    import { SpacePickerOverflow } from "./SpacePickerOverflow";
    import { SpaceSwitcherModel, type SpaceSwitcherProps } from "./SpaceSwitcherModel.svelte";

    const props: SpaceSwitcherProps = $props();
    const model = new SpaceSwitcherModel(
        {
            get current() {
                return props;
            },
        },
        SpacePager.shared,
    );
</script>

{#snippet overflowButton(direction: SpacePickerOverflow)}
    {@const title = direction.label.text}
    <button
        class="space-picker-overflow"
        style:width="{SpaceSwitcherModel.overflowButtonWidth}px"
        style:height="{model.style.height}px"
        disabled={!model.canReveal(direction)}
        {title}
        aria-label={title}
        onclick={() => model.reveal(direction)}
    >
        <SymbolIcon name={direction.symbol} size={11} strokeWidth={2.5} />
    </button>
{/snippet}

<div bind:this={model.strip} class="space-strip" role="group" aria-label={SidebarLabel.spaces.text}>
    <div class="space-strip-utilities">
        {@render props.leading?.()}
        <span class="space-strip-spacer"></span>
        {@render props.trailing?.()}
    </div>
    <div class="space-picker" style:width="{model.viewport}px">
        {#if model.overflows}
            {@render overflowButton(SpacePickerOverflow.previous)}
        {/if}
        <div
            bind:this={model.lane}
            class={["space-picker-lane", model.overflows && "overflows", model.reordering.isDragging && "reordering"]}
            style:width="{model.laneWidth}px"
            style:height="{model.style.height}px"
            style:border-radius="{model.style.wellRadius}px"
            onscroll={(event) => model.scrolled(event.currentTarget)}
        >
            <div
                role="tablist"
                aria-label={SpacePickerLabel.space.text}
                {@attach RovingFocus.spaces.attach()}
                class={["space-picker-track", model.showsDots && "dotted"]}
                style:margin-inline-start="{model.geometry.offset}px"
                style:padding="{model.style.trackPadding}px"
                style:border-radius="{model.style.wellRadius}px"
                style:background={model.trackFill}
            >
                {#if model.highlight}
                    {@const outline = model.highlight.outline}
                    {@const selection = model.highlight.selection}
                    {#if outline && outline.opacity > 0}
                        <span
                            class="space-picker-outline"
                            aria-hidden="true"
                            style:left="{outline.frame.x}px"
                            style:top="{outline.frame.y}px"
                            style:width="{outline.frame.width}px"
                            style:height="{outline.frame.height}px"
                            style:border-radius="{model.style.cornerRadius}px"
                            style:opacity={model.outlineOpacity(outline.opacity)}
                            style:background={outline.background}
                        ></span>
                    {/if}
                    <span
                        class={[
                            "space-picker-selection",
                            model.reordering.isDragging && !model.selectionLifted && "reordering-neighbor",
                            model.selectionLifted && "reordering-lifted",
                        ]}
                        aria-hidden="true"
                        {@attach model.selectionMotion()}
                        style:top="{selection.frame.y}px"
                        style:width="{selection.frame.width}px"
                        style:height="{selection.frame.height}px"
                        style:border-radius="{selection.cornerRadius}px"
                        style:background={selection.background}
                    ></span>
                {/if}
                {#each props.spaces as space (space.id)}
                    {@const { name, look, paint, symbol, requiresAuthentication: locked } = space.settings}
                    {@const selected = model.isSelected(space)}
                    {@const lifted = model.reordering.isLifted(space.id)}
                    <!-- A lifted tab drops on another Space's segment, which names its Space in data-space. The description goes
               by spread, as Svelte's element types don't know aria-description yet. -->
                    <button
                        class={[
                            "space-segment",
                            lifted && "lifted-space",
                            model.reordering.isDragging && !lifted && "reordering-neighbor",
                        ]}
                        style:width="{model.style.segmentWidth}px"
                        style:height="{model.style.segmentHeight}px"
                        style:transform={model.reordering.transformOf(space.id)}
                        title={name}
                        aria-label={name}
                        {...{ "aria-description": model.description(locked, selected) }}
                        role="tab"
                        aria-selected={selected}
                        tabindex="-1"
                        data-space-id={space.id}
                        data-space={selected ? undefined : space.id}
                        onpointerdown={(event) => model.reordering.press(space, event)}
                        oncontextmenu={(event) => model.contextMenu(space, event)}
                        onclick={() => model.select(space)}
                    >
                        {#if model.showsDots}
                            <span
                                class="space-dot-mark"
                                aria-hidden="true"
                                in:Presence.transition={{ pose: { opacity: 0 }, timing: model.iconChange }}
                                out:Presence.transition={{
                                    pose: { opacity: 0 },
                                    timing: model.iconChange,
                                    pop: true,
                                }}
                                style:width="{model.diameter}px"
                                style:height="{model.diameter}px"
                                style:opacity={model.dotOpacity(space)}
                                style:box-shadow={model.dotOutline(locked)}
                            ></span>
                        {:else}
                            <span
                                class="space-segment-icon"
                                in:Presence.transition={{ pose: { opacity: 0 }, timing: model.iconChange }}
                                out:Presence.transition={{
                                    pose: { opacity: 0 },
                                    timing: model.iconChange,
                                    pop: true,
                                }}
                            >
                                <SpaceSymbolArtwork
                                    {symbol}
                                    branding={look}
                                    {paint}
                                    {locked}
                                    size={model.artworkSize}
                                    lockSize={model.lockSize}
                                />
                            </span>
                        {/if}
                    </button>
                {/each}
            </div>
        </div>
        {#if model.overflows}
            {@render overflowButton(SpacePickerOverflow.next)}
        {/if}
    </div>
</div>
